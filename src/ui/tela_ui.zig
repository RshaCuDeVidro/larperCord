//! A nossa tela (Go Live), do lado da tela: o botão "Compartilhar a tela" da barra da call
//! (apagado com o porquê quando não dá), o painel que ele abre (a fonte: no Linux a escolha é
//! do sistema, no Windows a lista de monitores e janelas daqui; a resolução e os qps; com o
//! que codificar (automático, só a placa de vídeo, só o processador); a qualidade
//! automática; o cursor; compartilhar o som e de quem: no Linux a escolha entre todo o som e
//! um programa tocando agora, no Windows a linha que diz o que vai, pela janela escolhida;
//! Transmitir), e, no ar: "Você está ao vivo", quantos assistem, a qualidade e o codificador
//! em uso, o som que está indo de verdade ("Som de Spotify", "Todo o som menos o
//! larperCord", "Todo o som, com a call junto"; no Linux, o programa que parou de tocar) ou
//! o porquê quando o som pedido não abriu ou parou (o passo e o código, técnicos), pausar e
//! voltar, parar; e a nossa
//! transmissão em foco no lugar da grade (com Voltar à grade), desenhada por
//! ui/video_chamada.zig.
//!
//! Quem liga, pausa e para é o app (app_tela.zig); a captura é de net/tela_envia.zig.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const popup = @import("popup.zig");
const moldura = @import("moldura.zig");
const sys = @import("../platform/sys.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const tela = @import("../platform/tela.zig");
const tf = @import("../core/tela_formato.zig");
const tr = @import("../core/transmissao.zig");
const tela_som = @import("../core/tela_som.zig");
const som_app = @import("../core/som_app.zig");
const tela_envia = @import("../net/tela_envia.zig");
const video_chamada = @import("video_chamada.zig");
const inbox = @import("inbox.zig");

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

// --- De quem é o som ---------------------------------------------------------------------

/// Linux: os programas tocando som agora (a escolha), lidos a cada segundo com o painel
/// aberto, o escolhido (vazio: todo o som; fica até o app fechar, mesmo quando o programa
/// some da lista) e a rolagem da lista.
var apps: som_app.Lista = .{};
var apps_ms: i64 = 0;
var app_escolhido: tela_som.Nome = .{};
var apps_rolagem: usize = 0;
const linha_app_h: f32 = 26;
const max_linhas_app = 4;

/// Windows: o que vai no som com a fonte escolhida, refeito quando ela muda (e a cada 2 s).
var previsto: tela.Previsto = .{};
var previsto_ms: i64 = 0;
var previsto_fonte: tela.Item = .{};

/// O programa cujo som vai (Linux; vazio: todo o som, e no Windows sempre vazio).
pub fn appEscolhido() []const u8 {
    return if (tela.som_por_app) app_escolhido.slice() else "";
}

fn atualizaApps(now: i64) void {
    // No primeiro segundo o registro do PipeWire ainda está chegando: lê mais vezes, para os
    // programas aparecerem assim que vierem.
    const cada: i64 = if (listaEstado(now) == .carregando) 100 else 1000;
    if (apps_ms != 0 and now - apps_ms < cada) return;
    apps_ms = now;
    tela.listaApps(&apps, now);
}

fn listaEstado(now: i64) som_app.ListaEstado {
    // Sem PipeWire (a observação não abriu): nada a esperar.
    if (apps_ms != 0 and tela.appsAbertaHa(now) == null) return som_app.listaEstado(apps.n, som_app.carregando_ms);
    return som_app.listaEstado(apps.n, tela.appsAbertaHa(now));
}

/// O escolhido não está tocando agora: ele aparece no fim da lista, para continuar escolhido.
fn escolhidoFora() bool {
    if (app_escolhido.n == 0) return false;
    for (apps.slice()) |*a| if (std.ascii.eqlIgnoreCase(a.nome.slice(), app_escolhido.slice())) return false;
    return true;
}

/// As linhas da escolha: todo o som, os programas e o escolhido que não está na lista.
fn linhasApps() usize {
    return 1 + apps.n + @intFromBool(escolhidoFora());
}

fn alturaApps() f32 {
    const vis = @min(linhasApps(), max_linhas_app);
    const sem_ninguem: f32 = if (apps.n == 0) 20 else 0;
    return 20 + @as(f32, @floatFromInt(vis)) * linha_app_h + 4 + 4 + sem_ninguem + 8;
}

fn atualizaPrevisto(now: i64) void {
    const it = escolhida();
    if (previsto_ms != 0 and now - previsto_ms < 2000 and it.tipo == previsto_fonte.tipo and it.id == previsto_fonte.id) return;
    previsto_ms = now;
    previsto_fonte = it;
    previsto = tela.somPrevisto(it, "");
}

/// Onde a escolha do som aparece no painel de começar: no Linux a lista, no Windows a linha
/// do que vai.
const MostraSom = enum { nada, escolha, previsto };

fn mostraSom(s: *const @import("settings_state.zig").Settings) MostraSom {
    if (!s.tela_som or !(tela.tem_som or tela.so_teste.load(.acquire))) return .nada;
    // Desligado em Configurações → Recursos: o painel da 0.8.3, sem escolha nem linha.
    if (!s.tela_som_app) return .nada;
    return if (tela.som_por_app) .escolha else .previsto;
}

/// Uma linha sobre o som e o tom dela: o que vai (`info`), o programa que parou (`aviso`),
/// o som que não abriu ou parou (`erro`), o som abrindo de novo (`fraco`).
const Linha = struct {
    texto: []const u8,
    tom: enum { info, aviso, erro, fraco },
};

/// A frase do som que vai (ou que vai ir, no painel de começar): "Som de Spotify", "Todo o
/// som menos o larperCord", "Todo o som, com a call junto"… (null: nada a dizer).
/// No Windows, compartilhando uma janela cujo programa não foi sozinho (`recusa`), a frase
/// diz o porquê com o tom de aviso: o som de outros programas vai junto.
fn textoDoSom(buf: []u8, tipo: tela_som.Modo.Tipo, app: []const u8, estado: ?som_app.AppEstado, recusa: tela_som.Motivo) ?Linha {
    var mb: [160]u8 = undefined;
    const porque = recusa.texto(&mb);
    return switch (som_app.rotulo(tipo, estado, recusa.passo)) {
        .nenhum => null,
        .som_do_app => .{ .texto = i18n.fmt(buf, "Som de {s}", "Sound of {s}", .{app}), .tom = .info },
        .app_quieto => .{ .texto = i18n.fmt(buf, "{s} está em silêncio: nenhum som indo agora", "{s} is silent: no sound is going out right now", .{app}), .tom = .aviso },
        .app_sumiu => .{ .texto = i18n.fmt(buf, "{s} não está tocando som agora: volta quando ele tocar", "{s} isn't playing sound right now: it comes back when it plays", .{app}), .tom = .aviso },
        .app_sem_ligacao => .{ .texto = i18n.fmt(buf, "{s} está tocando, mas o som dele não está chegando à transmissão", "{s} is playing, but its sound isn't reaching the stream", .{app}), .tom = .aviso },
        .tudo_menos_nos_aviso => .{ .texto = i18n.fmt(buf, "Todo o som menos o larperCord, não só o da janela: {s}", "All sound except larperCord, not just the window's: {s}", .{porque}), .tom = .aviso },
        .tudo_com_call_aviso => .{ .texto = i18n.fmt(buf, "Todo o som, com a call junto, não só o da janela: {s}", "All sound, the call included, not just the window's: {s}", .{porque}), .tom = .aviso },
        .tudo_menos_nos => .{ .texto = i18n.tr("Todo o som menos o larperCord", "All sound except larperCord"), .tom = .info },
        .tudo_com_call => .{ .texto = i18n.tr("Todo o som, com a call junto", "All sound, the call included"), .tom = .info },
        .tom_teste => .{ .texto = i18n.tr("O tom de teste", "The test tone"), .tom = .info },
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
    popup.abrirEm(ctx, .{ .tela = .{ .x = r.x + r.w / 2 - 170, .y = r.y - 340 } }, r);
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

/// Os botões do painel são os da moldura (ui/moldura.zig).
fn botaoTexto(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, estilo: Estilo, ativo: bool, mark: []const u8) bool {
    qa.mark(r, "{s}", .{mark});
    return moldura.botao(ctx, dl, id, r, label, switch (estilo) {
        .destaque => .primario,
        .perigo => .perigo,
        .comum => .secundario,
    }, ativo);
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
    // O cabeçalho da moldura ocupa uns 18 a mais que o título de antes. A fileira dos qps e o
    // aviso de qualidade pesada (quando aparece) somam à escolha.
    const nota_h: f32 = if (notaPesada(&ctx.st.settings)) |nota| inbox.wrapText(null, ctx.ui.get(.regular), 12, 0, 0, wd - 32, nota, 3, ctx.col(.muted)) + 6 else 0;
    // + a fileira do codificador (58) e as duas caixas (64). No ar, + a linha do som que não
    // abriu (quando aparece).
    var sb: [320]u8 = undefined;
    const som = if (vivo) linhaSom(&sb) else null;
    const som_h: f32 = if (som) |t| inbox.wrapText(null, ctx.ui.get(.regular), 12.5, 0, 0, wd - 32, t.texto, 2, ctx.col(.danger)) + 10 else 0;
    // A escolha do som (Linux) ou a linha do que vai (Windows), embaixo de "Compartilhar o som".
    const escolha_som_h: f32 = if (vivo or app_tela.escolhendo()) 0 else switch (mostraSom(&ctx.st.settings)) {
        .nada => 0,
        .escolha => blk: {
            atualizaApps(ctx.now_ms);
            break :blk alturaApps();
        },
        .previsto => 16,
    };
    const h: f32 = if (vivo) 196 + som_h else if (app_tela.escolhendo()) 214 else (if (escolher_lista) @as(f32, 378) else 318) + 36 + 122 + nota_h + escolha_som_h;
    const r = popup.lugar(ctx, x, y, wd, h, .{});
    const dl = popup.beginWindow("##tela-envio", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "screen-panel", .{});
    moldura.caixa(ctx, dl, r, .dialogo);
    const fechar: moldura.Fechar = .{ .id = id_base + 3, .marca = "screen-panel-close" };
    if (vivo) {
        // No ar: o título tem o selo AO VIVO (painelNoAr); o X fica no mesmo canto.
        const xr: d.Rect = .{ .x = r.right() - moldura.pad + 6 - 30, .y = r.y + 9, .w = 30, .h = 30 };
        if (moldura.botaoFechar(ctx, dl, xr, fechar)) return popup.close(ctx);
        return painelNoAr(ctx, dl, r, n, som, som_h);
    }
    const top = moldura.cabecalho(ctx, dl, r, .{ .icone = .tela, .titulo = i18n.tr("Compartilhar a tela", "Share Your Screen"), .fechar = fechar });
    if (top.fechou) return popup.close(ctx);
    if (app_tela.escolhendo()) return painelEscolhendo(ctx, dl, r, top.y);
    painelComecar(ctx, dl, r, escolher_lista, top.y);
}

fn painelComecar(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, escolher_lista: bool, y0: f32) void {
    const s = &ctx.st.settings;
    var yy = y0;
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
    const gap: f32 = 6;
    // A resolução: automática, 720p, 1080p, 1440p ou o tamanho da tela.
    const res_sel: u8 = if (s.tela_res > 4) 0 else s.tela_res;
    const bw = (pw - gap * 4) / 5;
    for (0..5) |i| {
        const br: d.Rect = .{ .x = px + @as(f32, @floatFromInt(i)) * (bw + gap), .y = yy, .w = bw, .h = 30 };
        const lbl = switch (i) {
            0 => i18n.tr("Auto", "Auto"),
            4 => i18n.tr("Original", "Source"),
            else => (@as(tf.Resolucao, @enumFromInt(i - 1))).rotulo().?,
        };
        const dica: ?[]const u8 = switch (i) {
            0 => i18n.tr("1080p se a placa de vídeo codifica, senão 720p.", "1080p if your graphics card encodes, otherwise 720p."),
            4 => i18n.tr("O tamanho da sua tela ou janela, até 4K.", "Your screen or window's own size, up to 4K."),
            else => null,
        };
        if (segmento(ctx, dl, id_base + 0x20 + i, br, lbl, res_sel == i, dica)) {
            s.tela_res = @intCast(i);
            ctx.act(.save_settings);
        }
        qa.mark(br, "screen-res:{d}", .{i});
    }
    yy += 36;
    // Os quadros por segundo.
    const atual = tf.daConfig(s.tela_res, s.tela_qps, placaProvavel(s) orelse true);
    const fw = (pw - gap * 2) / 3;
    for (tf.qps_validos, 0..) |f, i| {
        const br: d.Rect = .{ .x = px + @as(f32, @floatFromInt(i)) * (fw + gap), .y = yy, .w = fw, .h = 30 };
        var lb: [24]u8 = undefined;
        if (segmento(ctx, dl, id_base + 0x28 + i, br, i18n.fmt(&lb, "{d} qps", "{d} fps", .{f}), atual.qps() == f, null)) {
            s.tela_qps = f;
            ctx.act(.save_settings);
        }
        qa.mark(br, "screen-fps:{d}", .{f});
    }
    yy += 38;
    if (notaPesada(s)) |nota| {
        const nh = inbox.wrapText(dl, ctx.ui.get(.regular), 12, px, yy, pw, nota, 3, ctx.col(.muted));
        qa.mark(.{ .x = px, .y = yy, .w = pw, .h = nh }, "screen-heavy-note", .{});
        yy += nh + 6;
    }
    // Com o que codificar: a placa de vídeo (e o processador se ela não abrir), só ela, ou
    // só o processador.
    rotuloSecao(ctx, dl, px, yy, i18n.tr("CODIFICAR COM", "ENCODE WITH"));
    yy += 20;
    const mw = (pw - gap * 2) / 3;
    const modo_sel: u8 = if (s.tela_codificar > 2) 0 else s.tela_codificar;
    for (0..3) |i| {
        const br: d.Rect = .{ .x = px + @as(f32, @floatFromInt(i)) * (mw + gap), .y = yy, .w = mw, .h = 30 };
        const lbl = switch (i) {
            0 => i18n.tr("Automático", "Automatic"),
            1 => i18n.tr("Placa de vídeo", "GPU"),
            else => i18n.tr("Processador", "CPU"),
        };
        const dica = switch (i) {
            0 => i18n.tr("A placa de vídeo (NVENC, VA-API ou Media Foundation) e, se ela não abrir, o processador.", "The graphics card (NVENC, VA-API or Media Foundation), and the CPU if it doesn't open."),
            1 => i18n.tr("Só a placa de vídeo: se ela não abrir, a transmissão para com o aviso.", "Only the graphics card: if it doesn't open, the stream stops with a notice."),
            else => i18n.tr("Só o processador (libopenh264 ou libx264, do FFmpeg): a placa de vídeo nem é aberta.", "Only the CPU (libopenh264 or libx264, from FFmpeg): the graphics card isn't even opened."),
        };
        if (segmento(ctx, dl, id_base + 0x30 + i, br, lbl, modo_sel == i, dica)) {
            s.tela_codificar = @intCast(i);
            ctx.act(.save_settings);
        }
        qa.mark(br, "screen-encoder:{d}", .{i});
    }
    yy += 38;
    if (caixaMarcar(ctx, dl, id_base + 15, .{ .x = px, .y = yy, .w = pw, .h = 24 }, s.tela_auto, i18n.tr("Qualidade automática", "Automatic quality"), i18n.tr("Se o computador não dá conta, os 60 qps caem para 30 e depois a resolução desce um degrau; com folga, volta.", "If your computer can't keep up, 60 fps drops to 30 and then the resolution steps down; with headroom, it goes back up."), "screen-auto-quality")) {
        s.tela_auto = !s.tela_auto;
        ctx.act(.save_settings);
    }
    yy += 32;
    if (caixaMarcar(ctx, dl, id_base + 16, .{ .x = px, .y = yy, .w = pw, .h = 24 }, s.tela_cursor, i18n.tr("Mostrar o cursor", "Show cursor"), i18n.tr("O cursor do mouse aparece na tela que os outros veem.", "Your mouse cursor shows on the screen others see."), "screen-cursor")) {
        s.tela_cursor = !s.tela_cursor;
        ctx.act(.save_settings);
    }
    yy += 32;
    if (tela.tem_som or tela.so_teste.load(.acquire)) {
        const windows = @import("builtin").os.tag == .windows;
        // Sem o som de um programa só (Configurações → Recursos), as dicas da 0.8.3.
        const dica = if (windows and s.tela_som_app)
            i18n.tr("Manda o som junto com a tela: de uma janela, só o som do programa dela; de uma tela inteira, tudo menos o larperCord. No Windows mais antigo que o build 20348 vai todo o som, inclusive a call.", "Sends sound with the screen: for a window, only that app's sound; for a whole screen, everything except larperCord. On Windows older than build 20348 all sound goes, including the call.")
        else if (windows)
            i18n.tr("Manda o som do computador junto com a tela, sem o som do larperCord (no Windows mais antigo que o build 20348, vai tudo, inclusive a call).", "Sends your computer's sound with the screen, without larperCord's own sound (on Windows older than build 20348, everything goes, including the call).")
        else if (s.tela_som_app)
            i18n.tr("Manda o som junto com a tela: todo o som da saída padrão, inclusive a call, ou só o de um programa, escolhido embaixo.", "Sends sound with the screen: everything on your default sound output, including the call, or only one app's, picked below.")
        else
            i18n.tr("Manda junto o que toca na saída de som padrão, inclusive a call: use fones ou deixe desligado se a call vai voltar para quem assiste.", "Sends what plays on your default sound output along with the screen, including the call: leave it off if the call would echo back to viewers.");
        if (caixaMarcar(ctx, dl, id_base + 5, .{ .x = px, .y = yy, .w = pw, .h = 24 }, s.tela_som, i18n.tr("Compartilhar o som", "Share sound"), dica, "screen-sound")) {
            s.tela_som = !s.tela_som;
            ctx.act(.save_settings);
        }
        yy += 32;
        switch (mostraSom(s)) {
            .nada => {},
            .escolha => yy = escolhaApp(ctx, dl, px, pw, yy),
            .previsto => yy = linhaPrevista(ctx, dl, px, pw, yy),
        }
    }
    const porque = motivo(ctx.st);
    const sem_fonte = escolher_lista and n_lista == 0;
    const gr: d.Rect = .{ .x = px, .y = r.bottom() - 46, .w = pw, .h = 34 };
    if (botaoTexto(ctx, dl, id_base + 6, gr, i18n.tr("Transmitir", "Go Live"), .destaque, porque == null and !sem_fonte, "screen-go-live")) {
        ctx.act(.{ .tela = .transmitir });
    }
    if (porque) |p| d.tip(ctx, gr, p, ctx.hovering(gr));
}

/// Uma caixa de marcar com o texto do lado (o som, a qualidade automática, o cursor). true:
/// clicou.
fn caixaMarcar(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, sr: d.Rect, on: bool, label: []const u8, dica: []const u8, mark: []const u8) bool {
    const sh = d.hit(ctx, id, sr);
    qa.mark(sr, "{s}", .{mark});
    const caixa: d.Rect = .{ .x = sr.x, .y = sr.y + 3, .w = 18, .h = 18 };
    d.rect(dl, caixa, if (on) ctx.col(.accent) else ctx.col(.rail), 4);
    d.border(dl, caixa, if (on) ctx.col(.accent) else ctx.col(.border), 4, 1);
    if (on) {
        d.line(dl, caixa.x + 4, caixa.y + 9, caixa.x + 8, caixa.y + 13, ctx.col(.accent_text), 2);
        d.line(dl, caixa.x + 8, caixa.y + 13, caixa.x + 14, caixa.y + 5, ctx.col(.accent_text), 2);
    }
    _ = d.textClipped(dl, ctx.ui.get(.medium), 13.5, sr.x + 28, d.centerY(sr, 13.5), ctx.col(.text), label, sr.w - 28);
    d.tip(ctx, sr, dica, sh.hovered);
    return sh.clicked;
}

/// Linux: de quem é o som, todo ou o de um programa tocando agora (a lista rola com a roda
/// quando passa de 4 linhas). Devolve o y embaixo dela (a altura é a de `alturaApps`).
fn escolhaApp(ctx: *d.Ctx, dl: *c.ImDrawList, px: f32, pw: f32, y0: f32) f32 {
    var yy = y0;
    rotuloSecao(ctx, dl, px, yy, i18n.tr("SOM DE", "SOUND FROM"));
    yy += 20;
    const total = linhasApps();
    const vis = @min(total, max_linhas_app);
    const area: d.Rect = .{ .x = px, .y = yy, .w = pw, .h = @as(f32, @floatFromInt(vis)) * linha_app_h + 4 };
    d.rect(dl, area, ctx.col(.rail).mix(ctx.col(.elevated), 0.2), ctx.th.radius);
    if (total > vis) {
        const roda = ctx.wheelBelow(area);
        if (roda < 0 and apps_rolagem + vis < total) apps_rolagem += 1;
        if (roda > 0 and apps_rolagem > 0) apps_rolagem -= 1;
    }
    apps_rolagem = @min(apps_rolagem, total - vis);
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    for (0..vis) |k| {
        const i = apps_rolagem + k;
        const rr: d.Rect = .{ .x = area.x + 2, .y = area.y + 2 + @as(f32, @floatFromInt(k)) * linha_app_h, .w = area.w - 4, .h = linha_app_h - 1 };
        const hb = d.hit(ctx, id_base + 0x60 + i, rr);
        qa.mark(rr, "screen-sound-app:{d}", .{i});
        // 0: todo o som; depois os programas; no fim, o escolhido que não está tocando.
        var nb: [160]u8 = undefined;
        var nome: []const u8 = "";
        var linha: []const u8 = undefined;
        var tocando = true;
        if (i == 0) {
            linha = i18n.tr("Todo o som (com a call)", "All sound (call included)");
        } else if (i <= apps.n) {
            const a = &apps.slice()[i - 1];
            nome = a.nome.slice();
            tocando = a.tocando;
        } else {
            nome = app_escolhido.slice();
            tocando = false;
        }
        if (i > 0) linha = if (tocando) nome else i18n.fmt(&nb, "{s} · sem tocar agora", "{s} · not playing right now", .{nome});
        const sel = if (i == 0) app_escolhido.n == 0 else std.ascii.eqlIgnoreCase(app_escolhido.slice(), nome);
        if (sel) d.rect(dl, rr, ctx.col(.accent).alpha(0.25), ctx.th.radius) else if (hb.hovered) d.rect(dl, rr, ctx.col(.hover), ctx.th.radius);
        _ = d.textClipped(dl, ctx.ui.get(if (sel) .semibold else .regular), 13, rr.x + 8, d.centerY(rr, 13), if (sel) ctx.col(.text) else ctx.col(.muted), linha, rr.w - 16);
        const dica = if (i == 0)
            i18n.tr("O que toca na saída de som padrão, inclusive a call.", "Everything playing on your default sound output, including the call.")
        else
            i18n.tr("Só o som deste programa vai junto com a tela. Se ele parar de tocar, o painel avisa.", "Only this app's sound goes with the screen. If it stops playing, the panel says so.");
        d.tip(ctx, rr, dica, hb.hovered);
        if (hb.clicked and !sel) app_escolhido = if (i == 0) .{} else .de(nome);
    }
    c.ImDrawList_PopClipRect(dl);
    yy += area.h + 4;
    if (apps.n == 0) {
        // No primeiro segundo, a lista ainda está chegando: "nenhum" seria mentira.
        const carregando = listaEstado(ctx.now_ms) == .carregando;
        // Lendo de novo a cada 100 ms: a tela precisa redesenhar para mostrar.
        if (carregando) anim.every(100);
        const t = if (carregando)
            i18n.tr("Procurando os programas tocando som…", "Looking for apps playing sound…")
        else
            i18n.tr("Nenhum outro programa está tocando som agora.", "No other app is playing sound right now.");
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, px, yy, ctx.col(.faint), t, pw);
        yy += 20;
    }
    return yy + 4 + 8;
}

/// Windows: a linha embaixo de "Compartilhar o som" com o que vai, pela fonte escolhida e
/// pelo build ("Som de Spotify", "Todo o som menos o larperCord", "Todo o som, com a call
/// junto"). No ar, o painel diz o que abriu de verdade.
fn linhaPrevista(ctx: *d.Ctx, dl: *c.ImDrawList, px: f32, pw: f32, y0: f32) f32 {
    atualizaPrevisto(ctx.now_ms);
    var b: [192]u8 = undefined;
    const l = textoDoSom(&b, previsto.tipo, previsto.app.slice(), null, previsto.recusa) orelse return y0 + 16;
    const lr: d.Rect = .{ .x = px + 28, .y = y0 - 8, .w = pw - 28, .h = 18 };
    qa.mark(lr, "screen-sound-preview", .{});
    _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, lr.x, lr.y + 1, if (l.tom == .aviso) ctx.col(.idle) else ctx.col(.muted), l.texto, lr.w);
    // A linha cortada: inteira na dica.
    d.tip(ctx, lr, l.texto, ctx.hovering(lr));
    return y0 + 16;
}

/// Um botão de uma fileira de escolhas (a resolução, os qps).
fn segmento(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, br: d.Rect, lbl: []const u8, sel: bool, dica: ?[]const u8) bool {
    const hb = d.hit(ctx, id, br);
    d.rect(dl, br, if (sel) ctx.col(.accent) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.elevated), 0.3), ctx.th.radius);
    const f = ctx.ui.get(.semibold);
    const tw = @min(d.width(f, 13, lbl), br.w - 6);
    _ = d.textClipped(dl, f, 13, br.x + (br.w - tw) / 2, d.centerY(br, 13), if (sel) ctx.col(.accent_text) else ctx.col(.text), lbl, br.w - 6);
    if (dica) |t| d.tip(ctx, br, t, hb.hovered);
    return hb.clicked;
}

/// O H.264 pela placa de vídeo abre aqui? (null: ainda não se sabe; com a opção desligada,
/// não.)
fn placaProvavel(s: *const @import("settings_state.zig").Settings) ?bool {
    if (s.tela_codificar == 2) return false;
    return @import("../platform/ffmpeg_codifica.zig").placaConhecida();
}

/// O aviso da qualidade pesada: acima de 1080p 30 sem o codificador da placa de vídeo (no
/// processador, o som dos outros na call falha num computador fraco). null: nada a dizer.
fn notaPesada(s: *const @import("settings_state.zig").Settings) ?[]const u8 {
    const placa = placaProvavel(s) orelse return null;
    if (placa or !tf.daConfig(s.tela_res, s.tela_qps, false).pesada()) return null;
    return i18n.tr("Sem a placa de vídeo, acima de 1080p 30 o processador pode não dar conta, e a voz dos outros na call falha.", "Without the graphics card, above 1080p 30 the CPU may not keep up, and other people's voices in the call can crackle.");
}

/// A qualidade que está saindo ("1080p 30"; com um tamanho fora da caixa, a altura dele).
fn rotuloSaindo(buf: []u8, o: *const tela_envia.Opcoes) []const u8 {
    const sd = tela_envia.saida();
    if (sd.h != 0) return std.fmt.bufPrint(buf, "{d}p {d}", .{ sd.h, if (sd.fps != 0) sd.fps else o.qualidade.qps() }) catch "";
    const r = o.qualidade.res.rotulo() orelse i18n.tr("Original", "Source");
    return std.fmt.bufPrint(buf, "{s} {d}", .{ r, o.qualidade.qps() }) catch "";
}

fn painelEscolhendo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, y0: f32) void {
    rodinha(ctx, dl, r.x + 30, y0 + 8, 10);
    const t = if (tela.escolha_do_sistema and !tela.so_teste.load(.acquire)) i18n.tr("Escolha a tela na janela do sistema…", "Pick the screen in the system dialog…") else i18n.tr("Abrindo a captura…", "Starting the capture…");
    _ = d.textClipped(dl, ctx.ui.get(.medium), 13.5, r.x + 50, y0, ctx.col(.text), t, r.w - 66);
    qa.mark(r, "screen-choosing", .{});
    const cr: d.Rect = .{ .x = r.x + 16, .y = r.bottom() - 46, .w = r.w - 32, .h = 34 };
    if (botaoTexto(ctx, dl, id_base + 7, cr, i18n.tr("Cancelar", "Cancel"), .comum, true, "screen-cancel")) ctx.act(.{ .tela = .encerrar });
}

/// O som pedido: saindo, o que está indo de verdade (e, no Linux com um programa, se ele
/// parou de tocar); sem sair, a linha com o porquê (null: nada a dizer). O porquê é técnico
/// (o passo e o código, iguais em todo idioma); a frase em volta, traduzida.
fn linhaSom(buf: []u8) ?Linha {
    if (!tela_envia.opcoes().som) return null;
    var mb: [192]u8 = undefined;
    const m = tela_envia.somMotivo(&mb);
    return switch (tela_envia.somEstado()) {
        .nao_abriu => .{ .texto = i18n.fmt(buf, "O som não abriu: {s}", "Sound didn't open: {s}", .{m}), .tom = .erro },
        .reabrindo => .{ .texto = i18n.fmt(buf, "O som parou, abrindo de novo: {s}", "Sound stopped, reopening: {s}", .{m}), .tom = .fraco },
        .parou => .{ .texto = i18n.fmt(buf, "O som parou: {s}", "Sound stopped: {s}", .{m}), .tom = .erro },
        .ativo => blk: {
            const modo = tela_envia.somModo();
            break :blk textoDoSom(buf, modo.tipo, modo.app.slice(), tela_envia.somApp(), tela_envia.somRecusa());
        },
        .desligado => null,
    };
}

fn painelNoAr(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, n: *const tr.Nossa, som: ?Linha, som_h: f32) void {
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
    var b3: [48]u8 = undefined;
    const qual = rotuloSaindo(&b3, o);
    const resumo0 = if (tela_envia.somAtivo())
        i18n.fmt(&b2, "{s} · {s} · com som", "{s} · {s} · with sound", .{ quem, qual })
    else
        i18n.fmt(&b2, "{s} · {s}", "{s} · {s}", .{ quem, qual });
    // O codificador em uso ("NVENC", "VA-API (Intel)", "libx264"…).
    var b4: [224]u8 = undefined;
    const enc = tela_envia.codificadorNome();
    const resumo = if (enc.len > 0) std.fmt.bufPrint(&b4, "{s} · {s}", .{ resumo0, enc }) catch resumo0 else resumo0;
    const rr: d.Rect = .{ .x = px, .y = r.y + 46, .w = pw, .h = 20 };
    _ = d.textClipped(dl, ctx.ui.get(.regular), 13, px, r.y + 48, ctx.col(.muted), resumo, pw);
    if (enc.len > 0) d.tip(ctx, rr, if (tela_envia.naPlaca()) i18n.tr("Codificando na placa de vídeo.", "Encoding on the graphics card.") else i18n.tr("Codificando no processador.", "Encoding on the CPU."), ctx.hovering(rr));
    // O som, embaixo do resumo: o que está indo, ou o porquê de não estar.
    if (som) |t| {
        const cor = switch (t.tom) {
            .info, .fraco => ctx.col(.muted),
            .aviso => ctx.col(.idle),
            .erro => ctx.col(.danger),
        };
        const sh = inbox.wrapText(dl, ctx.ui.get(.regular), 12.5, px, r.y + 70, pw, t.texto, 2, cor);
        const som_r: d.Rect = .{ .x = px, .y = r.y + 70, .w = pw, .h = sh };
        qa.mark(som_r, "{s}", .{if (t.tom == .erro or t.tom == .fraco) "screen-sound-problem" else "screen-sound-source"});
        // Duas linhas não bastam para uma mensagem longa do PipeWire: inteira na dica.
        d.tip(ctx, som_r, t.texto, ctx.hovering(som_r));
    }
    if (!ctx.st.tela_foco) {
        const vr: d.Rect = .{ .x = px, .y = r.y + 76 + som_h, .w = pw, .h = 30 };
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
