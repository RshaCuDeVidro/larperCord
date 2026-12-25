//! Tela de configurações (estilo Discord): menu à esquerda, página à direita.
//! Usa as cores e fontes do tema atual, então combina com qualquer tema.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const icons = @import("icons.zig");
const S = @import("settings_state.zig");
const fonts_mod = @import("fonts.zig");
const i18n = @import("i18n.zig");
const custom = @import("../theme/custom.zig");
const Preview = @import("../theme/manager.zig").Preview;
const rede = @import("settings_rede.zig");
const dropdown = @import("dropdown.zig");
const tray = @import("../platform/tray.zig");
const inbox = @import("inbox.zig");
const mem_use_mod = @import("../core/mem_use.zig");
const mem_partes = @import("../core/mem_partes.zig");
const teclas = @import("teclas.zig");
const atalhos_mod = @import("atalhos.zig");
const sys = @import("../platform/sys.zig");
const mascote = @import("mascote.zig");
const i18n_pasta = @import("i18n_pasta.zig");
const attachments = @import("attachments.zig");
const types = @import("../core/types.zig");
const sbusca = @import("settings_busca.zig");
const coleta = @import("coleta.zig");
const Action = @import("../core/event.zig").Action;
const insp = @import("../inspect/captura.zig");

// O `label` (português) é também a marca do QA (settings:…); os outros idiomas
// saem de `label_en` pelo i18n/<idioma>.kdl.
const Section = struct {
    title: []const u8,
    title_en: []const u8,
    items: []const struct { page: S.Page, label: []const u8, label_en: []const u8 },
};

/// A troca de atalho que não deu (Page.keyRowEditable): em qual ação, o porquê e, se
/// já é de outra, de qual.
var key_problem_for: ?teclas.Acao = null;
/// O que não deu na última troca: o motivo de `pode`, ou o "Padrão" que bateria em outra ação.
const KeyProblem = enum { sem_modificador, reservado, altgr, em_uso, padrao_em_uso, som_em_uso };
var key_problem: KeyProblem = .em_uso;
var key_problem_owner: teclas.Acao = .paleta;
/// O som da mesa que já toca com a combinação escolhida (`.som_em_uso`).
var key_problem_som: [64]u8 = undefined;
var key_problem_som_len: usize = 0;

pub const sections = [_]Section{
    .{ .title = "CONFIGURAÇÕES DE USUÁRIO", .title_en = "USER SETTINGS", .items = &.{
        .{ .page = .conta, .label = "Minha conta", .label_en = "My Account" },
        .{ .page = .privacidade, .label = "Privacidade", .label_en = "Privacy" },
        .{ .page = .privacidade_discord, .label = "Privacidade e segurança", .label_en = "Privacy & Safety" },
        .{ .page = .apps, .label = "Apps autorizados", .label_en = "Authorized Apps" },
        .{ .page = .dispositivos, .label = "Dispositivos", .label_en = "Devices" },
        .{ .page = .conexoes, .label = "Conexões", .label_en = "Connections" },
        .{ .page = .filtros, .label = "Alertas e filtros", .label_en = "Alerts & Filters" },
    } },
    .{ .title = "CONFIGURAÇÕES DO APLICATIVO", .title_en = "APP SETTINGS", .items = &.{
        .{ .page = .aparencia, .label = "Aparência", .label_en = "Appearance" },
        .{ .page = .mascote, .label = "Mascote", .label_en = "Mascot" },
        .{ .page = .acessibilidade, .label = "Acessibilidade", .label_en = "Accessibility" },
        .{ .page = .animacoes, .label = "Animações", .label_en = "Animations" },
        .{ .page = .chat, .label = "Chat", .label_en = "Chat" },
        .{ .page = .voz, .label = "Voz", .label_en = "Voice" },
        .{ .page = .notificacoes, .label = "Notificações", .label_en = "Notifications" },
        .{ .page = .atalhos, .label = "Atalhos de teclado", .label_en = "Keybinds" },
        .{ .page = .idioma, .label = "Idioma", .label_en = "Language" },
        .{ .page = .rede, .label = "Rede", .label_en = "Network" },
        .{ .page = .avancado, .label = "Avançado", .label_en = "Advanced" },
    } },
    .{ .title = "LARPERCORD", .title_en = "LARPERCORD", .items = &.{
        .{ .page = .recursos, .label = "Recursos", .label_en = "Features" },
        .{ .page = .desempenho, .label = "Desempenho", .label_en = "Performance" },
        .{ .page = .lsp, .label = "Erros no código", .label_en = "Code diagnostics" },
        .{ .page = .plugins, .label = "Plugins", .label_en = "Plugins" },
        .{ .page = .atualizacoes, .label = "Atualizações", .label_en = "Updates" },
        .{ .page = .novidades, .label = "Novidades", .label_en = "What's new" },
        .{ .page = .sobre, .label = "Sobre", .label_en = "About" },
    } },
};

/// Itens do menu, com o "Sair" do fim.
const menu_items = blk: {
    var n: usize = 1;
    for (sections) |sec| n += sec.items.len;
    break :blk n;
};

/// Textos das configurações que não couberam na área deles: um botão mais largo que a
/// página, um rótulo que passa por baixo do interruptor, uma opção maior que o botão
/// mesmo com a fonte menor. Só os builds de debug contam; o QA confere todas as páginas
/// em russo e japonês (qa_paineis.zig). `last_overflow`: o último, para a falha dizer qual.
pub var overflows: std.atomic.Value(u32) = .init(0);
pub var last_overflow: [160]u8 = undefined;
pub var last_overflow_len: usize = 0;
const count_overflows = @import("builtin").mode == .debug;

pub fn noteOverflow(text: []const u8) void {
    if (comptime !count_overflows) return;
    // A busca lendo as páginas fora da tela (ui/coleta.zig) mede o mesmo texto de novo.
    if (coleta.ativa) return;
    _ = overflows.fetchAdd(1, .monotonic);
    const n = d.utf8Prefix(text, last_overflow.len).len;
    @memcpy(last_overflow[0..n], text[0..n]);
    last_overflow_len = n;
}

/// O tamanho de fonte que faz `text` caber em `avail`, de `size` até `min` (abaixo disso o
/// texto fica ilegível, e conta como estouro).
pub fn fitSize(font: *c.ImFont, size: f32, min: f32, text: []const u8, avail: f32) f32 {
    const tw = d.width(font, size, text);
    if (tw <= avail) return size;
    const k = @max(min, @floor(size * avail / tw * 2) / 2);
    if (d.width(font, k, text) > avail) noteOverflow(text);
    return k;
}

/// A lista de idiomas: seguir o sistema, português e inglês (no código) e cada arquivo de
/// tradução (os embutidos e os da pasta), com quanto dos textos do app ele traduz. Nada
/// aqui sabe quais idiomas existem: a lista vem de ui/i18n.zig.
fn languageRows(p: *Page, s: *S.Settings) void {
    const ctx = p.ctx;
    const langs = i18n.languages();
    const saved = s.language_code.slice();
    // A linha marcada: seguir o sistema, ou o idioma salvo (um arquivo que saiu da pasta
    // não marca nenhuma).
    const sel: ?usize = if (saved.len == 0) 0 else if (i18n.match(saved)) |i| i + 1 else null;
    for (0..langs.len + 1) |row| {
        const l: ?*const i18n.Info = if (row == 0) null else &langs[row - 1];
        var nb: [192]u8 = undefined;
        var db: [192]u8 = undefined;
        // Os nomes ficam sempre na própria língua (com o inglês ao lado, se o arquivo diz).
        const label: []const u8 = if (l) |x|
            (if (x.english.len > 0 and x.kind == .file) std.fmt.bufPrint(&nb, "{s} ({s})", .{ x.name, x.english }) catch x.name else x.name)
        else
            i18n.tr("Seguir o sistema", "Follow system");
        // A segunda linha: o idioma que "seguir o sistema" dá agora, ou de onde vem o arquivo.
        const desc: []const u8 = if (l) |x| blk: {
            if (x.user_name.len == 0) break :blk "";
            break :blk if (x.packed_data != null)
                i18n.fmt(&db, "Com {s} da pasta de traduções por cima", "With {s} from the translations folder on top", .{x.user_name})
            else
                i18n.fmt(&db, "{s}, da pasta de traduções", "{s}, from the translations folder", .{x.user_name});
        } else blk: {
            const now = i18n.match(i18n.system()) orelse 1;
            break :blk i18n.fmt(&db, "Agora: {s}", "Now: {s}", .{langs[now].name});
        };
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = if (desc.len > 0) @as(f32, 60) else 44 };
        if (coleta.ativa) {
            sbusca.registra(.item, label, desc);
            p.y += r.h + 8;
            continue;
        }
        const hb = d.hit(ctx, p.id(), r);
        qa.mark(r, "lang:{s}", .{if (l) |x| x.code else "system"});
        sbusca.aqui(ctx, p.dl, .item, label, r);
        if (hb.clicked) {
            const code: []const u8 = if (l) |x| x.code else "";
            s.language_code.set(code);
            s.language = i18n.legacyNumber(code);
        }
        const on = sel != null and sel.? == row;
        d.rect(p.dl, r, if (on) ctx.col(.selected) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), ctx.th.radius);
        const cx = r.x + 22;
        const cy = r.y + 22;
        c.ImDrawList_AddCircleEx(p.dl, d.v(cx, cy), 9, (if (on) ctx.col(.accent) else ctx.col(.muted)).u(), 0, 2, 0);
        if (on) d.circle(p.dl, cx, cy, 5, ctx.col(.accent));
        // Quanto está traduzido, à direita.
        var avail = r.w - 56;
        if (row > 0) {
            if (i18n.coverage(row - 1)) |pm| {
                var pb: [8]u8 = undefined;
                // Menos de 1%, mas alguma coisa: "<1%" (e não um "0%" que parece vazio).
                const pct = if (pm > 0 and pm < 10) "<1%" else std.fmt.bufPrint(&pb, "{d}%", .{pm / 10}) catch "";
                const pw = d.width(p.font(.semibold), 14, pct);
                d.text(p.dl, p.font(.semibold), 14, r.right() - 14 - pw, r.y + 13, if (pm >= 1000) ctx.col(.muted) else ctx.col(.faint), pct);
                avail -= pw + 16;
            }
        }
        if (d.width(p.font(.medium), 15, label) > avail) noteOverflow(label);
        _ = d.textClipped(p.dl, p.font(.medium), 15, r.x + 44, r.y + 12, ctx.col(.text), label, avail);
        if (desc.len > 0) {
            if (d.width(p.font(.regular), 13, desc) > r.w - 56) noteOverflow(desc);
            _ = d.textClipped(p.dl, p.font(.regular), 13, r.x + 44, r.y + 34, ctx.col(.muted), desc, r.w - 56);
        }
        p.y += r.h + 8;
    }
    p.y += 8;
}

/// "Ausente" sozinho (app_ausente.zig): ligar e depois de quanto tempo.
fn idleRows(p: *Page, s: *S.Settings) void {
    p.heading(i18n.tr("Ausente", "Idle"));
    p.toggle(i18n.tr("Ficar ausente sozinho", "Go idle automatically"), i18n.tr(
        "Depois de um tempo sem mexer no computador, o seu status aparece como Ausente (menos em Não perturbe e Invisível) e as notificações vão para o celular, como no Discord do computador; volta no primeiro toque. Com a janela escondida na bandeja, elas sempre vão para o celular.",
        "After a while without using your computer, your status shows as Idle (except in Do Not Disturb and Invisible) and notifications go to your phone, like the Discord desktop app; it comes back as soon as you use it. While the window is hidden in the tray, they always go to your phone.",
    ), &s.auto_idle);
    if (!s.auto_idle) return;
    const mins = [_]u8{ 5, 10, 15, 30 };
    idle_choice = 1;
    for (mins, 0..) |m, k| {
        if (s.idle_minutes >= m) idle_choice = @intCast(k);
    }
    p.segmented(&.{ i18n.tr("5 min", "5 min"), i18n.tr("10 min", "10 min"), i18n.tr("15 min", "15 min"), i18n.tr("30 min", "30 min") }, &idle_choice);
    s.idle_minutes = mins[idle_choice];
}

/// A opção de `idleRows` (fora da pilha: a animação do seletor vai pelo endereço).
var idle_choice: u8 = 1;

/// "Ajustar…" num cartão de Configurações → Recursos: a página das outras opções abre,
/// rola até a opção daquele recurso e ela pisca uns segundos. O campo é o índice em
/// `settings_state.fields()` (null: só a página).
var highlight_field: ?usize = null;
var highlight_from_ms: i64 = 0;
var highlight_scrolled = false;
/// A página trocou pelo menu: a próxima começa do topo.
var page_top = false;
const highlight_ms: i64 = 2400;

pub fn jumpTo(ctx: *d.Ctx, pg: S.Page, field: ?usize) void {
    ctx.st.settings.page = pg;
    highlight_field = field;
    highlight_from_ms = ctx.now_ms;
    highlight_scrolled = false;
    // Uma página sem a opção (ela some com outra desligada) começa do topo.
    c.ImGui_SetScrollY(0);
}

/// `value` é a opção que veio do "Ajustar…"? Na primeira vez, a página rola até ela; e a
/// moldura pisca até o tempo acabar.
fn highlightRow(p: *Page, value: *const anyopaque, r: d.Rect) void {
    const f = highlight_field orelse return;
    const ctx = p.ctx;
    const base = @intFromPtr(&ctx.st.settings);
    const at = @intFromPtr(value);
    if (at < base or at - base != S.fields()[f].offset) return;
    const age = ctx.now_ms - highlight_from_ms;
    if (age > highlight_ms) {
        highlight_field = null;
        return;
    }
    if (!highlight_scrolled) {
        highlight_scrolled = true;
        c.ImGui_SetScrollFromPosY(r.y - c.ImGui_GetWindowPos().y, 0.3);
    }
    const k = 1 - @as(f32, @floatFromInt(age)) / @as(f32, @floatFromInt(highlight_ms));
    const box = r.inset(-8, -6);
    d.rect(p.dl, box, ctx.col(.accent).alpha(0.10 * k), ctx.th.radius + 2);
    d.border(p.dl, box, ctx.col(.accent).alpha(k), ctx.th.radius + 2, 2);
    qa.mark(box, "settings-highlight", .{});
    anim.active = true;
}

/// Estado de desenho de uma página (posição corrente, largura útil).
const Page = struct {
    ctx: *d.Ctx,
    dl: *c.ImDrawList,
    x: f32,
    y: f32,
    w: f32,
    ids: usize = 0,
    /// Marcações do QA para o que é só texto (o QA confere que nada se sobrepõe).
    marks: usize = 0,
    /// Fim do último botão e, depois de `sameLine`, onde vem o próximo.
    button_end: f32 = 0,
    line_x: ?f32 = null,

    pub fn id(p: *Page) usize {
        p.ids += 1;
        return p.ids;
    }

    pub fn markText(p: *Page, r: d.Rect) void {
        qa.mark(r, "pg:{d}", .{p.marks});
        p.marks += 1;
    }

    pub fn font(p: *Page, wt: d.Weight) *c.ImFont {
        return p.ctx.ui.get(wt);
    }

    pub fn title(p: *Page, t: []const u8) void {
        // O nome da página já entra na busca pelo menu.
        if (coleta.ativa) {
            p.y += 44;
            return;
        }
        d.text(p.dl, p.font(.bold), 22, p.x, p.y, p.ctx.col(.text), t);
        p.markText(.{ .x = p.x, .y = p.y, .w = d.width(p.font(.bold), 22, t), .h = 28 });
        p.y += 44;
    }

    /// Uma linha de texto solta, que ocupa `advance` de altura.
    pub fn line(p: *Page, wt: d.Weight, size: f32, col: d.Rgba, t: []const u8, advance: f32) void {
        if (coleta.ativa) {
            sbusca.registra(.nota, t, "");
            p.y += advance;
            return;
        }
        if (d.width(p.font(wt), size, t) > p.w) noteOverflow(t);
        const tw = d.textClipped(p.dl, p.font(wt), size, p.x, p.y, col, t, p.w);
        p.markText(.{ .x = p.x, .y = p.y, .w = tw, .h = advance - 4 });
        sbusca.aqui(p.ctx, p.dl, .nota, t, .{ .x = p.x, .y = p.y, .w = p.w, .h = advance - 4 });
        p.y += advance;
    }

    pub fn heading(p: *Page, t: []const u8) void {
        p.y += 8;
        if (coleta.ativa) {
            sbusca.registra(.titulo, t, "");
            p.y += 26;
            return;
        }
        var buf: [96]u8 = undefined;
        const up = d.upper(&buf, t);
        d.text(p.dl, p.font(.bold), 12, p.x, p.y, p.ctx.col(.muted), up);
        p.markText(.{ .x = p.x, .y = p.y, .w = d.width(p.font(.bold), 12, up), .h = 16 });
        sbusca.aqui(p.ctx, p.dl, .titulo, t, .{ .x = p.x, .y = p.y, .w = p.w, .h = 16 });
        p.y += 26;
    }

    /// Texto de apoio: quebra a linha em vez de passar da página.
    pub fn note(p: *Page, t: []const u8) void {
        if (coleta.ativa) {
            sbusca.registra(.nota, t, "");
            p.y += @round(inbox.wrapText(null, p.font(.regular), 13.5, p.x, p.y, p.w, t, 8, p.ctx.col(.faint)) + 7.4);
            return;
        }
        const h = inbox.wrapText(p.dl, p.font(.regular), 13.5, p.x, p.y, p.w, t, 8, p.ctx.col(.faint));
        p.markText(.{ .x = p.x, .y = p.y, .w = @min(d.width(p.font(.regular), 13.5, t), p.w), .h = h });
        sbusca.aqui(p.ctx, p.dl, .nota, t, .{ .x = p.x, .y = p.y, .w = p.w, .h = h });
        p.y += @round(h + 7.4);
    }

    pub fn divider(p: *Page) void {
        if (coleta.ativa) {
            p.y += 30;
            return;
        }
        p.y += 10;
        d.line(p.dl, p.x, p.y, p.x + p.w, p.y, p.ctx.col(.border).mix(p.ctx.col(.text), 0.03), 1);
        p.y += 20;
    }

    /// Linha com título, descrição e um interruptor à direita.
    pub fn toggle(p: *Page, label: []const u8, desc: []const u8, value: *bool) void {
        p.toggleIf(label, desc, value, true);
    }

    /// `enabled` falso: a opção aparece apagada e o clique não muda nada (quem
    /// chama explica o motivo logo abaixo, com `note`).
    pub fn toggleIf(p: *Page, label: []const u8, desc: []const u8, value: *bool, enabled: bool) void {
        const ctx = p.ctx;
        // A descrição quebra a linha (numa janela estreita, cortar perderia o que
        // a opção faz), e a linha cresce junto.
        const desc_w = p.w - 80;
        const desc_h = if (desc.len > 0) inbox.wrapText(null, p.font(.regular), 13.5, 0, 0, desc_w, desc, 6, ctx.col(.muted)) else 0;
        const row_h: f32 = if (desc.len > 0) 58 + @round(@max(desc_h - 19, 0)) else 40;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = row_h };
        if (coleta.ativa) {
            sbusca.registra(.opcao, label, desc);
            p.y += row_h + 6;
            return;
        }
        sbusca.aqui(ctx, p.dl, .opcao, label, .{ .x = r.x, .y = r.y, .w = r.w, .h = row_h - 10 });
        const k_id = p.id();
        const hb = d.hit(ctx, k_id, r);
        // Apagada não é um botão: a varredura do QA ("clicar em tudo") não a cobra.
        if (enabled) qa.mark(r, "toggle:{s}", .{label}) else qa.mark(r, "toggle-off:{s}", .{label});
        if (hb.clicked and enabled) value.* = !value.*;
        highlightRow(p, value, .{ .x = r.x, .y = r.y, .w = r.w, .h = row_h - 10 });
        const fade: f32 = if (enabled) 1 else 0.45;
        // O rótulo não pode passar por baixo do interruptor.
        if (d.width(p.font(.medium), 16, label) > desc_w) noteOverflow(label);
        d.text(p.dl, p.font(.medium), 16, r.x, r.y + 4, ctx.col(.text).alpha(fade), label);
        if (desc.len > 0) _ = inbox.wrapText(p.dl, p.font(.regular), 13.5, r.x, r.y + 28, desc_w, desc, 6, ctx.col(.muted).alpha(fade));
        // Interruptor.
        const sw: d.Rect = .{ .x = r.right() - 44, .y = r.y + 4, .w = 40, .h = 24 };
        const on = anim.to(anim.id("sw", k_id + @as(usize, @backingInt(ctx.st.settings.page)) * 1000), if (value.*) 1 else 0, 22);
        d.rect(p.dl, sw, ctx.col(.faint).mix(ctx.col(.accent), on).alpha(fade), 12);
        const kx = sw.x + 12 + on * 16;
        d.circle(p.dl, kx, sw.y + 12, 9, d.Rgba.white.alpha(fade));
        const ink = ctx.col(.faint).mix(ctx.col(.accent), on).alpha(fade);
        if (on > 0.5) {
            d.line(p.dl, kx - 4, sw.y + 12, kx - 1, sw.y + 15, ink, 2);
            d.line(p.dl, kx - 1, sw.y + 15, kx + 4, sw.y + 9, ink, 2);
        } else {
            d.line(p.dl, kx - 3, sw.y + 9, kx + 3, sw.y + 15, ink, 2);
            d.line(p.dl, kx + 3, sw.y + 9, kx - 3, sw.y + 15, ink, 2);
        }
        p.y += row_h;
        d.line(p.dl, r.x, p.y - 8, r.right(), p.y - 8, ctx.col(.border), 1);
        p.y += 6;
    }

    /// Controle deslizante com valor em texto.
    pub fn slider(p: *Page, label: []const u8, value: *f32, min: f32, max: f32, comptime fmt: []const u8, scale: f32) void {
        const ctx = p.ctx;
        if (coleta.ativa) {
            sbusca.registra(.deslizante, label, "");
            p.y += 70;
            return;
        }
        sbusca.aqui(ctx, p.dl, .deslizante, label, .{ .x = p.x, .y = p.y, .w = p.w, .h = 62 });
        d.text(p.dl, p.font(.medium), 16, p.x, p.y, ctx.col(.text), label);
        p.y += 30;
        const tr: d.Rect = .{ .x = p.x + 6, .y = p.y + 6, .w = p.w - 80, .h = 8 };
        const k = (value.* - min) / (max - min);
        const hr: d.Rect = .{ .x = tr.x - 8, .y = tr.y - 10, .w = tr.w + 16, .h = 28 };
        const hb = d.hit(ctx, p.id(), hr);
        qa.mark(hr, "slider:{s}", .{label});
        if (hb.held) {
            const t = std.math.clamp((ctx.mouse.x - tr.x) / tr.w, 0, 1);
            value.* = min + t * (max - min);
        }
        d.rect(p.dl, tr, ctx.col(.elevated).mix(ctx.col(.text), 0.08), 4);
        d.rect(p.dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, ctx.col(.accent), 4);
        const kx = tr.x + tr.w * k;
        d.shadow(p.dl, .{ .x = kx - 7, .y = tr.y - 7, .w = 14, .h = 22 }, 4, 4, ctx.col(.shadow));
        d.rect(p.dl, .{ .x = kx - 6, .y = tr.y - 8, .w = 12, .h = 24 }, d.Rgba.white, 3);
        var buf: [32]u8 = undefined;
        const txt = std.fmt.bufPrint(&buf, fmt, .{value.* * scale}) catch "";
        d.text(p.dl, p.font(.semibold), 14, tr.right() + 22, tr.y - 5, ctx.col(.muted), txt);
        p.y += 40;
    }

    /// Escolha entre opções (clique alterna, como um menu compacto).
    fn select(p: *Page, label: []const u8, options: []const []const u8, value: *u8) void {
        const ctx = p.ctx;
        if (coleta.ativa) {
            sbusca.registra(.item, label, "");
            for (options) |o| sbusca.registra(.escolha, o, label);
            p.y += 76;
            return;
        }
        sbusca.aqui(ctx, p.dl, .item, label, .{ .x = p.x, .y = p.y, .w = p.w, .h = 64 });
        d.text(p.dl, p.font(.bold), 12, p.x, p.y, ctx.col(.muted), label);
        p.y += 22;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 42 };
        const hb = d.hit(ctx, p.id(), r);
        qa.mark(r, "select:{s}", .{label});
        if (hb.clicked) value.* = @intCast((@as(usize, value.*) + 1) % options.len);
        d.rect(p.dl, r, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), ctx.th.radius);
        d.border(p.dl, r, if (hb.hovered) ctx.col(.accent).alpha(0.6) else ctx.col(.border), ctx.th.radius, 1);
        d.text(p.dl, p.font(.medium), 15, r.x + 12, d.centerY(r, 15), ctx.col(.text), options[@min(value.*, options.len - 1)]);
        icons.chevron(p.dl, r.right() - 20, r.y + 21, ctx.col(.muted).u(), 1);
        p.y += 54;
    }

    fn radio(p: *Page, options: []const []const u8, descs: []const []const u8, value: *u8) void {
        const ctx = p.ctx;
        for (options, 0..) |o, i| {
            const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = if (descs.len > i) @as(f32, 60) else 44 };
            if (coleta.ativa) {
                sbusca.registra(.escolha, o, if (descs.len > i) descs[i] else "");
                p.y += r.h + 8;
                continue;
            }
            sbusca.aqui(ctx, p.dl, .escolha, o, r);
            const hb = d.hit(ctx, p.id(), r);
            qa.mark(r, "radio:{s}", .{o});
            if (hb.clicked) value.* = @intCast(i);
            const sel = value.* == i;
            d.rect(p.dl, r, if (sel) ctx.col(.selected) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), ctx.th.radius);
            const cx = r.x + 22;
            const cy = r.y + 22;
            c.ImDrawList_AddCircleEx(p.dl, d.v(cx, cy), 9, (if (sel) ctx.col(.accent) else ctx.col(.muted)).u(), 0, 2, 0);
            if (sel) d.circle(p.dl, cx, cy, 5, ctx.col(.accent));
            if (d.width(p.font(.medium), 15, o) > r.w - 56) noteOverflow(o);
            d.text(p.dl, p.font(.medium), 15, r.x + 44, r.y + 12, ctx.col(.text), o);
            if (descs.len > i) {
                if (d.width(p.font(.regular), 13, descs[i]) > r.w - 56) noteOverflow(descs[i]);
                d.text(p.dl, p.font(.regular), 13, r.x + 44, r.y + 34, ctx.col(.muted), descs[i]);
            }
            p.y += r.h + 8;
        }
        p.y += 8;
    }

    /// Botões lado a lado, um selecionado (como no Discord).
    /// Bolinhas de cor (0 = "do tema", depois a paleta).
    fn swatches(p: *Page, colors: []const u32, value: *u8) void {
        const ctx = p.ctx;
        const s: f32 = 40;
        if (coleta.ativa) {
            p.y += s + 24;
            return;
        }
        for (0..colors.len + 1) |i| {
            const r: d.Rect = .{ .x = p.x + @as(f32, @floatFromInt(i)) * (s + 12), .y = p.y, .w = s, .h = s };
            const hb = d.hit(ctx, p.id(), r);
            qa.mark(r, "accent:{d}", .{i});
            if (hb.clicked) value.* = @intCast(i);
            const col = if (i == 0) p.ctx.th.c(.accent) else d.Rgba.hex(colors[i - 1]);
            d.circle(p.dl, r.x + s / 2, r.y + s / 2, s / 2 - (if (hb.hovered) @as(f32, 0) else 2), col);
            if (i == 0) {
                // "Do tema": meia bolinha com a cor do tema e um T.
                const tw = d.width(p.font(.bold), 14, "T");
                d.text(p.dl, p.font(.bold), 14, r.x + (s - tw) / 2, d.centerY(r, 14), p.ctx.col(.accent_text), "T");
            }
            if (value.* == i) c.ImDrawList_AddCircleEx(p.dl, d.v(r.x + s / 2, r.y + s / 2), s / 2 + 4, ctx.col(.text).u(), 0, 2.5, 0);
            d.tip(ctx, r, if (i == 0) i18n.tr("Cor do tema", "Theme color") else i18n.tr("Usar esta cor", "Use this color"), hb.hovered);
        }
        p.y += s + 24;
    }

    pub fn segmented(p: *Page, options: []const []const u8, value: *u8) void {
        const ctx = p.ctx;
        if (coleta.ativa) {
            for (options) |o| sbusca.registra(.escolha, o, "");
            p.y += 60;
            return;
        }
        highlightRow(p, value, .{ .x = p.x, .y = p.y, .w = p.w, .h = 44 });
        const gap: f32 = 8;
        const bw = (p.w - gap * @as(f32, @floatFromInt(options.len - 1))) / @as(f32, @floatFromInt(options.len));
        for (options, 0..) |o, i| {
            const r: d.Rect = .{ .x = p.x + @as(f32, @floatFromInt(i)) * (bw + gap), .y = p.y, .w = bw, .h = 44 };
            const hid = p.id();
            const hb = d.hit(ctx, hid, r);
            qa.mark(r, "seg:{s}", .{o});
            sbusca.aqui(ctx, p.dl, .escolha, o, r);
            if (hb.clicked) value.* = @intCast(i);
            const sel = value.* == i;
            // A chave mistura o endereço do valor com o id do botão: o endereço sozinho não
            // basta quando o valor é uma variável local (várias linhas do mesmo seletor,
            // como as três de mídia sensível em Privacidade e segurança, caem no mesmo
            // endereço da pilha e acendiam juntas com o mouse em cima de uma).
            const k = anim.to(anim.id("seg", (@as(u64, @intFromPtr(value)) << 16) ^ hid), if (sel) 1 else if (hb.hovered) 0.4 else 0, 20);
            d.rect(p.dl, r, ctx.col(.rail).alpha(0.6).mix(ctx.col(.accent).alpha(0.22), k), ctx.th.radius + 2);
            d.border(p.dl, r, if (sel) ctx.col(.accent) else ctx.col(.border), ctx.th.radius + 2, if (sel) 2 else 1);
            // Uma opção longa (russo, alemão) diminui a fonte em vez de passar da borda.
            const fs = fitSize(p.font(.semibold), 15, 11, o, r.w - 12);
            const tw = d.width(p.font(.semibold), fs, o);
            d.text(p.dl, p.font(.semibold), fs, r.x + (r.w - tw) / 2, d.centerY(r, fs), if (sel) ctx.col(.text) else ctx.col(.muted), o);
        }
        p.y += 60;
    }

    /// Quanto um botão ocupa na página.
    const button_step: f32 = 44;

    /// O botão anda com o cursor da página, como tudo aqui: quem vem depois nunca
    /// cai em cima dele. Dois na mesma linha: `sameLine` entre eles.
    pub fn button(p: *Page, label: []const u8, danger: bool) bool {
        const ctx = p.ctx;
        const r = p.buttonRect(label);
        if (coleta.ativa) {
            sbusca.registra(.botao, label, "");
            return false;
        }
        sbusca.aqui(ctx, p.dl, .botao, label, r);
        const hb = d.hit(ctx, p.id(), r);
        qa.mark(r, "button:{s}", .{label});
        const base = if (danger) ctx.col(.danger) else ctx.col(.accent);
        d.rect(p.dl, r, if (hb.hovered) base.mix(d.Rgba.black, 0.12) else base, ctx.th.radius);
        d.text(p.dl, p.font(.semibold), 14, r.x + 16, d.centerY(r, 14), if (danger) d.Rgba.white else ctx.col(.accent_text), label);
        return hb.clicked;
    }

    /// Um botão que não é a ação principal da página: sem a cor de destaque.
    pub fn buttonSoft(p: *Page, label: []const u8) bool {
        const ctx = p.ctx;
        const r = p.buttonRect(label);
        if (coleta.ativa) {
            sbusca.registra(.botao, label, "");
            return false;
        }
        sbusca.aqui(ctx, p.dl, .botao, label, r);
        const hb = d.hit(ctx, p.id(), r);
        qa.mark(r, "button:{s}", .{label});
        d.rect(p.dl, r, ctx.col(.elevated).mix(ctx.col(.text), if (hb.hovered) @as(f32, 0.08) else 0), ctx.th.radius);
        d.border(p.dl, r, ctx.col(.border).mix(ctx.col(.text), 0.08), ctx.th.radius, 1);
        d.text(p.dl, p.font(.semibold), 14, r.x + 16, d.centerY(r, 14), ctx.col(.text), label);
        return hb.clicked;
    }

    /// Onde vai o próximo botão; o cursor da página já anda.
    fn buttonRect(p: *Page, label: []const u8) d.Rect {
        const r: d.Rect = .{ .x = p.line_x orelse p.x, .y = p.y, .w = d.width(p.font(.semibold), 14, label) + 32, .h = 36 };
        if (r.right() > p.x + p.w + 0.5) noteOverflow(label);
        p.line_x = null;
        p.button_end = r.right();
        p.y += button_step;
        return r;
    }

    /// O próximo botão fica ao lado do último, em vez de embaixo.
    pub fn sameLine(p: *Page) void {
        p.y -= button_step;
        p.line_x = p.button_end + 8;
    }

    fn keyRow(p: *Page, action: []const u8, keys: []const u8) void {
        const ctx = p.ctx;
        if (coleta.ativa) {
            sbusca.registra(.atalho, action, keys);
            p.y += 44;
            return;
        }
        sbusca.aqui(ctx, p.dl, .atalho, action, .{ .x = p.x, .y = p.y, .w = p.w, .h = 36 });
        p.markText(.{ .x = p.x, .y = p.y, .w = p.w, .h = 36 });
        d.text(p.dl, p.font(.medium), 15, p.x, p.y + 8, ctx.col(.text), action);
        // Da direita para a esquerda: alternativas separadas por " / " e, em cada uma,
        // as teclas unidas por "+" ("Ctrl +" é Ctrl com a tecla +), como o site mostra.
        var x = p.x + p.w;
        var alts = std.mem.splitBackwardsSequence(u8, keys, " / ");
        var first = true;
        while (alts.next()) |alt| {
            if (!first) {
                x -= d.width(p.font(.medium), 14, "/") + 8;
                d.text(p.dl, p.font(.medium), 14, x, p.y + 9, ctx.col(.muted), "/");
                x -= 8;
            }
            first = false;
            const sp = std.mem.lastIndexOfScalar(u8, alt, ' ');
            if (sp != null and alt.len - sp.? == 2) {
                p.keyCap(&x, alt[sp.? + 1 ..]);
                p.keyCap(&x, alt[0..sp.?]);
                continue;
            }
            var it = std.mem.splitBackwardsScalar(u8, alt, '+');
            while (it.next()) |k| p.keyCap(&x, k);
        }
        p.y += 44;
    }

    /// Uma linha de atalho que dá para trocar (#18): clicar nas teclas espera a
    /// combinação nova (Esc cancela); a que não pode ser explica por quê embaixo, e a
    /// trocada ganha o "Padrão" para voltar.
    fn keyRowEditable(p: *Page, action: []const u8, acao: teclas.Acao) void {
        const ctx = p.ctx;
        const kb = &ctx.st.teclas;
        if (coleta.ativa) {
            // Só o nome e as teclas de agora: a troca (o Esc, a combinação) é da página.
            var kl: [64]u8 = undefined;
            sbusca.registra(.atalho, action, teclas.label(kb, acao, &kl));
            p.y += 44;
            if (key_problem_for == acao) p.y += 18;
            return;
        }
        sbusca.aqui(ctx, p.dl, .atalho, action, .{ .x = p.x, .y = p.y, .w = p.w, .h = 36 });
        const capturing = teclas.capturing == acao;
        if (capturing) {
            if (c.ImGui_IsKeyPressedEx(c.ImGuiKey_Escape, false)) {
                teclas.endCapture(c.ImGuiKey_Escape);
                key_problem_for = null;
            } else if (teclas.captured(ctx.io)) |cb| {
                key_problem_for = acao;
                switch (kb.pode(acao, cb)) {
                    // Um som da mesa já toca com ela: os dois disparariam juntos.
                    .ok => if (@import("mesa_som.zig").somDoAtalho(cb)) |nome| {
                        key_problem = .som_em_uso;
                        const n = @min(nome.len, key_problem_som.len);
                        @memcpy(key_problem_som[0..n], nome[0..n]);
                        key_problem_som_len = n;
                    } else {
                        kb.set(acao, cb);
                        teclas.endCapture(teclas.imguiKey(cb.key));
                        key_problem_for = null;
                        ctx.act(.save_settings);
                    },
                    .sem_modificador => key_problem = .sem_modificador,
                    .reservado => key_problem = .reservado,
                    .altgr => key_problem = .altgr,
                    .em_uso => {
                        key_problem = .em_uso;
                        key_problem_owner = kb.dono(cb, acao) orelse acao;
                    },
                }
            }
        }
        const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 36 };
        p.markText(row);
        d.text(p.dl, p.font(.medium), 15, p.x, p.y + 8, ctx.col(.text), action);
        // As teclas (ou o pedido) num botão à direita.
        var lb: [64]u8 = undefined;
        const keys = teclas.label(kb, acao, &lb);
        const wait = i18n.tr("Aperte a combinação… (Esc cancela)", "Press the keys… (Esc cancels)");
        // Sem atalho: a ação não tem um de fábrica (parar os sons da mesa), ou a combinação
        // padrão é de uma troca que a pessoa fez para outra ação (ui/atalhos.zig `de`).
        const none = i18n.tr("sem atalho", "no shortcut");
        const shown_w = if (capturing) d.width(p.font(.medium), 13, wait) + 20 else if (keys.len == 0) d.width(p.font(.medium), 13, none) + 20 else keysWidth(p, keys) + 12;
        const br: d.Rect = .{ .x = p.x + p.w - shown_w, .y = p.y + 2, .w = shown_w, .h = 32 };
        const hb = d.hit(ctx, p.id(), br);
        qa.mark(br, "keybind:{s}", .{@tagName(acao)});
        if (hb.clicked) {
            teclas.capturing = if (capturing) null else acao;
            key_problem_for = null;
        }
        if (capturing) {
            qa.mark(br, "keybind-capturing:{s}", .{@tagName(acao)});
            d.rect(p.dl, br, ctx.col(.accent).alpha(0.18), ctx.th.radius);
            d.border(p.dl, br, ctx.col(.accent), ctx.th.radius, 1.5);
            d.text(p.dl, p.font(.medium), 13, br.x + 10, d.centerY(br, 13), ctx.col(.text), wait);
        } else if (keys.len == 0) {
            qa.mark(br, "keybind-none:{s}", .{@tagName(acao)});
            if (hb.hovered) d.rect(p.dl, br, ctx.col(.hover), ctx.th.radius);
            d.border(p.dl, br, ctx.col(.border), ctx.th.radius, 1);
            d.text(p.dl, p.font(.medium), 13, br.x + 10, d.centerY(br, 13), ctx.col(.muted), none);
            d.tip(ctx, br, i18n.tr("Clique para trocar", "Click to change"), hb.hovered);
        } else {
            if (hb.hovered) d.rect(p.dl, br, ctx.col(.hover), ctx.th.radius);
            var x = br.right() - 6;
            var alts = std.mem.splitBackwardsSequence(u8, keys, " / ");
            var first = true;
            while (alts.next()) |alt| {
                if (!first) {
                    x -= d.width(p.font(.medium), 14, "/") + 8;
                    d.text(p.dl, p.font(.medium), 14, x, p.y + 9, ctx.col(.muted), "/");
                    x -= 8;
                }
                first = false;
                var it = std.mem.splitBackwardsScalar(u8, alt, '+');
                while (it.next()) |k| p.keyCap(&x, k);
            }
            d.tip(ctx, br, i18n.tr("Clique para trocar", "Click to change"), hb.hovered);
        }
        // Trocado: "Padrão" volta para o de fábrica.
        if (kb.trocado(acao) and !capturing) {
            const reset = i18n.tr("Padrão", "Default");
            const rw = d.width(p.font(.medium), 12, reset) + 16;
            const rr: d.Rect = .{ .x = br.x - rw - 8, .y = p.y + 6, .w = rw, .h = 24 };
            const rh = d.hit(ctx, p.id(), rr);
            qa.mark(rr, "keybind-reset:{s}", .{@tagName(acao)});
            d.rect(p.dl, rr, if (rh.hovered) ctx.col(.hover) else ctx.col(.elevated), ctx.th.radius);
            d.text(p.dl, p.font(.medium), 12, rr.x + 8, d.centerY(rr, 12), ctx.col(.muted), reset);
            if (rh.clicked) {
                // Outra ação pegou uma tecla do padrão dela enquanto estava trocada:
                // voltar deixaria as duas na mesma tecla. Diz qual, e não volta.
                if (kb.donoDoPadrao(acao)) |o| {
                    key_problem_for = acao;
                    key_problem = .padrao_em_uso;
                    key_problem_owner = o;
                } else {
                    kb.set(acao, null);
                    key_problem_for = null;
                    ctx.act(.save_settings);
                }
            }
        }
        p.y += 44;
        if (key_problem_for == acao) {
            // Em russo e japonês o texto passa de 160 bytes.
            var mb: [400]u8 = undefined;
            const msg = switch (key_problem) {
                .sem_modificador => i18n.tr("Use junto Ctrl ou Alt (ou uma tecla F): uma letra sozinha dispararia ao digitar.", "Add Ctrl or Alt (or use an F key): a letter alone would fire while typing."),
                .reservado => i18n.tr("Essa combinação já é de outra coisa do app (copiar, colar, nova linha, tamanho da interface…).", "That combination already belongs to something else in the app (copy, paste, new line, interface size…)."),
                .altgr => i18n.tr("Ctrl+Alt com letra, número ou sinal é o AltGr em muitos teclados: dispararia ao digitar.", "Ctrl+Alt with a letter, number or symbol is AltGr on many keyboards: it would fire while typing."),
                .em_uso => blk: {
                    const o = atalhos_mod.deAcao(key_problem_owner);
                    break :blk i18n.fmt(&mb, "Essa já é o atalho de \"{s}\".", "That's already the shortcut for \"{s}\".", .{i18n.tr(o.pt, o.en)});
                },
                .padrao_em_uso => blk: {
                    const o = atalhos_mod.deAcao(key_problem_owner);
                    break :blk i18n.fmt(&mb, "O padrão desta agora é o atalho de \"{s}\": troque aquele primeiro.", "Its default is now the shortcut for \"{s}\": change that one first.", .{i18n.tr(o.pt, o.en)});
                },
                .som_em_uso => i18n.fmt(&mb, "Essa já toca \"{s}\" na mesa de som.", "That already plays \"{s}\" on the soundboard.", .{key_problem_som[0..key_problem_som_len]}),
            };
            qa.mark(.{ .x = p.x, .y = p.y - 6, .w = p.w, .h = 18 }, "keybind-problem", .{});
            d.text(p.dl, p.font(.regular), 12.5, p.x, p.y - 6, ctx.col(.danger), msg);
            p.y += 18;
        }
    }

    fn keysWidth(p: *Page, keys: []const u8) f32 {
        var wd: f32 = 0;
        var alts = std.mem.splitSequence(u8, keys, " / ");
        var first = true;
        while (alts.next()) |alt| {
            if (!first) wd += d.width(p.font(.medium), 14, "/") + 16;
            first = false;
            var it = std.mem.splitScalar(u8, alt, '+');
            while (it.next()) |k| wd += d.width(p.font(.semibold), 13, k) + 24;
        }
        return wd;
    }

    fn keyCap(p: *Page, x: *f32, k: []const u8) void {
        const ctx = p.ctx;
        const kw = d.width(p.font(.semibold), 13, k) + 18;
        x.* -= kw;
        const kr: d.Rect = .{ .x = x.*, .y = p.y + 4, .w = kw, .h = 28 };
        d.rect(p.dl, kr, ctx.col(.elevated), 6);
        d.rect(p.dl, .{ .x = kr.x, .y = kr.bottom() - 3, .w = kr.w, .h = 3 }, d.Rgba.black.alpha(0.25), 3);
        d.text(p.dl, p.font(.semibold), 13, kr.x + 9, kr.y + 5, ctx.col(.text), k);
        x.* -= 6;
    }
};

/// O fundo da página escolhida no menu, que desliza (ui/realce.zig).
var realce_menu: @import("realce.zig").Realce = .{};
/// Quanto o menu rolou (só numa janela baixa, em que ele não cabe).
var menu_rolagem: f32 = 0;

/// Um item do menu que rola: só a parte dele que aparece pega o mouse (a de cima passaria
/// por baixo do campo da busca e tomaria o clique dele).
fn hitMenu(ctx: *d.Ctx, id: usize, r: d.Rect, topo: f32, fundo: f32) d.Hit {
    const y0 = @max(r.y, topo);
    const y1 = @min(r.bottom(), fundo);
    if (y1 - y0 < 2) return .{ .hovered = false, .clicked = false, .held = false, .middle = false, .right = false, .ctrl = false };
    return d.hit(ctx, id, .{ .x = r.x, .y = y0, .w = r.w, .h = y1 - y0 });
}

pub fn draw(ctx: *d.Ctx, previews: []const Preview) void {
    const s = &ctx.st.settings;
    // Abrem e fecham esmaecendo, com um leve zoom (Configurações → Animações → Navegação).
    const k = anim.g(.navegacao).to(anim.id("settings", 0), if (s.open) 1 else 0, 18);
    if (k < 0.01) {
        last_dl = null;
        if (!s.open) sbusca.fechou();
        return;
    }
    const z = 1 - (1 - k) * 0.03;
    if (!s.open) {
        sbusca.fechou();
        // Fechando: o último desenho delas (o ImGui ainda guarda as listas da janela que
        // não abriu neste quadro) sai encolhendo e apagando, sem nada clicável.
        const center = d.v(ctx.win.x + ctx.win.w / 2, ctx.win.y + ctx.win.h / 2);
        if (last_dl) |ldl| {
            const mv = @import("movimento.zig");
            mv.replay(ctx.fg, ldl, center, z, k, ctx.images);
            if (last_cdl) |lc| mv.replay(ctx.fg, lc, center, z, k, ctx.images);
        } else d.rect(ctx.fg, ctx.win, ctx.col(.surface).alpha(k), 0);
        return;
    }

    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    _ = c.ImGui_Begin("##settings", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved_dl = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved_dl;

    // Entra com um leve zoom, como no Discord (a escala e o esmaecer vão no fim, em tudo).
    const bg = ctx.col(.surface);
    const opaque_bg = d.Rgba{ .r = bg.r, .g = bg.g, .b = bg.b, .a = @max(bg.a, 0.97) };
    d.rect(dl, win, opaque_bg, 0);

    const side_w = @max(220, win.w * 0.3);
    const side: d.Rect = .{ .x = win.x, .y = win.y, .w = side_w, .h = win.h };
    const sb = ctx.col(.sidebar);
    d.rect(dl, side, d.Rgba{ .r = sb.r, .g = sb.g, .b = sb.b, .a = @max(sb.a, 0.97) }, 0);

    // Menu. Numa janela baixa os itens chegam mais perto (e, se precisar, o topo
    // sobe); se nem assim couber, ele rola. Em cima de tudo, o campo da busca.
    const fixed: f32 = @as(f32, @floatFromInt(sections.len)) * (24 + 22);
    const n_items: f32 = @floatFromInt(menu_items);
    const busca_h: f32 = 30;
    var busca_y: f32 = 22;
    var top: f32 = busca_y + busca_h + 18;
    var step: f32 = std.math.clamp(@floor((win.h - top - fixed - 16) / n_items), 28, 34);
    if (top + fixed + 16 + step * n_items > win.h) {
        busca_y = 10;
        top = busca_y + busca_h + 10;
        step = std.math.clamp(@floor((win.h - top - fixed - 16) / n_items), 24, 34);
    }
    var y = win.y + top;
    const mx = side.right() - 210;
    const fam = ctx.ui;
    const content: d.Rect = .{ .x = side.right(), .y = win.y, .w = win.w - side_w, .h = win.h };
    const cw = @min(740, content.w - 120);

    // A busca (ui/settings_busca.zig): o campo na coluna do menu, da largura dos itens; com
    // algo escrito, os resultados ficam no lugar do menu, e as páginas são lidas (`coletar`)
    // quando o índice falta ou ficou velho.
    const campo_r: d.Rect = .{ .x = mx, .y = win.y + busca_y, .w = 192, .h = busca_h };
    sbusca.campo(ctx, dl, campo_r);
    const buscando = sbusca.ativa();
    if (buscando) {
        if (sbusca.precisaIndice(ctx, cw)) |resumo| coletar(ctx, previews, content.x + 40, cw, resumo);
        sbusca.lista(ctx, .{ .x = mx, .y = campo_r.bottom() + 12, .w = campo_r.w, .h = win.bottom() - campo_r.bottom() - 24 });
    }

    // A página escolhida: um fundo só, que desliza até a nova (ui/realce.zig), ou cada linha
    // com o dele ("Seleção: Esmaece" em Configurações → Animações).
    const slide = s.anim_selecao == 0 and !buscando;
    const sel_bg = ctx.col(.selected).mix(ctx.col(.text), 0.04);
    // Numa janela baixa demais até com os itens mais juntos, o menu rola (a roda em cima
    // dele); o campo da busca fica parado no alto e o que passa por baixo dele some.
    const menu_topo = campo_r.bottom() + 6;
    var altura: f32 = step + 16;
    for (sections) |sec| altura += 24 + step * @as(f32, @floatFromInt(sec.items.len)) + 8 + 14;
    const max_rolagem = if (buscando) 0 else @max(0, altura - (win.bottom() - y));
    const area_menu: d.Rect = .{ .x = side.x, .y = menu_topo, .w = side.w, .h = win.bottom() - menu_topo };
    if (max_rolagem > 0 and ctx.hovering(area_menu) and ctx.io.*.MouseWheel != 0) menu_rolagem -= ctx.io.*.MouseWheel * 48;
    menu_rolagem = std.math.clamp(menu_rolagem, 0, max_rolagem);
    y -= menu_rolagem;
    c.ImDrawList_PushClipRect(dl, d.v(side.x, menu_topo), d.v(side.right(), win.bottom()), true);
    if (slide) {
        c.ImDrawList_ChannelsSplit(dl, 2);
        c.ImDrawList_ChannelsSetCurrent(dl, 1);
        realce_menu.quadro(0, @as(u64, @intFromEnum(s.page)) + 1, @intCast(@max(c.ImGui_GetFrameCount(), 0)));
    }
    // A escolhida deste quadro é a de antes do clique: o clique troca a página no meio da
    // lista, e marcar a linha nova já agora levava o fundo direto até ela (no quadro
    // seguinte não sobrava nada para deslizar).
    const pagina = s.page;
    const secoes: []const Section = if (buscando) &.{} else &sections;
    for (secoes, 0..) |sec, si| {
        d.text(dl, fam.get(.bold), 11.5, mx + 10, y, ctx.col(.faint), i18n.tr(sec.title, sec.title_en));
        y += 24;
        for (sec.items, 0..) |it, ii| {
            const r: d.Rect = .{ .x = mx, .y = y, .w = 192, .h = step - 2 };
            const hb = hitMenu(ctx, 100 + si * 20 + ii, r, menu_topo, win.bottom());
            const label = i18n.tr(it.label, it.label_en);
            if (r.y >= menu_topo and r.bottom() <= win.bottom()) qa.mark(r, "settings:{s}", .{label});
            if (hb.clicked and s.page != it.page) {
                s.page = it.page;
                page_top = true;
            }
            const sel = pagina == it.page;
            // (Na posição sem a rolagem: rolar não faz o fundo deslizar.)
            if (sel and slide) realce_menu.marca(.{ .x = r.x, .y = r.y + menu_rolagem, .w = r.w, .h = r.h });
            if (sel and !slide) d.rect(dl, r, sel_bg, ctx.th.radius) else if (hb.hovered and !sel) d.rect(dl, r, ctx.col(.hover), ctx.th.radius);
            d.text(dl, fam.get(if (sel) .semibold else .medium), 15, r.x + 10, d.centerY(r, 15), if (sel) ctx.col(.text) else ctx.col(.muted), label);
            y += step;
        }
        y += 8;
        d.line(dl, mx + 10, y, mx + 192, y, ctx.col(.border), 1);
        y += 14;
    }
    if (slide) {
        c.ImDrawList_ChannelsSetCurrent(dl, 0);
        if (realce_menu.passo(anim.on(.navegacao))) |sr| d.rect(dl, .{ .x = sr.x, .y = sr.y - menu_rolagem, .w = sr.w, .h = sr.h }, sel_bg, ctx.th.radius);
        c.ImDrawList_ChannelsMerge(dl);
    }
    if (!buscando) {
        const r: d.Rect = .{ .x = mx, .y = y, .w = 192, .h = step - 2 };
        const hb = hitMenu(ctx, 99, r, menu_topo, win.bottom());
        const label = i18n.tr("Sair", "Log Out");
        if (r.y >= menu_topo and r.bottom() <= win.bottom()) qa.mark(r, "settings:{s}", .{label});
        if (hb.hovered) d.rect(dl, r, ctx.col(.hover), ctx.th.radius);
        d.text(dl, fam.get(.medium), 15, r.x + 10, d.centerY(r, 15), ctx.col(.danger), label);
        if (hb.clicked) ctx.act(.logout);
    }
    c.ImDrawList_PopClipRect(dl);
    // A barra de rolagem do menu, fina, só quando ele rola.
    if (max_rolagem > 0) {
        const trilho = win.bottom() - menu_topo - 12;
        const vis = win.bottom() - menu_topo;
        const alca = @max(28, trilho * vis / (vis + max_rolagem));
        const ay = menu_topo + 6 + (trilho - alca) * (menu_rolagem / max_rolagem);
        d.rect(dl, .{ .x = side.right() - 8, .y = ay, .w = 4, .h = alca }, ctx.col(.faint).alpha(if (ctx.hovering(area_menu)) 0.55 else 0.3), 2);
    }

    // Conteúdo com rolagem.
    c.ImGui_SetCursorScreenPos(d.v(content.x, content.y));
    _ = c.ImGui_BeginChild("##settings-page", d.v(content.w, content.h), 0, c.ImGuiWindowFlags_NoBackground);
    // Outra página escolhida no menu começa do topo (a rolagem é de uma janela só, e
    // a da página de antes abria a nova no meio: Novidades caía no meio de uma versão).
    if (page_top) {
        page_top = false;
        c.ImGui_SetScrollY(0);
    }
    const cdl = c.ImGui_GetWindowDrawList();
    const o = c.ImGui_GetCursorScreenPos();
    ctx.dl = cdl;
    var p: Page = .{ .ctx = ctx, .dl = cdl, .x = content.x + 40, .y = o.y + 60, .w = cw };
    const page_start = cdl.*.VtxBuffer.Size;
    sbusca.inicioPagina(ctx);
    page(&p, previews);
    pageEnter(ctx, cdl, page_start, content);
    c.ImGui_SetCursorScreenPos(d.v(content.x, p.y + 60));
    c.ImGui_Dummy(d.v(1, 1));
    c.ImGui_EndChild();
    ctx.dl = dl;

    // Fechar (ESC).
    const cx = @min(content.x + 40 + cw + 60, win.right() - 40);
    const cr: d.Rect = .{ .x = cx - 18, .y = win.y + 60, .w = 36, .h = 36 };
    // A página rolável fica por cima desta área e pegaria o clique: o
    // botão olha o mouse direto.
    const hb = d.hitRaw(ctx, cr);
    qa.mark(cr, "settings-close", .{});
    c.ImDrawList_AddCircleEx(dl, d.v(cx, cr.y + 18), 17, (if (hb.hovered) ctx.col(.text) else ctx.col(.muted)).u(), 0, 2, 0);
    const xc = if (hb.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, cx - 6, cr.y + 12, cx + 6, cr.y + 24, xc, 2);
    d.line(dl, cx + 6, cr.y + 12, cx - 6, cr.y + 24, xc, 2);
    const ew = d.width(fam.get(.bold), 12, "ESC");
    d.text(dl, fam.get(.bold), 12, cx - ew / 2, cr.bottom() + 8, ctx.col(.muted), "ESC");
    // Trocando um atalho, o Esc só cancela a troca (ver Page.keyRowEditable).
    // (O Esc com o cartão de novidades aberto por cima é dele.)
    // Com algo na busca (ou o foco no campo dela), o Esc é dela (ui/settings_busca.zig).
    const esc = c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and !dropdown.ownsEsc() and !teclas.busy() and !@import("novidades.zig").isOpen();
    if (hb.clicked or (esc and !sbusca.tomaEsc())) ctx.act(.close_settings);
    if (k < 1) {
        const center = d.v(win.x + win.w / 2, win.y + win.h / 2);
        d.transformVerts(dl, 0, center, z, 0, k);
        d.transformVerts(cdl, 0, center, z, 0, k);
    }
    last_dl = dl;
    last_cdl = cdl;
}

/// A busca (ui/settings_busca.zig) abre uma página: outra que não a de agora começa do topo
/// (a busca rola até a opção depois).
pub fn abrirPagina(ctx: *d.Ctx, pg: S.Page) void {
    if (ctx.st.settings.page == pg) return;
    ctx.st.settings.page = pg;
    page_top = true;
}

/// O índice da busca (ui/settings_busca.zig) sai das próprias páginas: cada página do menu
/// roda aqui como se fosse desenhar, numa janela do ImGui fora da tela e sem entrada, com
/// `coleta.ativa`. Os ajudantes de `Page` registram o que mostrariam e voltam sem desenhar
/// nem agir, e o que sobra (marcas, dicas, listas abertas, animações, imagens) fica parado
/// (ui/coleta.zig); as ações vão para uma lista jogada fora. Uma segunda passada lê as
/// mesmas páginas com os textos em inglês. Novidades fica de fora: é o histórico das
/// versões, não opções.
fn coletar(ctx: *d.Ctx, previews: []const Preview, x: f32, cw: f32, resumo: u64) void {
    const s = &ctx.st.settings;
    c.ImGui_SetNextWindowPos(d.v(-40000, -40000), 0);
    c.ImGui_SetNextWindowSize(d.v(32, 32), 0);
    _ = c.ImGui_Begin("##settings-coleta", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoInputs |
        c.ImGuiWindowFlags_NoFocusOnAppearing | c.ImGuiWindowFlags_NoBringToFrontOnFocus | c.ImGuiWindowFlags_NoNav);
    defer c.ImGui_End();
    const fora = c.ImGui_GetWindowDrawList();
    const saved_dl = ctx.dl;
    const saved_fg = ctx.fg;
    const saved_actions = ctx.actions;
    const saved_hot = ctx.hot;
    const saved_page = s.page;
    var descartadas: std.ArrayList(Action) = .empty;
    ctx.dl = fora;
    ctx.fg = fora;
    ctx.actions = &descartadas;
    insp.pause();
    coleta.ativa = true;
    defer {
        coleta.ativa = false;
        i18n.textoEmIngles(false);
        insp.unpause();
        ctx.dl = saved_dl;
        ctx.fg = saved_fg;
        ctx.actions = saved_actions;
        ctx.hot = saved_hot;
        s.page = saved_page;
        descartadas.deinit(ctx.st.gpa);
    }
    const t0 = c.SDL_GetTicksNS();
    sbusca.comecarColeta();
    const passadas: usize = if (i18n.is("en")) 1 else 2;
    for (0..passadas) |passada| {
        if (passada == 1) {
            i18n.textoEmIngles(true);
            sbusca.passadaIngles();
        }
        for (sections) |sec| for (sec.items) |it| {
            sbusca.comecarPagina(it.page, i18n.tr(it.label, it.label_en), it.label_en);
            if (it.page != .novidades) {
                s.page = it.page;
                var p: Page = .{ .ctx = ctx, .dl = fora, .x = x, .y = 0, .w = cw };
                page(&p, previews);
            }
            sbusca.terminarPagina();
        };
    }
    sbusca.terminarColeta(ctx.now_ms, resumo);
    std.log.info("busca das Configurações: {d} linhas de {d} páginas, {d} idioma(s), em {d} ms", .{ sbusca.total(), menu_items - 1, passadas, (c.SDL_GetTicksNS() - t0) / 1_000_000 });
}

/// As listas de desenho das Configurações no último quadro aberto (a da janela e a da
/// página), para elas saírem esmaecendo ao fechar.
var last_dl: ?*c.ImDrawList = null;
var last_cdl: ?*c.ImDrawList = null;

/// A página que está na tela e quando ela entrou: trocando de página, o conteúdo novo entra
/// deslizando uns pixels da direita e esmaecendo (uns 160 ms, com a velocidade do tema).
var page_shown: ?@import("settings_state.zig").Page = null;
var page_t0: i64 = 0;

fn pageEnter(ctx: *d.Ctx, dl: *c.ImDrawList, start: c_int, area: d.Rect) void {
    const now_page = ctx.st.settings.page;
    if (page_shown != now_page) {
        // (A primeira vez é a abertura das Configurações, que já tem o zoom dela.)
        if (page_shown != null) page_t0 = ctx.now_ms;
        page_shown = now_page;
    }
    if (page_t0 == 0) return;
    const k = anim.g(.navegacao).since(page_t0, 160);
    if (k >= 1) return;
    d.transformVertsXY(dl, start, d.v(area.x, area.y), 1, 14 * (1 - k), 0, @min(1, 0.15 + 0.85 * k));
}

var color_slot: i32 = -1;
const color_key: usize = 0x8c000;
const font_ui_key: usize = 0x9500;
const font_mono_key: usize = 0x9501;
var color_cell: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
var color_buf: [10]u8 = @splat(0);
var color_sync = false;
var color_bad = false;
var color_theme: [64]u8 = @splat(0);
var color_theme_len: u8 = 0;
var color_mode: i8 = -1;

fn slotColor(ctx: *d.Ctx, slot: usize) d.Rgba {
    if (slot < custom.token_count) return ctx.th.c(@fromBackingInt(@intCast(slot)));
    return ctx.th.role(@intCast(slot - custom.token_count));
}

fn slotLabel(buf: []u8, slot: usize) []const u8 {
    if (slot >= custom.token_count) {
        return std.fmt.bufPrint(buf, "role {d}", .{slot - custom.token_count + 1}) catch "role";
    }
    const name = custom.slotName(slot);
    if (name.len > buf.len) return name[0..buf.len];
    for (name, 0..) |ch, i| buf[i] = if (ch == '_') '-' else ch;
    return buf[0..name.len];
}

fn syncColorBuf(ctx: *d.Ctx, slot: usize) void {
    @memset(&color_buf, 0);
    _ = custom.formatColor(&color_buf, slotColor(ctx, slot));
}

fn applyColor(ctx: *d.Ctx) void {
    if (color_slot < 0) return;
    const s = std.mem.trim(u8, std.mem.sliceTo(&color_buf, 0), " \t\r\n");
    if (custom.parseHex(s)) |rgba| {
        color_bad = false;
        ctx.act(.{ .set_theme_color = .{ .slot = @intCast(color_slot), .rgba = rgba } });
    } else {
        color_bad = true;
    }
}

/// Quando a prévia do mascote começou (a página aberta de novo começa outra) e o
/// sorteio dela (com "Sortear", cada prévia toca uma abertura).
var preview_from_ms: i64 = -1;
var preview_seen_ms: i64 = -10_000;
var preview_seed: u64 = 0;

fn restartPreview(now: i64) void {
    preview_from_ms = now;
    preview_seed +%= 1 + @as(u64, @intCast(@mod(now, 7)));
}

/// Os dois mascotes lado a lado: o escolhido toca a abertura uma vez e para no
/// fim (sem ficar acordando o app); o outro fica parado.
fn mascotPicker(p: *Page, value: *u8) void {
    const ctx = p.ctx;
    if (coleta.ativa) {
        sbusca.registra(.item, i18n.tr("Terminal", "Terminal"), "");
        sbusca.registra(.item, i18n.tr("Clássico", "Classic"), "");
        p.y += 176 + 14;
        return;
    }
    const now = ctx.now_ms;
    if (now - preview_seen_ms > 600) restartPreview(now);
    preview_seen_ms = now;
    const gap: f32 = 12;
    const cw = (p.w - gap) / 2;
    const ch: f32 = 176;
    const light = ctx.col(.bg).luma() > 0.5;
    const reduce = ctx.st.settings.reduce_motion;
    const names = [2][]const u8{ i18n.tr("Terminal", "Terminal"), i18n.tr("Clássico", "Classic") };
    for (names, 0..) |name, i| {
        const r: d.Rect = .{ .x = p.x + @as(f32, @floatFromInt(i)) * (cw + gap), .y = p.y, .w = cw, .h = ch };
        sbusca.aqui(ctx, p.dl, .item, name, r);
        const hb = d.hit(ctx, p.id(), r);
        qa.mark(r, "mascot:{d}", .{i});
        if (hb.clicked and value.* != i) {
            value.* = @intCast(i);
            restartPreview(now);
        }
        const sel = mascote.Kind.of(value.*) == @as(mascote.Kind, @fromBackingInt(@intCast(i)));
        const k = anim.to(anim.id("mascot", i), if (sel) 1 else if (hb.hovered) 0.4 else 0, 20);
        d.rect(p.dl, r, ctx.col(.rail).alpha(0.6).mix(ctx.col(.accent).alpha(0.18), k), ctx.th.radius + 4);
        d.border(p.dl, r, if (sel) ctx.col(.accent) else ctx.col(.border), ctx.th.radius + 4, if (sel) 2 else 1);
        const kind: mascote.Kind = @fromBackingInt(@intCast(i));
        const opening = mascote.pickOpening(ctx.st.settings.mascot_opening, preview_seed);
        const end = mascote.introSeconds(kind, opening);
        var t: f32 = 100;
        if (sel and !reduce) {
            t = @as(f32, @floatFromInt(now - preview_from_ms)) / 1000.0;
            if (t < end) anim.active = true else t = end;
        }
        c.ImDrawList_PushClipRect(p.dl, d.v(r.x + 1, r.y + 1), d.v(r.right() - 1, r.bottom() - 1), true);
        mascote.preview(kind, p.dl, r.x + r.w / 2, r.y + 72, @min(118, cw * 0.62), t, light, reduce or !sel, opening);
        c.ImDrawList_PopClipRect(p.dl);
        const tw = d.width(p.font(.semibold), 15, name);
        d.text(p.dl, p.font(.semibold), 15, r.x + (r.w - tw) / 2, r.bottom() - 32, if (sel) ctx.col(.text) else ctx.col(.muted), name);
    }
    p.y += ch + 14;
}

fn themeColors(p: *Page) void {
    const ctx = p.ctx;
    const mode_i: i8 = if (ctx.th.mode == .light) 1 else 0;
    if (color_mode != mode_i or !std.mem.eql(u8, color_theme[0..color_theme_len], ctx.theme_name)) {
        color_mode = mode_i;
        color_slot = -1;
        color_sync = false;
        color_bad = false;
        const n = @min(ctx.theme_name.len, color_theme.len);
        @memcpy(color_theme[0..n], ctx.theme_name[0..n]);
        @memset(color_theme[n..], 0);
        color_theme_len = @intCast(n);
    }
    var hbuf: [96]u8 = undefined;
    const mode = if (ctx.th.mode == .light) i18n.tr("claro", "light") else i18n.tr("escuro", "dark");
    p.heading(i18n.fmt(&hbuf, "Cores do tema — {s} ({s})", "Theme colors — {s} ({s})", .{ ctx.theme_name, mode }));
    p.note(i18n.tr("#RRGGBB ou #RRGGBBAA. Vale só para este tema e este modo.", "#RRGGBB or #RRGGBBAA. Applies only to this theme and mode."));
    p.note(i18n.tr("Cores personalizadas têm prioridade sobre a cor de destaque.", "Custom colors take priority over the accent color."));

    const cols: usize = 2;
    const gap: f32 = 10;
    const cell_w = (p.w - gap) / @as(f32, @floatFromInt(cols));
    const rows = (custom.slot_count + cols - 1) / cols;
    const top = p.y;
    for (0..custom.slot_count) |i| {
        const col = i % cols;
        const row = i / cols;
        const rr: d.Rect = .{
            .x = p.x + @as(f32, @floatFromInt(col)) * (cell_w + gap),
            .y = top + @as(f32, @floatFromInt(row)) * 30,
            .w = cell_w,
            .h = 26,
        };
        const hb = d.hit(ctx, 0x8c00 + i, rr);
        qa.mark(rr, "theme-color:{d}", .{i});
        if (hb.clicked) {
            color_slot = @intCast(i);
            color_sync = true;
            color_bad = false;
            dropdown.toggle(color_key);
        }
        const editing = color_slot == i and dropdown.isOpen(color_key);
        if (editing) color_cell = rr;
        if (editing) d.rect(p.dl, rr, ctx.col(.selected), 5) else if (hb.hovered) d.rect(p.dl, rr, ctx.col(.hover), 5);
        const colr = slotColor(ctx, i);
        const sw: d.Rect = .{ .x = rr.x + 5, .y = rr.y + 5, .w = 16, .h = 16 };
        d.rect(p.dl, sw, colr, 3);
        d.border(p.dl, sw, ctx.col(.text).alpha(0.25), 3, 1);
        var lbuf: [24]u8 = undefined;
        _ = d.textClipped(p.dl, p.font(.medium), 13, rr.x + 28, d.centerY(rr, 13), ctx.col(.text), slotLabel(&lbuf, i), cell_w - 100);
        var hb2: [12]u8 = undefined;
        const hex = custom.formatPacked(&hb2, custom.toPacked(colr));
        _ = d.textClipped(p.dl, p.font(.regular), 11, rr.right() - d.width(p.font(.regular), 11, hex) - 6, d.centerY(rr, 11), ctx.col(.faint), hex, 70);
    }
    p.y = top + @as(f32, @floatFromInt(rows)) * 30 + 10;
    colorEditor(p);
}

/// A fonte da interface (e a do código, `mono`): as famílias instaladas no dispositivo
/// (ui/fonts.zig) numa lista por cima da página, com "Do tema" voltando ao que o tema pede.
fn fontPicker(p: *Page, mono: bool) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    const cur = if (mono) &s.font_mono else &s.font_ui;
    const key = if (mono) font_mono_key else font_ui_key;
    const label = if (mono) i18n.tr("Fonte do código", "Code font") else i18n.tr("Fonte da interface", "Interface font");
    const names = fonts_mod.installedNames();

    const box_w = @min(@as(f32, 230), p.w * 0.42);
    const box_r: d.Rect = .{ .x = p.x + p.w - box_w, .y = p.y, .w = box_w, .h = 36 };
    if (coleta.ativa) {
        sbusca.registra(.item, label, if (cur.len == 0) i18n.tr("Do tema", "Theme") else cur.slice());
        p.y += 44;
        return;
    }
    sbusca.aqui(ctx, p.dl, .item, label, .{ .x = p.x, .y = p.y, .w = p.w, .h = 36 });
    const lw = d.textClipped(p.dl, p.font(.medium), 15, p.x, p.y + 9, ctx.col(.text), label, box_r.x - p.x - 12);
    p.markText(.{ .x = p.x, .y = p.y + 9, .w = lw, .h = 18 });
    const hb = d.hit(ctx, key, box_r);
    qa.mark(box_r, "font-{s}", .{if (mono) "mono" else "ui"});
    if (hb.clicked) dropdown.toggle(key);
    const opened = dropdown.isOpen(key);
    d.rect(p.dl, box_r, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), ctx.th.radius);
    d.border(p.dl, box_r, if (hb.hovered or opened) ctx.col(.accent).alpha(0.6) else ctx.col(.border), ctx.th.radius, 1);
    _ = d.textClipped(p.dl, p.font(.medium), 14, box_r.x + 12, d.centerY(box_r, 14), ctx.col(.text), if (cur.len == 0) i18n.tr("Do tema", "Theme") else cur.slice(), box_r.w - 40);
    icons.chevron(p.dl, box_r.right() - 18, box_r.y + 18, ctx.col(.muted).u(), if (opened) 0 else 1);
    p.y += 44;

    // A lista: "Do tema" e as famílias instaladas, aberta na escolhida.
    const row_h: f32 = 34;
    var at: f32 = 0;
    if (cur.len > 0) for (names, 0..) |n, i| {
        if (std.ascii.eqlIgnoreCase(n, cur.slice())) {
            at = row_h * @as(f32, @floatFromInt(i + 1));
            break;
        }
    };
    const dd_c = dropdown.beginAt(ctx, key, box_r, @max(box_r.w, 260), row_h * @as(f32, @floatFromInt(names.len + 1)), at) orelse return;
    var dd = dd_c;
    defer dd.end();
    const theme_r = dd.row(row_h, cur.len == 0);
    qa.mark(theme_r.rect, "font-theme:{}", .{@intFromBool(mono)});
    if (theme_r.hit.clicked) {
        cur.set("");
        dropdown.close();
        ctx.act(.apply_font);
    }
    _ = d.textClipped(dd.dl, p.font(if (cur.len == 0) .semibold else .regular), 14, theme_r.rect.x + 8, d.centerY(theme_r.rect, 14), if (cur.len == 0) ctx.col(.text) else ctx.col(.muted), i18n.tr("Do tema", "Theme"), theme_r.rect.w - 16);
    for (names, 0..) |n, i| {
        const sel = cur.len > 0 and std.ascii.eqlIgnoreCase(n, cur.slice());
        const ro = dd.row(row_h, sel);
        qa.mark(ro.rect, "font-opt:{s}:{d}", .{ if (mono) "mono" else "ui", i });
        if (ro.hit.clicked) {
            cur.set(n);
            dropdown.close();
            ctx.act(.apply_font);
        }
        _ = d.textClipped(dd.dl, p.font(if (sel) .semibold else .regular), 14, ro.rect.x + 8, d.centerY(ro.rect, 14), if (sel) ctx.col(.text) else ctx.col(.muted), n, ro.rect.w - 16);
    }
}

/// O editor de uma cor: flutua sobre a grade, colado na cor clicada.
fn colorEditor(p: *Page) void {
    const ctx = p.ctx;
    if (!dropdown.isOpen(color_key)) {
        color_slot = -1;
        return;
    }
    if (color_slot < 0) return;
    const slot: usize = @intCast(color_slot);
    if (color_sync) {
        color_sync = false;
        syncColorBuf(ctx, slot);
    }
    const content_h: f32 = 4 + 34 + 38 + (if (color_bad) @as(f32, 26) else 0) + 44 * 3;
    const dd_opt = dropdown.begin(ctx, color_key, color_cell, 340, content_h);
    if (dd_opt == null) return;
    var dd = dd_opt.?;
    defer dd.end();
    // Uma "página" dentro do painel: os botões e textos de sempre.
    var q: Page = .{ .ctx = ctx, .dl = dd.dl, .x = dd.x + 8, .y = dd.y + 4, .w = dd.w - 16, .ids = 0x8d00 };
    var lbuf: [24]u8 = undefined;
    q.heading(slotLabel(&lbuf, slot));
    const sw: d.Rect = .{ .x = q.x, .y = q.y + 1, .w = 28, .h = 28 };
    d.rect(q.dl, sw, slotColor(ctx, slot), 6);
    d.border(q.dl, sw, ctx.col(.text).alpha(0.35), 6, 1);
    c.ImGui_SetCursorScreenPos(d.v(q.x + 38, q.y));
    c.ImGui_SetNextItemWidth(q.w - 38);
    const enter = c.ImGui_InputText("##theme-color", &color_buf, color_buf.len, c.ImGuiInputTextFlags_CharsNoBlank | c.ImGuiInputTextFlags_EnterReturnsTrue);
    qa.mark(.{ .x = q.x + 38, .y = q.y, .w = q.w - 38, .h = 30 }, "theme-color-input", .{});
    q.y += 38;
    if (color_bad) q.note(i18n.tr("hex inválido — use #RRGGBB ou #RRGGBBAA", "invalid hex — use #RRGGBB or #RRGGBBAA"));
    const apply_click = q.button(i18n.tr("Aplicar", "Apply"), false);
    if (enter or apply_click) applyColor(ctx);
    if (q.button(i18n.tr("Limpar esta cor", "Clear this color"), false)) {
        ctx.act(.{ .set_theme_color = .{ .slot = @intCast(color_slot), .rgba = null } });
        color_sync = true;
    }
    if (q.button(i18n.tr("Restaurar tema", "Reset theme"), false)) {
        ctx.act(.reset_theme_colors);
        color_sync = true;
    }
    dd.y = q.y;
}

/// O formulário do proxy dentro do cartão da tela de entrada (ui/login.zig): o
/// mesmo da página Rede, desenhado por uma página daqui. Devolve a altura usada.
pub fn proxyPanel(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, width: f32) f32 {
    var p: Page = .{ .ctx = ctx, .dl = dl, .x = x, .y = y, .w = width, .ids = 0x9300 };
    rede.form(&p, .login);
    return p.y - y;
}

fn page(p: *Page, previews: []const Preview) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    switch (s.page) {
        .aparencia => {
            p.title(i18n.tr("Aparência", "Appearance"));
            p.heading(i18n.tr("Modo", "Mode"));
            p.segmented(&.{ i18n.tr("Escuro", "Dark"), i18n.tr("Claro", "Light"), i18n.tr("Seguir o sistema", "Follow system") }, &s.color_mode);
            p.heading(i18n.tr("Tema", "Theme"));
            p.note(i18n.tr("Cada tema muda o layout inteiro, não só as cores. Todos têm versão clara e escura.", "Each theme changes the whole layout, not just the colors. All of them come in light and dark."));
            themeGrid(p, previews);
            if (ctx.th.options.len > 0) {
                p.divider();
                var hbuf: [96]u8 = undefined;
                p.heading(i18n.fmt(&hbuf, "Opções do tema {s}", "{s} theme options", .{ctx.theme_name}));
                for (ctx.th.options, 0..) |o, i| {
                    const cur = ctx.th.option(o.name) orelse o.default;
                    var v = cur;
                    p.toggle(themeText(o.label, o.label_en), themeText(o.description, o.description_en), &v);
                    if (v != cur) ctx.act(.{ .set_theme_option = .{ .index = i, .value = v } });
                }
            }
            p.divider();
            @import("wallpaper.zig").section(p);
            p.divider();
            p.heading(i18n.tr("Fontes", "Fonts"));
            fontPicker(p, false);
            fontPicker(p, true);
            p.note(i18n.tr(
                "Escolha entre as fontes instaladas no dispositivo; \"Do tema\" segue o que cada tema pede.",
                "Pick from the fonts installed on your device; \"Theme\" keeps what each theme asks for.",
            ));
            if (fonts_mod.installedNames().len == 0) p.note(i18n.tr("Nenhuma fonte encontrada no sistema.", "No fonts found on the system."));
            p.heading(i18n.tr("Escala da fonte", "Font scaling"));
            p.slider(i18n.tr("Tamanho do texto", "Text size"), &s.font_scale, 0.8, 1.3, "{d:.0}%", 100);
            p.slider(i18n.tr("Tamanho da interface", "Interface size"), &s.ui_scale, 0.75, 2, "{d:.0}%", 100);
            s.ui_scale = @round(s.ui_scale * 20) / 20;
            p.note(i18n.tr("Aumenta tudo, não só o texto. Vale ao soltar o mouse.", "Makes everything bigger, not just the text. Applies when you let go of the mouse."));
            p.heading(i18n.tr("Exibição das mensagens", "Message display"));
            p.toggle(i18n.tr("Modo compacto", "Compact mode"), i18n.tr("Menos espaço entre grupos e avatares menores.", "Less space between groups and smaller avatars."), &s.compact);
            p.toggle(i18n.tr("Mostrar avatares", "Show avatars"), i18n.tr("Exibe a foto ao lado do nome.", "Shows the profile picture next to the name."), &s.show_avatars);
            p.toggle(i18n.tr("Relógio de 24 horas", "24-hour clock"), i18n.tr("Ex.: 21:30 em vez de 9:30 PM.", "E.g. 21:30 instead of 9:30 PM."), &s.clock_24h);
            p.toggle(i18n.tr("Status em anel", "Status ring"), i18n.tr("Online, ausente e não perturbe como um anel em volta da foto.", "Online, idle and do-not-disturb as a ring around the picture."), &s.status_ring);
            p.heading(i18n.tr("Cor de destaque", "Accent color"));
            p.note(i18n.tr("Vale para qualquer tema; \"T\" volta à cor do tema.", "Works with every theme; \"T\" goes back to the theme's color."));
            p.swatches(&@import("../app.zig").App.accents, &s.accent);
            p.heading(i18n.tr("Cantos", "Corners"));
            p.segmented(&.{ i18n.tr("Do tema", "Theme"), i18n.tr("Retos", "Square"), i18n.tr("Suaves", "Soft"), i18n.tr("Redondos", "Round") }, &s.corners);
            p.divider();
            themeColors(p);
            p.heading(i18n.tr("Layout", "Layout"));
            p.toggle(i18n.tr("Lista de membros", "Member list"), i18n.tr("Mostra quem está no servidor (quando o tema tem uma).", "Shows who's in the server (when the theme has one)."), &s.show_member_list);
            p.toggle(i18n.tr("Barra de status", "Status bar"), i18n.tr("Conexão, ping, RAM e relógio (quando o tema tem uma).", "Connection, ping, RAM and clock (when the theme has one)."), &s.show_status_bar);
            p.toggle(i18n.tr("Contadores na barra de servidores", "Counters in the server bar"), i18n.tr("Quantos amigos estão online e em quantos servidores você está, embaixo do botão das mensagens diretas.", "How many friends are online and how many servers you're in, under the Direct Messages button."), &s.rail_counters);
            p.toggle(i18n.tr("Ícones de plataforma", "Platform icons"), i18n.tr("Um monitor, um celular, um globo ou um controle ao lado do nome: de onde cada pessoa está conectada.", "A monitor, phone, globe or gamepad next to the name: where each person is connected from."), &s.platform_icons);
            p.note(i18n.tr("Arraste a divisa entre os painéis para mudar a largura da lista de canais, da lista de membros e da tela dividida. Duplo clique na divisa volta ao padrão do tema.", "Drag the edge between panels to resize the channel list, the member list and split view. Double-click an edge to go back to the theme's default."));
            if (!s.panelsAtDefault()) {
                if (p.button(i18n.tr("Restaurar larguras", "Reset panel sizes"), false)) {
                    s.resetPanels();
                    ctx.act(.save_settings);
                }
            }
            p.divider();
            @import("settings_timer.zig").section(p);
        },
        .mascote => {
            p.title(i18n.tr("Mascote", "Mascot"));
            mascotPicker(p, &s.mascot);
            if (mascote.Kind.of(s.mascot) == .terminal) {
                p.heading(i18n.tr("Abertura", "Opening"));
                const before = s.mascot_opening;
                const openings = [_][]const u8{ i18n.tr("Boot", "Boot"), i18n.tr("Código", "Code"), i18n.tr("TV", "TV"), i18n.tr("Pixels", "Pixels"), i18n.tr("Portal", "Portal"), i18n.tr("Sortear", "Shuffle") };
                if (p.w >= 560) {
                    p.segmented(&openings, &s.mascot_opening);
                } else {
                    // Estreita: três em cima e três embaixo (em russo, seis não cabem).
                    var top: u8 = if (s.mascot_opening < 3) s.mascot_opening else 255;
                    var bottom: u8 = if (s.mascot_opening >= 3) s.mascot_opening - 3 else 255;
                    p.segmented(openings[0..3], &top);
                    p.y -= 8;
                    p.segmented(openings[3..6], &bottom);
                    if (top != 255 and top != before) s.mascot_opening = top;
                    if (bottom != 255 and bottom + 3 != before) s.mascot_opening = bottom + 3;
                }
                if (s.mascot_opening != before) restartPreview(p.ctx.now_ms);
            }
            p.note(i18n.tr("Troca a abertura e o ícone do app: janela, barra de tarefas, bandeja e menu de aplicativos. O ícone do arquivo do app no Windows continua o Terminal.", "Changes the opening animation and the app icon: window, taskbar, tray and app menu. On Windows, the app file's own icon stays the Terminal one."));
            if (p.buttonSoft(i18n.tr("Ver a abertura de novo", "Replay the opening"))) restartPreview(p.ctx.now_ms);
            p.divider();
            @import("settings_mascote.zig").section(p);
            p.divider();
            p.heading(i18n.tr("Mascote no canto", "Corner mascot"));
            p.toggle(i18n.tr("Mascote no canto", "Corner mascot"), i18n.tr("Senta em cima da caixa de mensagem e reage ao que você faz. Dá para pegar e jogar, fazer carinho, cutucar e clicar com o botão direito para mais.", "Sits on top of the message box and reacts to what you do. You can grab and throw it, pet it, poke it, and right-click it for more."), &s.mascot_pet);
            const pet_on = s.mascot_pet;
            p.toggleIf(i18n.tr("Chapéu nas datas", "Holiday hats"), i18n.tr("Gorro no Natal, chapéu de bruxa no Halloween e de festa no Ano-Novo, quando ele não tem um chapéu escolhido.", "A Santa hat at Christmas, a witch hat at Halloween and a party hat at New Year, when it has no hat picked."), &s.mascot_date_hats, pet_on);
            p.heading(i18n.tr("Vida própria", "A life of its own"));
            p.segmented(&.{ i18n.tr("Desligada", "Off"), i18n.tr("Calma", "Calm"), i18n.tr("Normal", "Normal"), i18n.tr("Agitada", "Lively") }, &s.mascot_life);
            p.note(i18n.tr("Parado, ele faz coisas sozinho de vez em quando: toma café, lê, pesca um emoji da conversa, caça uma mosquinha, empilha blocos. Só com a janela em foco e por poucos segundos; depois de uns minutos sem você mexer, ele dorme e para de gastar.", "When you leave it alone, it does things on its own now and then: drinks coffee, reads, fishes an emoji out of the chat, chases a fly, stacks blocks. Only while the window is focused and only for a few seconds; after a few idle minutes it falls asleep and stops using anything."));
            const life_on = pet_on and s.mascot_life > 0;
            p.toggleIf(i18n.tr("Passeia pela janela", "Wanders around the window"), i18n.tr("Sobe na lista de membros, senta em cima da última mensagem, fica pendurado no cabeçalho, espia por trás da lista de canais. Trocando de canal, ele pula junto.", "Climbs onto the member list, sits on the last message, hangs from the header, peeks out from behind the channel list. When you switch channels, it jumps along."), &s.mascot_roam, life_on);
            p.toggleIf(i18n.tr("Brinca com a interface", "Plays with the interface"), i18n.tr("Senta no \"digitando…\", leva mensagem apagada para o lixo, passa a borracha na editada, empurra o botão de voltar ao fim, se segura quando a janela muda de tamanho e leva a cartinha da DM até o ícone.", "Sits on the \"is typing…\" line, takes deleted messages to the trash, erases edited ones, pushes the jump-to-present button, holds on when the window is resized and carries a letter to the DM icon."), &s.mascot_ui, pet_on);
            p.toggleIf(i18n.tr("Brinca com o mouse", "Plays with the mouse"), i18n.tr("Com a setinha parada perto dele, tenta pegar; parada em cima dele, senta nela (e cai quando você mexe).", "With the pointer resting near it, it tries to grab it; resting on top of it, it sits on it (and falls when you move)."), &s.mascot_cursor, pet_on);
            p.toggleIf(i18n.tr("Espera você voltar", "Waits for you to come back"), i18n.tr("Com a janela sem foco, fica esperando; se você some por muito tempo, monta um acampamento. Na volta, corre até o mouse (e, depois de horas, diz que sentiu saudade).", "With the window unfocused, it waits; if you're gone a long time, it sets up camp. When you come back, it runs to the mouse (and, after hours away, says it missed you)."), &s.mascot_away, pet_on);
            const play_on = life_on and !s.reduce_motion;
            p.toggleIf(i18n.tr("Reage ao que você digita", "Reacts to what you type"), i18n.tr("Tapa as orelhas com tudo em MAIÚSCULAS, cobre os olhos com um ||spoiler||, põe óculos para revisar um bloco de código, segura um pergaminho numa mensagem longa (e se afasta preocupado perto do limite), aponta para a lista com @ e #, abre um terminalzinho com / no começo e oferece um chá quando você apaga muito. E tem uns segredos. Tudo olhando o texto aqui no computador.", "Covers its ears at ALL CAPS, covers its eyes at a ||spoiler||, puts on glasses to review a code block, holds a scroll for a long message (and pulls back worried near the limit), points at the lists for @ and #, opens a tiny terminal for / at the start and offers tea when you delete a lot. And it has a few secrets. All worked out from the text on your computer."), &s.mascot_typing, play_on);
            p.toggleIf(i18n.tr("Brincadeiras", "Tricks"), i18n.tr("Às vezes rola um d20 quando você manda uma mensagem. Arraste um emoji do seletor ou de uma reação até ele e ele come; um link solto nele entra num portal e uma imagem vira um quadro. De vez em quando se esconde atrás de um painel: clique na pontinha das orelhas para achar. E reage a Ctrl+K, Ctrl+S, Ctrl+P, Ctrl+X, Ctrl+V e Esc, sem mudar o que as teclas fazem.", "Now and then it rolls a d20 when you send a message. Drag an emoji from the picker or a reaction onto it and it eats it; a link dropped on it goes into a portal and an image becomes a framed picture. Every so often it hides behind a panel: click the tips of its ears to find it. And it reacts to Ctrl+K, Ctrl+S, Ctrl+P, Ctrl+X, Ctrl+V and Esc, without changing what the keys do."), &s.mascot_games, play_on);
            if (life_on and s.reduce_motion) p.note(i18n.tr("Com \"Reduzir movimento\" ligado (Acessibilidade), ele não reage ao que você digita nem brinca.", "With \"Reduce motion\" on (Accessibility), it doesn't react to what you type or play games."));
            p.heading(i18n.tr("Plantinha", "Little plant"));
            p.toggleIf(i18n.tr("Plantinha", "Little plant"), i18n.tr("Um vasinho do lado dele que ele rega e que cresce um pouco a cada dia em que você usa o app. Some por muito tempo e ela murcha, até ele regar de novo.", "A little pot next to it that it waters and that grows a bit each day you use the app. Stay away too long and it wilts, until it waters it again."), &s.mascot_plant, pet_on);
            var pb: [96]u8 = undefined;
            p.note(i18n.fmt(&pb, "Ela já cresceu {d} de 30 dias.", "It has grown for {d} of 30 days.", .{@min(s.mascot_plant_days, 30)}));
        },
        .acessibilidade => {
            p.title(i18n.tr("Acessibilidade", "Accessibility"));
            p.heading(i18n.tr("Movimento", "Motion"));
            p.toggle(i18n.tr("Reduzir movimento", "Reduce motion"), i18n.tr("Desliga as animações de hover, rolagem e transições.", "Turns off hover, scrolling and transition animations."), &s.reduce_motion);
            if (p.buttonSoft(i18n.tr("Mais opções em Animações", "More options in Animations"))) s.page = .animacoes;
            p.heading(i18n.tr("Texto", "Text"));
            p.toggle(i18n.tr("Cores dos cargos", "Role colors"), i18n.tr("Pinta os nomes com a cor do cargo no servidor.", "Shows names in their server role color."), &s.role_colors);
            p.toggle(i18n.tr("Sublinhar links", "Underline links"), i18n.tr("Desligado, o sublinhado só aparece com o mouse em cima.", "When off, links are only underlined on hover."), &s.underline_links);
            @import("settings_fala.zig").section(p);
        },
        .chat => {
            p.title(i18n.tr("Chat", "Chat"));
            p.heading(i18n.tr("Imagens", "Images"));
            p.toggle(i18n.tr("Reproduzir GIFs automaticamente", "Automatically play GIFs"), i18n.tr("Com a janela em foco, como no Discord. Desligado, o GIF anda quando o mouse passa por cima.", "While the window is focused, like Discord. When off, a GIF plays while you hover it."), &s.autoplay_gifs);
            p.toggle(i18n.tr("Mostrar imagens de links", "Show images from links"), i18n.tr("Imagens e GIFs de links mandados na conversa.", "Images and GIFs from links posted in chat."), &s.show_embeds);
            p.toggle(i18n.tr("Procurar imagens na web", "Search images on the web"), i18n.tr("No visualizador de imagens, um botão abre a busca reversa no navegador. Só o endereço da imagem vai para o site escolhido, e só quando você clica.", "In the image viewer, a button opens a reverse image search in your browser. Only the image's address goes to the site you pick, and only when you click."), &s.image_search);
            if (s.image_search) p.segmented(&@import("../core/busca_imagem.zig").names, &s.image_search_engine);
            p.toggle(i18n.tr("Modo economia", "Data saver"), i18n.tr("Imagens, fotos de perfil e anexos só baixam quando você clica. Bom em rede ruim.", "Images, profile pictures and attachments only download when you click. Good on bad networks."), &s.data_saver);
            @import("settings_video.zig").section(p);
            p.heading(i18n.tr("Arquivos", "Files"));
            p.toggle(i18n.tr("Ver arquivos na conversa", "View files in the chat"), i18n.tr("Um botão \"Ver\" nos textos, planilhas e PDFs. O PDF é aberto num processo isolado, sem acesso aos seus arquivos nem à internet (no Linux, precisa do poppler).", "A \"View\" button on text files, spreadsheets and PDFs. PDFs open in an isolated process, with no access to your files or the internet (on Linux, this needs poppler)."), &s.file_view);
            p.toggle(i18n.tr("Baixar pelo app", "Download inside the app"), i18n.tr("O clique num arquivo baixa ele aqui, com o andamento em cima da tela e uma fila quando são vários. Desligado, abre no navegador.", "Clicking a file downloads it here, with progress at the top of the screen and a queue when there are several. When off, it opens in the browser."), &s.download_inside);
            p.line(.bold, 12, ctx.col(.muted), i18n.tr("ONDE SALVAR", "WHERE TO SAVE"), 22);
            p.segmented(&.{ i18n.tr("Downloads", "Downloads"), i18n.tr("Uma pasta por servidor", "A folder per server"), i18n.tr("Uma pasta por tipo", "A folder per type") }, &s.download_folders);
            p.toggle(i18n.tr("Arrastar para fora", "Drag out"), i18n.tr("Segure uma imagem ou um arquivo da conversa e solte em outro programa ou numa pasta. No Linux, só no Wayland.", "Hold an image or a file in the chat and drop it on another program or a folder. On Linux, Wayland only."), &s.drag_out);
            p.toggle(i18n.tr("Código como imagem", "Code as an image"), i18n.tr("Um botão nos blocos de código faz uma imagem deles com as cores do tema, para copiar, anexar ou salvar.", "A button on code blocks turns them into an image with your theme's colors, to copy, attach or save."), &s.code_image);
            p.toggle(i18n.tr("Ver dentro de .zip", "Look inside .zip files"), i18n.tr("Um botão nos .zip da conversa lista o que tem dentro, baixando só o fim do arquivo, e baixa um arquivo só lá de dentro, sem o zip inteiro.", "A button on .zip files in the chat lists what's inside, downloading only the end of the file, and downloads a single file from it without the whole zip."), &s.zip_peek);
            p.heading(i18n.tr("Áudio", "Audio"));
            p.toggle(i18n.tr("Visualizador de áudio", "Audio visualizer"), i18n.tr("Barrinhas que dançam com o som enquanto um áudio ou uma mensagem de voz toca, com a janela em foco. Desligado, só a barra de progresso anda, com bem menos quadros por segundo.", "Little bars that dance to the sound while audio or a voice message plays, with the window focused. When off, only the progress bar moves, with far fewer frames per second."), &s.audio_visualizer);
            p.heading(i18n.tr("Emojis e figurinhas", "Emoji and stickers"));
            p.toggle(i18n.tr("Emojis e figurinhas do Nitro como imagem", "Nitro emoji and stickers as images"), i18n.tr("Sem Nitro, o emoji animado ou de outro servidor e a figurinha de outro servidor (ou de um servidor que perdeu os impulsos) vão como imagem: o emoji como um link que o Discord mostra como a imagem, a figurinha como uma imagem anexada (o APNG vira WebP animado). O que o canal ou o servidor bloqueia continua trancado: emojis e figurinhas de fora, emoji só para alguns cargos, e o canal sem links com prévia ou sem anexos. Reação não muda.", "Without Nitro, animated emoji and emoji from another server, and stickers from another server (or from a server that lost its boosts), go as images: the emoji as a link Discord shows as the image, the sticker as an attached image (an APNG becomes an animated WebP). What the channel or server blocks stays locked: outside emoji and stickers, emoji only for some roles, and channels without embedded links or attachments. Reactions don't change."), &s.nitro_as_image);
            p.heading(i18n.tr("Conteúdo", "Content"));
            p.toggle(i18n.tr("Sempre mostrar spoilers", "Always show spoilers"), i18n.tr("Revela o texto ||escondido|| sem precisar clicar.", "Reveals ||hidden|| text without clicking."), &s.show_spoilers);
            p.toggle(i18n.tr("Amostras de cor", "Color swatches"), i18n.tr("Um quadradinho com a cor antes de cada #ff5500, rgb(…) e hsl(…) das mensagens, também em código. O mouse em cima mostra a cor; o clique copia o código. Número de issue (#123) e ano (#2024) não contam.", "A small square with the color before each #ff5500, rgb(…) and hsl(…) in messages, code included. Hovering shows the color; clicking copies the code. Issue numbers (#123) and years (#2024) don't count."), &s.color_swatches);
            p.toggle(i18n.tr("Prévia de links de mensagem", "Message link previews"), i18n.tr("Embaixo de uma mensagem com o link de outra mensagem do Discord, um cartão com quem escreveu, o começo do texto, os anexos e o canal; o clique leva até ela. Quando o app ainda não tem a mensagem, pergunta ao Discord na hora em que o cartão aparece, só num canal que você pode ler.", "Under a message with a link to another Discord message, a card with who wrote it, the start of the text, the attachments and the channel; clicking jumps to it. When the app doesn't have that message yet, it asks Discord as the card appears, only in channels you can read."), &s.message_link_previews);
            p.heading(i18n.tr("Leitura", "Reading"));
            p.toggle(i18n.tr("Abrir na primeira não lida", "Open at the first unread"), i18n.tr("Canal com mensagens novas abre nelas, como no Discord. Desligado, abre no fim.", "A channel with new messages opens at them, like Discord. When off, it opens at the bottom."), &s.open_at_unread);
            p.toggle(i18n.tr("Digitando na lista de canais", "Typing in the channel list"), i18n.tr("Pontinhos no canal ou na DM onde alguém está digitando.", "Dots on the channel or DM where someone is typing."), &s.channel_typing);
            p.toggle(i18n.tr("Última mensagem no perfil", "Last message in profiles"), i18n.tr("No perfil de alguém num servidor, quando foi a última mensagem dela ali, com um clique que leva até ela. Pergunta à busca do Discord quando o perfil abre.", "In someone's profile in a server, when they last wrote there, with a click that jumps to it. Asks Discord's search when the profile opens."), &s.profile_last_message);
            p.toggle(i18n.tr("Ver o que mudou na edição", "Show what changed in edits"), i18n.tr("Numa mensagem que o app viu antes de ser editada, o \"(editado)\" mostra as mudanças palavra por palavra: o que saiu riscado em vermelho, o que entrou sublinhado em verde. Guarda as 3 últimas versões, só na memória.", "On a message the app saw before it was edited, \"(edited)\" shows the changes word by word: removed words struck through in red, added words underlined in green. Keeps the last 3 versions, in memory only."), &s.edit_diff);
            p.toggle(i18n.tr("Recolher mensagens longas", "Collapse long messages"), i18n.tr("Uma mensagem com mais de 18 linhas, ou com um bloco de código de mais de 25, aparece cortada, esmaecendo, com \"Mostrar mais\" embaixo; \"Mostrar menos\" volta. Vale para cada mensagem até fechar o app, e a que você abriu pela busca ou por uma resposta já vem inteira.", "A message over 18 lines, or with a code block over 25, shows cut and fading, with \"Show more\" below it; \"Show less\" folds it back. It sticks for each message until you close the app, and one you opened from search or a reply shows in full."), &s.collapse_long);
            p.toggle(i18n.tr("Duplo clique responde", "Double-click to reply"), i18n.tr("Duplo clique no espaço vazio de uma mensagem (fora das palavras, dos links, das imagens e dos botões) responde a ela; na sua, abre a edição. Na palavra, o duplo clique continua selecionando a palavra.", "Double-clicking a message's empty space (away from words, links, images and buttons) replies to it; on your own message, it starts editing. On a word, double-clicking still selects the word."), &s.double_click_reply);
            p.heading(i18n.tr("Caixa de texto", "Text box"));
            p.toggle(i18n.tr("Prévia do markdown", "Markdown preview"), i18n.tr("Com **negrito**, `código`, ||spoiler||…, mostra acima da caixa como vai ficar.", "With **bold**, `code`, ||spoilers||…, shows above the box how it will look."), &s.md_preview);
            p.toggle(i18n.tr("Barra de formatação", "Formatting bar"), i18n.tr("Com texto selecionado na caixa, uma barra aparece em cima do trecho: negrito, itálico, sublinhado, riscado, spoiler, código, bloco de código, citação e link. O mesmo botão tira.", "With text selected in the box, a bar appears above it: bold, italic, underline, strikethrough, spoiler, code, code block, quote and link. The same button removes it."), &s.md_bar);
            p.toggle(i18n.tr("Dividir mensagens longas", "Split long messages"), i18n.tr("Passou do limite da sua conta (2000 caracteres, ou 4000 com o Nitro): a caixa oferece mandar em várias mensagens, cortadas entre parágrafos, frases ou palavras, sem partir um bloco de código, e na ordem, esperando o modo lento.", "Over your account's limit (2000 characters, or 4000 with Nitro): the box offers to send it as several messages, cut between paragraphs, sentences or words without breaking a code block, in order, waiting out slowmode."), &s.split_long);
            p.toggle(i18n.tr("Texto grande vira arquivo", "Long text becomes a file"), i18n.tr("Colar mais do que cabe numa mensagem anexa um .txt em vez de encher a caixa. Um botão em cima dela cola como texto mesmo assim.", "Pasting more than fits in a message attaches a .txt instead of filling the box. A button above it pastes it as text anyway."), &s.paste_to_file);
            p.toggle(i18n.tr("Colar tabela de planilha", "Paste spreadsheet tables"), i18n.tr("Células copiadas de uma planilha viram um bloco com as colunas alinhadas. Um botão em cima da caixa volta ao texto comum.", "Cells copied from a spreadsheet become a block with aligned columns. A button above the box goes back to plain text."), &s.paste_table);
            p.toggle(i18n.tr("Conta na caixa", "Math in the box"), i18n.tr("Escreva =350*12 e aperte Tab: a conta vira o resultado. Vale + - * / ^, parênteses, porcentagem (=200+10%) e raiz().", "Type =350*12 and press Tab: the math becomes the result. Works with + - * / ^, parentheses, percentages (=200+10%) and sqrt()."), &s.calc_tab);
            p.toggle(i18n.tr("Avisar sobre dados sensíveis", "Warn about sensitive data"), i18n.tr("Pergunta antes de mandar uma mensagem com número de cartão, CPF, CNPJ, chave privada ou token. A conferência é só neste computador.", "Asks before sending a message with a card number, ID number, private key or token. The check happens only on this computer."), &s.sensitive_warning);
            p.toggle(i18n.tr("Correção ortográfica", "Spellcheck"), i18n.tr("Um zigue-zague vermelho embaixo das palavras erradas, conferidas com a digitação parada; o botão direito numa delas mostra as sugestões e \"Adicionar ao dicionário\". Pula código, links, menções e emoji. Usa o dicionário do sistema no idioma da interface (ou do sistema).", "A red squiggle under misspelled words, checked once you stop typing; right-click one for suggestions and \"Add to dictionary\". Skips code, links, mentions and emoji. Uses the system dictionary for the interface (or system) language."), &s.spellcheck);
            @import("corretor.zig").settingsNote(p);
            p.toggle(i18n.tr("Botão de mencionar", "Mention button"), i18n.tr("Um @ na barra que aparece com o mouse em cima da mensagem de outra pessoa: a menção dela vai para a caixa, onde está o cursor.", "An @ on the bar that shows when you hover someone else's message: their mention goes in the box, at the cursor."), &s.mention_button);
            p.toggle(i18n.tr("Mensagens que se apagam", "Self-destructing messages"), i18n.tr("\"Apagar depois de…\" no menu da sua mensagem e nas opções de envio da caixa: os prazos de Configurações → Recursos (de começo 5 min, 1 h, 8 h, 24 h ou 7 dias) ou outro tempo, e \"Sempre neste canal\". O app apaga na hora, aberto ou na bandeja; fechado, apaga assim que conectar de novo. A lista fica só neste computador.", "\"Delete after…\" in your message's menu and in the box's send options: the times from Settings → Features (5 min, 1 h, 8 h, 24 h or 7 days at first) or a custom time, and \"Always in this channel\". The app deletes it on time, open or in the tray; if it was closed, it deletes as soon as it connects again. The list stays on this computer only."), &s.self_destruct);
            {
                var fk: [48]u8 = undefined;
                var cd: [400]u8 = undefined;
                p.toggle(i18n.tr("Botão de gravar áudio", "Record audio button"), i18n.fmt(&cd, "O microfone ao lado das opções grava pelo microfone da página Voz, com a supressão de ruído de lá, e manda como um arquivo .ogg comum. {s} também começa e envia.", "The microphone next to the options records with the microphone from the Voice page, with its noise suppression, and sends it as a regular .ogg file. {s} starts and sends too.", .{teclas.first(&p.ctx.st.teclas, .gravar_audio, &fk)}), &s.record_audio);
            }
            p.toggle(i18n.tr("Esconder os ícones da caixa", "Hide the message box icons"), i18n.tr("O microfone, as opções de envio, o GIF e o emoji ficam atrás de um botão só no fim da caixa, e o texto ganha o lugar. O clique nele mostra a fileira; um clique fora dela ou num dos botões esconde de novo. Os atalhos continuam valendo.", "The microphone, send options, GIF and emoji go behind a single button at the end of the box, and the text gets the room. Clicking it shows the row; a click outside it or on one of the buttons hides it again. Shortcuts keep working."), &s.composer_hide_icons);
            p.toggleIf(i18n.tr("Mostrar com o mouse em cima da caixa", "Show them while hovering the box"), i18n.tr("Com os ícones escondidos, a fileira aparece sozinha enquanto o mouse está em cima da caixa de texto.", "With the icons hidden, the row shows by itself while the mouse is over the text box."), &s.composer_icons_hover, s.composer_hide_icons);
        },
        .notificacoes => {
            p.title(i18n.tr("Notificações", "Notifications"));
            p.note(i18n.tr("Para mensagens diretas e menções, quando você não está olhando a conversa.", "For direct messages and mentions, when you're not looking at the conversation."));
            p.toggle(i18n.tr("Notificações na área de trabalho", "Desktop notifications"), i18n.tr("Só com a janela fora de foco ou escondida na bandeja.", "Only while the window is unfocused or hidden in the tray."), &s.desktop_notifs);
            p.toggleIf(i18n.tr("Responder pela notificação", "Reply from the notification"), i18n.tr("As notificações de mensagens ganham os botões Marcar como lida e Responder, que funcionam com a janela na bandeja. Onde a notificação tem caixa de texto (KDE Plasma, Windows), a resposta sai dali mesmo; nos outros, Responder abre a conversa com a resposta pronta.", "Message notifications get Mark as read and Reply buttons, which work with the window in the tray. Where the notification has a text box (KDE Plasma, Windows), the reply goes out from there; elsewhere, Reply opens the conversation ready to reply."), &s.notif_reply, s.desktop_notifs);
            if (s.desktop_notifs and s.notif_reply) if (semBotoes()) |porque| p.note(porque);
            p.toggleIf(i18n.tr("Foto de quem mandou", "Sender's photo"), i18n.tr("A foto da pessoa no lugar do ícone do app, quando a conversa já mostrou a foto dela.", "The person's photo instead of the app icon, once the chat has shown their photo."), &s.notif_avatar, s.desktop_notifs);
            p.toggle(i18n.tr("Mostrar o texto da mensagem", "Show the message text"), i18n.tr("Desligado (e no modo streamer), a notificação e o aviso dentro do app dizem só quem mandou e onde.", "Off (and in Streamer Mode), the notification and the in-app notice only say who sent it and where."), &s.notif_content);
            p.toggle(i18n.tr("Avisos dentro do app", "In-app notices"), i18n.tr("Com a janela à vista e outra conversa aberta, DMs e menções aparecem num cartão no canto de cima; o clique abre a mensagem.", "With the window in view and another conversation open, DMs and mentions show in a card in the top corner; clicking it opens the message."), &s.notif_inapp);
            p.toggle(i18n.tr("Piscar na barra de tarefas", "Flash taskbar"), i18n.tr("A janela chama atenção até você voltar para ela.", "The window asks for attention until you come back."), &s.taskbar_flash);
            p.toggle(i18n.tr("Som de mensagem nova", "New message sound"), i18n.tr("Um aviso curto com mensagem direta e menção, também com a janela fora de foco ou na bandeja. Não toca na conversa que você está olhando nem em Não perturbe.", "A short cue for direct messages and mentions, also while the window is unfocused or in the tray. Silent for the conversation you're looking at and in Do Not Disturb."), &s.message_sound);
            // O som em si: o mesmo da página Voz (embutido, arquivo seu, volume e Ouvir).
            @import("settings_voz.zig").soundRow(p, s, .message);
            idleRows(p, s);
            p.note(i18n.tr("Canais silenciados (botão direito → Silenciar) não notificam. Mensagens mandadas com @silent também não.", "Muted channels (right-click → Mute) never notify. Neither do messages sent with @silent."));
            p.divider();
            // Os pacotes de sons, o som do gatilho e o pacote num arquivo (ui/sons_pacote.zig).
            @import("sons_pacote.zig").secao(p, s);
            p.divider();
            // As regras que só avisam, e as listas de pessoas (ui/settings_gatilhos.zig).
            @import("settings_gatilhos.zig").secao(p);
        },
        .privacidade => {
            p.title(i18n.tr("Privacidade", "Privacy"));
            p.toggle(i18n.tr("Enviar indicador de digitação", "Send typing indicator"), i18n.tr("Os outros veem \"digitando…\" enquanto você escreve.", "Others see \"typing…\" while you write."), &s.send_typing);
            p.toggle(i18n.tr("Tirar a localização e os dados da câmera de fotos e vídeos", "Remove location and camera details from photos and videos"), i18n.tr("Vai uma cópia sem o GPS, o modelo da câmera e o resto que fica escondido no arquivo (JPEG, PNG, WebP, MP4 e MOV). O arquivo no seu computador não muda.", "A copy goes without the GPS, the camera model and the rest hidden in the file (JPEG, PNG, WebP, MP4 and MOV). The file on your computer stays as it is."), &s.strip_metadata);
            p.toggle(i18n.tr("Compartilhar minha atividade (Rich Presence)", "Share my activity (Rich Presence)"), i18n.tr("Jogos e apps com Rich Presence mostram o que você está fazendo, como no Discord do computador. Desligado, nada fica escutando.", "Games and apps with Rich Presence show what you're doing, like the Discord desktop app. Off: nothing listens."), &s.rich_presence);
            p.toggle(i18n.tr("Detectar o Spotify local", "Detect the local Spotify"), i18n.tr("O que toca no Spotify deste computador aparece como \"Ouvindo Spotify\", com a faixa e o artista, ao lado de um jogo ou do Rich Presence (no Linux pelo MPRIS, no Windows pela janela do Spotify). Desligado, nada é detectado.", "What's playing in Spotify on this computer shows as \"Listening to Spotify\", with the track and the artist, next to a game or Rich Presence (on Linux through MPRIS, on Windows from the Spotify window). Off: nothing is detected."), &s.spotify_presence);
            @import("settings_jogos.zig").section(p);
            p.toggle(i18n.tr("Animar GIFs do Tenor e do Giphy", "Animate Tenor and Giphy GIFs"), i18n.tr("Baixa do site deles, que vê o seu IP (o app oficial faz igual). Desligado: prévia parada pelo Discord.", "Downloads from their site, which sees your IP (the official app does too). Off: still preview via Discord."), &s.gif_hosts);
            p.toggle(i18n.tr("Modo streamer", "Streamer Mode"), i18n.tr("Esconde o e-mail e o nome de usuário nas configurações.", "Hides your email and username in settings."), &s.streamer_mode);
            p.toggle(i18n.tr("Avisar antes de entrar num servidor", "Warn before joining a server"), i18n.tr("Entrar e sair de muitos servidores seguidos é o que mais bloqueia contas em clientes de terceiros.", "Joining and leaving many servers in a row is what most often gets third-party client accounts locked."), &s.join_warning);
            p.toggle(i18n.tr("Registro de mensagens", "Message log"), i18n.tr("Apagadas continuam na tela (marcadas) e editadas guardam o original. Só aqui.", "Deleted messages stay visible (marked) and edits keep the original. Local only."), &s.message_log);
            {
                var fk: [48]u8 = undefined;
                var cd: [400]u8 = undefined;
                p.toggle(i18n.tr("Guardar mensagens no disco", "Keep messages on disk"), i18n.fmt(&cd, "Conversas abrem na hora e a busca ({s}) funciona sem internet. Só o seu usuário lê.", "Chats open instantly and search ({s}) works offline. Only your user can read it.", .{teclas.first(&p.ctx.st.teclas, .buscar, &fk)}), &s.message_cache);
            }
            {
                const msg_cache = @import("../net/msg_cache.zig");
                const busca = @import("../net/busca_local.zig").stats();
                const gif_clips = @import("gif_clips.zig");
                var sb: [24]u8 = undefined;
                var lb: [64]u8 = undefined;
                // O índice da busca e os clipes dos GIFs favoritos vão junto com o cache.
                const size = msg_cache.formatSize(&sb, msg_cache.totalBytes() + busca.disk + gif_clips.totalBytes(), i18n.en());
                if (p.button(i18n.fmt(&lb, "Apagar cache ({s})", "Clear cache ({s})", .{size}), true)) ctx.act(.clear_cache);
                p.y += 8;
                var db: [24]u8 = undefined;
                var mb: [24]u8 = undefined;
                var nb: [200]u8 = undefined;
                const y0 = p.y;
                p.note(i18n.fmt(&nb, "Busca neste computador: {d} mensagens, {s} no disco, {s} na memória.", "Search on this computer: {d} messages, {s} on disk, {s} in memory.", .{ busca.docs, msg_cache.formatSize(&db, busca.disk, i18n.en()), msg_cache.formatSize(&mb, busca.mem, i18n.en()) }));
                qa.mark(.{ .x = p.x, .y = y0, .w = p.w, .h = p.y - y0 }, "search-index-stats", .{});
                const gs = gif_clips.stats();
                var gb: [24]u8 = undefined;
                var gn: [200]u8 = undefined;
                const y1 = p.y;
                p.note(i18n.fmt(&gn, "GIFs favoritos guardados para abrir na hora: {d}, {s} no disco.", "Favorite GIFs kept to open instantly: {d}, {s} on disk.", .{ gs.clips, msg_cache.formatSize(&gb, gs.bytes, i18n.en()) }));
                qa.mark(.{ .x = p.x, .y = y1, .w = p.w, .h = p.y - y1 }, "gif-clips-stats", .{});
            }
            p.note(i18n.tr("Fora isso, imagens e avatares só vêm dos servidores do Discord.", "Everything else (images, avatars) only comes from Discord's servers."));
            // O texto das imagens também fica no cache (ui/settings_ocr.zig).
            @import("settings_ocr.zig").section(p);
            p.divider();
            // Os domínios em que a pessoa confiou na pergunta dos links (ui/link_confirm.zig).
            p.heading(i18n.tr("Links", "Links"));
            {
                const lista = s.trusted_domains.slice();
                var tb: [400]u8 = undefined;
                p.note(i18n.tr("Um link cujo texto mostra outro endereço, e os links dos cartões de bots e de sites, perguntam antes de abrir no navegador, com o domínio de verdade à vista. Os do Discord nunca perguntam.", "A link whose text shows a different address, and links in bot and website cards, ask before opening in the browser, with the real domain in view. Discord's own links never ask."));
                const y0 = p.y;
                p.note(if (lista.len == 0) i18n.tr("Nenhum domínio de confiança ainda.", "No trusted domains yet.") else i18n.fmt(&tb, "Abrem sem perguntar: {s}", "Open without asking: {s}", .{lista}));
                qa.mark(.{ .x = p.x, .y = y0, .w = p.w, .h = p.y - y0 }, "trusted-domains", .{});
                if (lista.len > 0 and p.buttonSoft(i18n.tr("Esquecer os domínios de confiança", "Forget trusted domains"))) {
                    s.trusted_domains = .{};
                    ctx.act(.save_settings);
                }
            }
            p.divider();
            p.heading(i18n.tr("Rede", "Network"));
            p.note(i18n.tr("O proxy (HTTP, HTTPS, SOCKS5 ou Tor) fica na página Rede.", "The proxy (HTTP, HTTPS, SOCKS5 or Tor) is on the Network page."));
            if (p.buttonSoft(i18n.tr("Abrir Rede", "Open Network"))) s.page = .rede;
            // Os históricos de nomes e de calls, fora do cache (ui/settings_historicos.zig), no
            // fim da página.
            @import("settings_historicos.zig").section(p);
        },
        .rede => rede.page(p),
        .atalhos => {
            p.title(i18n.tr("Atalhos de teclado", "Keybinds"));
            p.toggle(i18n.tr("Navegação estilo vim", "Vim-style navigation"), i18n.tr("Com a caixa de texto sem foco (Esc sai dela), as teclas abaixo navegam.", "With the text box unfocused (Esc leaves it), the keys below navigate."), &s.vim_keys);
            p.divider();
            // A lista mora em ui/atalhos.zig, que também gera a página de atalhos do site.
            const atalhos = @import("atalhos.zig");
            var grupo: ?atalhos.Grupo = null;
            for (atalhos.lista) |a| {
                if (a.grupo == .vim and !s.vim_keys) continue;
                if (grupo != a.grupo) {
                    grupo = a.grupo;
                    const g = atalhos.nome(a.grupo);
                    p.heading(i18n.tr(g.pt, g.en));
                }
                if (a.acao) |acao| {
                    p.keyRowEditable(i18n.tr(a.pt, a.en), acao);
                } else if (a.segue) |outra| {
                    // As teclas de agora da ação que ela segue (a busca das Configurações vai
                    // na tecla da busca de mensagens, trocada ou não).
                    var kl: [64]u8 = undefined;
                    p.keyRow(i18n.tr(a.pt, a.en), teclas.label(&ctx.st.teclas, outra, &kl));
                } else p.keyRow(i18n.tr(a.pt, a.en), if (a.teclas_pt) |k| i18n.tr(k, a.teclas) else a.teclas);
            }
        },
        .idioma => {
            p.title(i18n.tr("Idioma", "Language"));
            languageRows(p, s);
            p.note(i18n.tr(
                "Por padrão o app segue o idioma do sistema. A troca vale na hora.",
                "By default the app follows your system language. Changes apply right away.",
            ));
            // No Windows o app só procura alguns arquivos de C:\Windows\Fonts (ui/fonts.zig).
            if (ctx.fonts.triedGroup(.cjk) and !ctx.fonts.hasGroup(.cjk)) p.note(if (sys.windows) i18n.tr(
                "Nenhuma fonte de japonês, coreano ou chinês foi encontrada em C:\\Windows\\Fonts, e esses textos aparecem como ???. O app procura Yu Gothic, Meiryo ou MS Gothic (japonês), Malgun Gothic ou Gulim (coreano) e Microsoft YaHei, SimSun ou SimHei (chinês). Adicione as fontes suplementares do idioma nos Recursos opcionais do Windows.",
                "No Japanese, Korean or Chinese font was found in C:\\Windows\\Fonts, so those texts show as ???. The app looks for Yu Gothic, Meiryo or MS Gothic (Japanese), Malgun Gothic or Gulim (Korean) and Microsoft YaHei, SimSun or SimHei (Chinese). Add that language's supplemental fonts in Windows' Optional features.",
            ) else i18n.tr(
                "Nenhuma fonte de japonês, coreano ou chinês foi encontrada neste sistema, e esses textos aparecem como ???. Instale uma, como a Noto Sans CJK (pacote noto-fonts-cjk ou fonts-noto-cjk).",
                "No Japanese, Korean or Chinese font was found on this system, so those texts show as ???. Install one, such as Noto Sans CJK (package noto-fonts-cjk or fonts-noto-cjk).",
            ));
            p.divider();
            p.heading(i18n.tr("Traduções", "Translations"));
            p.note(i18n.tr(
                "Cada idioma é um arquivo .kdl com o texto em inglês e a tradução ao lado, e a porcentagem diz quanto dos textos do app ele traduz. Um arquivo na pasta de traduções vale na hora (salvar já atualiza o app): com um código novo é um idioma novo; com o código de um da lista, corrige só o que estiver nele.",
                "Each language is a .kdl file with the English text and the translation next to it, and the percentage is how much of the app's text it translates. A file in the translations folder applies right away (saving updates the app): with a new code it's a new language; with the code of one in the list, it fixes just what's in it.",
            ));
            // O problema de cada arquivo da pasta (o idioma fica com o que abriu antes).
            for (i18n.languages()) |l| {
                const pr = l.problem orelse continue;
                const h = inbox.wrapText(p.dl, p.font(.regular), 13.5, p.x, p.y, p.w, pr, 8, ctx.col(.danger));
                qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = h }, "lang-problem:{s}", .{l.code});
                p.y += @round(h + 7.4);
            }
            if (p.buttonSoft(i18n.tr("Abrir a pasta de traduções", "Open the translations folder")) and !qa.on()) i18n_pasta.openFolder();
            p.sameLine();
            if (p.buttonSoft(i18n.tr("Editor de traduções", "Translation editor")))
                attachments.openUrl(if (i18n.is("pt")) "https://rshacudevidro.github.io/larperCord/pt/translate.html" else "https://rshacudevidro.github.io/larperCord/translate.html");
        },
        .avancado => {
            p.title(i18n.tr("Avançado", "Advanced"));
            p.toggle(i18n.tr("Modo desenvolvedor", "Developer Mode"), i18n.tr("Mostra o ID das mensagens e põe \"Copiar ID\" nos menus.", "Shows message IDs and adds \"Copy ID\" to menus."), &s.developer_mode);
            p.toggle(i18n.tr("Recarregar temas ao salvar", "Reload themes on save"), if (sys.windows)
                i18n.tr("Salvar um .kdl em themes/ ou %APPDATA%\\larpercord\\themes aplica na hora. Uma pasta nova só vale depois de reiniciar o app.", "Saving a .kdl in themes/ or %APPDATA%\\larpercord\\themes applies it right away. A new folder only counts after restarting the app.")
            else
                i18n.tr("Salvar um .kdl em themes/ ou ~/.config/larpercord/themes aplica na hora. Uma pasta nova só vale depois de reiniciar o app.", "Saving a .kdl in themes/ or ~/.config/larpercord/themes applies it right away. A new folder only counts after restarting the app."), &s.hot_reload);
            // Uma opção só para a bandeja: ligada, o ícone fica lá da abertura até sair e
            // fechar a janela esconde nele; desligada, nenhum ícone nem processo dele, e
            // fechar sai. Clicar no ícone alterna a janela nos dois sistemas (no Linux pelo
            // StatusNotifierItem do processo do ícone, platform/sni.zig).
            const has_tray = tray.hostSeen(ctx.now_ms);
            p.toggleIf(i18n.tr("Fechar para a bandeja", "Close to tray"), i18n.tr("O ícone fica na bandeja do sistema enquanto o app estiver aberto: clicar nele mostra ou esconde a janela, o menu tem Abrir e Sair, e fechar a janela deixa o app conectado lá. Com a opção desligada, não há ícone e fechar encerra o app.", "The icon stays in the system tray while the app runs: clicking it shows or hides the window, its menu has Open and Quit, and closing the window keeps the app connected there. When off, there's no icon and closing quits the app."), &s.close_to_tray, has_tray);
            if (!has_tray) {
                const y0 = p.y;
                p.note(i18n.tr("Indisponível: nenhum painel do sistema mostra ícones agora (StatusNotifier), então fechar a janela encerra o app. Com a opção ligada, o ícone aparece quando houver um.", "Unavailable: no system panel shows icons right now (StatusNotifier), so closing the window quits the app. While on, the icon appears once there is one."));
                qa.mark(.{ .x = p.x, .y = y0, .w = p.w, .h = p.y - y0 }, "tray-unavailable", .{});
            }
            // A porta do `larpercord ctl` (app_ctl.zig) abre e fecha com a opção. Na
            // demonstração ela só existe com LARPER_CTL (os testes usam).
            if (!sys.web) {
                const ctl_ok = @import("../platform/ctl.zig").allowed;
                p.toggleIf(i18n.tr("Controle externo (larpercord ctl)", "External control (larpercord ctl)"), i18n.tr("Scripts e atalhos do sistema controlam o app aberto com o larpercord ctl: mutar, aperte para falar, mostrar a janela, abrir um canal, contar as não lidas. Só o seu usuário deste computador consegue usar.", "Scripts and system shortcuts control the running app with larpercord ctl: mute, push to talk, show the window, open a channel, count unread messages. Only your user on this computer can use it."), &s.external_control, ctl_ok);
                if (!ctl_ok) p.note(i18n.tr("Na demonstração, só com LARPER_CTL=1 (para testes).", "In the demo, only with LARPER_CTL=1 (for testing)."));
            }
            // Abrir com o computador (e os links discord://): ui/settings_sistema.zig.
            @import("settings_sistema.zig").section(p, has_tray);
            textSection(p);
            debugSection(p);
            dataSection(p);
        },
        .filtros => @import("settings_filtros.zig").page(ctx, p.dl, p.x, &p.y, p.w),
        .voz => @import("settings_voz.zig").draw(p),
        .conta => account(p),
        .privacidade_discord => @import("settings_privacidade_discord.zig").page(p),
        .apps => @import("settings_apps.zig").page(p),
        .dispositivos => @import("settings_dispositivos.zig").page(p),
        .conexoes => @import("settings_conexoes.zig").page(p),
        .animacoes => @import("settings_animacoes.zig").page(p),
        .desempenho => performance(p),
        .lsp => @import("settings_lsp.zig").draw(p),
        .plugins => @import("plugins_page.zig").draw(p),
        .recursos => @import("recursos.zig").draw(p),
        .atualizacoes => @import("settings_update.zig").draw(p),
        .novidades => @import("settings_update.zig").changelog(p),
        .sobre => about(p),
    }
}

/// Os botões das notificações não aparecem aqui: por quê. Nulo: aparecem (ou nenhuma
/// notificação saiu ainda para saber).
fn semBotoes() ?[]const u8 {
    if (sys.windows) {
        if (!@import("../platform/notif_win.zig").recusado()) return null;
        return i18n.tr("O Windows não aceitou as notificações com botões: elas saem como antes, sem botões.", "Windows didn't accept notifications with buttons: they go out as before, without buttons.");
    } else {
        const dbus = @import("../platform/notif_dbus.zig");
        return switch (dbus.estado()) {
            .pronto => if (dbus.caps().acoes) null else i18n.tr("O servidor de notificações deste sistema não mostra botões.", "This system's notification server doesn't show buttons."),
            .sem, .sem_servidor => i18n.tr("Sem um servidor de notificações pelo D-Bus, elas saem pelo notify-send, sem botões.", "Without a notification server on D-Bus, they go out through notify-send, without buttons."),
            .parado, .conectando => null,
        };
    }
}

/// O texto de um tema no idioma da interface. O inglês do .kdl é a chave nas tabelas
/// de tradução (tools/i18n_strings.py coleta os -en dos temas embutidos); tema da
/// comunidade sem tradução fica em inglês, e sem inglês, no português.
fn themeText(pt: []const u8, en: []const u8) []const u8 {
    return if (en.len == 0) pt else i18n.tr(pt, en);
}

fn themeGrid(p: *Page, previews: []const Preview) void {
    const ctx = p.ctx;
    const cols: usize = if (p.w > 600) 3 else 2;
    const gap: f32 = 14;
    const cw = (p.w - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    // Embaixo da miniatura: o nome e a descrição em até duas linhas.
    const ch: f32 = cw * 0.62 + 64;
    for (previews, 0..) |pv, i| {
        const col = i % cols;
        const row = i / cols;
        const r: d.Rect = .{ .x = p.x + @as(f32, @floatFromInt(col)) * (cw + gap), .y = p.y + @as(f32, @floatFromInt(row)) * (ch + gap), .w = cw, .h = ch };
        if (coleta.ativa) {
            sbusca.registra(.item, pv.name, themeText(pv.description, pv.description_en));
            continue;
        }
        sbusca.aqui(ctx, p.dl, .item, pv.name, r);
        const hb = d.hit(ctx, 500 + i, r);
        qa.mark(r, "theme-card:{s}", .{pv.name});
        if (hb.clicked) ctx.act(.{ .set_theme = i });
        const sel = i == ctx.theme_index;
        const k = anim.to(anim.id("tcard", i), if (sel) 1 else if (hb.hovered) 0.5 else 0, 18);
        d.rect(p.dl, r, ctx.col(.rail).mix(ctx.col(.elevated), 0.4), 12);
        // Miniatura com as cores do tema.
        const m: d.Rect = .{ .x = r.x + 8, .y = r.y + 8, .w = r.w - 16, .h = r.h - 72 };
        miniature(p.dl, pv, m);
        d.border(p.dl, r, ctx.col(.accent).alpha(0.25 + 0.75 * k), 12, 1 + k * 1.5);
        d.text(p.dl, p.font(.semibold), 15, r.x + 12, r.bottom() - 58, ctx.col(.text), pv.name);
        const desc = themeText(pv.description, pv.description_en);
        _ = inbox.wrapText(p.dl, p.font(.regular), 12, r.x + 12, r.bottom() - 38, r.w - 24, desc, 2, ctx.col(.muted));
        // Japonês não tem espaço para quebrar (fica numa linha, cortada), e uma descrição
        // longa pode passar das duas linhas: o texto inteiro aparece ao passar o mouse.
        const desc_w = d.width(p.font(.regular), 12, desc);
        const no_break = std.mem.indexOfScalar(u8, desc, ' ') == null;
        if (desc_w > r.w - 24 and (no_break or desc_w > (r.w - 24) * 1.8)) d.tip(ctx, r, desc, hb.hovered);
        if (sel) {
            d.circle(p.dl, r.right() - 18, r.y + 18, 10, ctx.col(.accent));
            d.line(p.dl, r.right() - 22, r.y + 18, r.right() - 19, r.y + 21, ctx.col(.accent_text), 2);
            d.line(p.dl, r.right() - 19, r.y + 21, r.right() - 13, r.y + 14, ctx.col(.accent_text), 2);
        }
    }
    const rows = (previews.len + cols - 1) / cols;
    p.y += @as(f32, @floatFromInt(rows)) * (ch + gap) + 4;
}

/// Desenho em miniatura do layout de cada tema.
fn miniature(dl: *c.ImDrawList, pv: Preview, m: d.Rect) void {
    const radius: f32 = 8;
    d.rect(dl, m, if (pv.transparent) pv.accent.mix(pv.bg, 0.55) else pv.bg, radius);
    const u = m.w / 100;
    const line_col = pv.text.alpha(0.35);
    switch (pv.kind) {
        .desktop => {
            // Papel de parede, janela flutuante com semáforo e Dock.
            d.rect(dl, m, pv.accent.mix(pv.bg, 0.45), radius);
            d.rect(dl, .{ .x = m.x, .y = m.y, .w = m.w, .h = 4 * u }, pv.bg.alpha(0.5), 0);
            const win: d.Rect = .{ .x = m.x + 8 * u, .y = m.y + 8 * u, .w = m.w - 16 * u, .h = m.h - 21 * u };
            d.shadow(dl, win, 3 * u, 3 * u, d.Rgba.black.alpha(0.4));
            d.rect(dl, win, pv.surface, 3 * u);
            d.rectFlags(dl, .{ .x = win.x, .y = win.y, .w = 22 * u, .h = win.h }, pv.sidebar.mix(pv.accent, 0.12), 3 * u, c.ImDrawFlags_RoundCornersLeft);
            for ([_]u32{ 0xff5f57, 0xfebc2e, 0x28c840 }, 0..) |hex, i| d.circle(dl, win.x + (3 + 3 * @as(f32, @floatFromInt(i))) * u, win.y + 3 * u, 1.1 * u, d.Rgba.hex(hex));
            for (0..4) |i| d.rect(dl, .{ .x = win.x + 3 * u, .y = win.y + 8 * u + @as(f32, @floatFromInt(i)) * 5 * u, .w = 15 * u, .h = 2 * u }, line_col, u);
            for (0..3) |i| d.rect(dl, .{ .x = win.x + 27 * u, .y = win.y + 7 * u + @as(f32, @floatFromInt(i)) * 7 * u, .w = (28 + @as(f32, @floatFromInt((i * 11) % 18))) * u, .h = 3 * u }, if (i == 1) pv.accent else line_col, 1.5 * u);
            const dock: d.Rect = .{ .x = m.x + 30 * u, .y = m.bottom() - 10 * u, .w = 40 * u, .h = 7 * u };
            d.rect(dl, dock, pv.surface.alpha(0.75), 2.5 * u);
            for (0..5) |i| d.rect(dl, .{ .x = dock.x + (3 + 7.2 * @as(f32, @floatFromInt(i))) * u, .y = dock.y + 1.5 * u, .w = 4 * u, .h = 4 * u }, pv.accent.alpha(if (i == 0) 1 else 0.6), u);
        },
        .classic => {
            d.rectFlags(dl, .{ .x = m.x, .y = m.y, .w = 9 * u, .h = m.h }, pv.rail, radius, c.ImDrawFlags_RoundLeft);
            for (0..4) |i| d.circle(dl, m.x + 4.5 * u, m.y + 7 * u + @as(f32, @floatFromInt(i)) * 9 * u, 3 * u, pv.accent.alpha(if (i == 0) 1 else 0.45));
            d.rect(dl, .{ .x = m.x + 9 * u, .y = m.y, .w = 22 * u, .h = m.h }, pv.sidebar, 0);
            for (0..5) |i| d.rect(dl, .{ .x = m.x + 12 * u, .y = m.y + 6 * u + @as(f32, @floatFromInt(i)) * 6 * u, .w = 15 * u, .h = 2.2 * u }, line_col, u);
            for (0..5) |i| {
                const yy = m.y + 8 * u + @as(f32, @floatFromInt(i)) * 10 * u;
                d.circle(dl, m.x + 37 * u, yy, 2.6 * u, pv.accent.alpha(0.6));
                d.rect(dl, .{ .x = m.x + 42 * u, .y = yy - 2 * u, .w = (30 + @as(f32, @floatFromInt((i * 13) % 25))) * u, .h = 2.2 * u }, line_col, u);
            }
        },
        .glass => {
            const g = 2.5 * u;
            const card = pv.surface;
            d.rect(dl, .{ .x = m.x + g, .y = m.y + g, .w = 8 * u, .h = m.h - g * 2 - 7 * u }, card, 3 * u);
            d.rect(dl, .{ .x = m.x + g * 2 + 8 * u, .y = m.y + g, .w = 20 * u, .h = m.h - g * 2 - 7 * u }, card, 3 * u);
            const cx = m.x + g * 3 + 28 * u;
            d.rect(dl, .{ .x = cx, .y = m.y + g, .w = m.right() - cx - g, .h = 6 * u }, card, 3 * u);
            d.rect(dl, .{ .x = cx, .y = m.y + g * 2 + 6 * u, .w = m.right() - cx - g, .h = m.h - g * 4 - 13 * u }, card, 3 * u);
            d.rect(dl, .{ .x = m.x + g, .y = m.bottom() - g - 5 * u, .w = m.w - g * 2, .h = 5 * u }, card, 2.5 * u);
            for (0..4) |i| d.rect(dl, .{ .x = cx + 4 * u, .y = m.y + 18 * u + @as(f32, @floatFromInt(i)) * 7 * u, .w = (25 + @as(f32, @floatFromInt((i * 11) % 20))) * u, .h = 2 * u }, line_col, u);
        },
        .terminal => {
            d.rect(dl, .{ .x = m.x, .y = m.y, .w = m.w, .h = 5 * u }, pv.elevated, 0);
            d.rect(dl, .{ .x = m.x + 2 * u, .y = m.y + 1 * u, .w = 10 * u, .h = 3 * u }, pv.accent, 0);
            d.border(dl, .{ .x = m.x + 2 * u, .y = m.y + 7 * u, .w = 22 * u, .h = m.h - 18 * u }, pv.text.alpha(0.3), 0, 1);
            d.border(dl, .{ .x = m.x + 26 * u, .y = m.y + 7 * u, .w = m.w - 28 * u, .h = m.h - 18 * u }, pv.accent.alpha(0.8), 0, 1);
            for (0..6) |i| {
                const yy = m.y + 11 * u + @as(f32, @floatFromInt(i)) * 5.5 * u;
                d.rect(dl, .{ .x = m.x + 29 * u, .y = yy, .w = 6 * u, .h = 1.8 * u }, pv.text.alpha(0.3), 0);
                d.rect(dl, .{ .x = m.x + 37 * u, .y = yy, .w = 8 * u, .h = 1.8 * u }, pv.accent.alpha(0.7), 0);
                d.rect(dl, .{ .x = m.x + 47 * u, .y = yy, .w = (20 + @as(f32, @floatFromInt((i * 17) % 30))) * u, .h = 1.8 * u }, pv.text.alpha(0.55), 0);
            }
            d.rect(dl, .{ .x = m.x, .y = m.bottom() - 5 * u, .w = m.w, .h = 5 * u }, pv.elevated, 0);
        },
        .bubbles => {
            d.rect(dl, .{ .x = m.x + 3 * u, .y = m.y + 3 * u, .w = m.w - 6 * u, .h = 7 * u }, pv.surface, 3.5 * u);
            for (0..4) |i| d.rect(dl, .{ .x = m.x + 5 * u + @as(f32, @floatFromInt(i)) * 14 * u, .y = m.y + 4.5 * u, .w = 12 * u, .h = 4 * u }, if (i == 0) pv.accent.alpha(0.3) else pv.text.alpha(0.08), 2 * u);
            d.rect(dl, .{ .x = m.x + 3 * u, .y = m.y + 13 * u, .w = 24 * u, .h = m.h - 16 * u }, pv.surface, 4 * u);
            for (0..4) |i| d.rect(dl, .{ .x = m.x + 5 * u, .y = m.y + 16 * u + @as(f32, @floatFromInt(i)) * 7 * u, .w = 20 * u, .h = 5 * u }, if (i == 1) pv.accent else pv.text.alpha(0.06), 2.5 * u);
            const cx = m.x + 30 * u;
            d.rect(dl, .{ .x = cx, .y = m.y + 13 * u, .w = m.right() - cx - 3 * u, .h = m.h - 16 * u }, pv.surface, 4 * u);
            d.rect(dl, .{ .x = cx + 4 * u, .y = m.y + 18 * u, .w = 28 * u, .h = 6 * u }, pv.elevated, 3 * u);
            d.rect(dl, .{ .x = m.right() - 40 * u, .y = m.y + 27 * u, .w = 32 * u, .h = 6 * u }, pv.bubble, 3 * u);
            d.rect(dl, .{ .x = cx + 4 * u, .y = m.y + 36 * u, .w = 22 * u, .h = 6 * u }, pv.elevated, 3 * u);
        },
        .mirror => {
            d.rectFlags(dl, .{ .x = m.right() - 9 * u, .y = m.y, .w = 9 * u, .h = m.h }, pv.rail, radius, c.ImDrawFlags_RoundRight);
            for (0..4) |i| d.rect(dl, .{ .x = m.right() - 7.5 * u, .y = m.y + 4 * u + @as(f32, @floatFromInt(i)) * 9 * u, .w = 6 * u, .h = 6 * u }, pv.accent.alpha(if (i == 0) 1 else 0.4), u);
            d.rect(dl, .{ .x = m.right() - 31 * u, .y = m.y, .w = 22 * u, .h = m.h }, pv.sidebar, 0);
            d.rect(dl, .{ .x = m.right() - 28 * u, .y = m.y + 4 * u, .w = 15 * u, .h = 2.5 * u }, pv.accent, u);
            for (0..4) |i| d.rect(dl, .{ .x = m.right() - 28 * u, .y = m.y + 12 * u + @as(f32, @floatFromInt(i)) * 6 * u, .w = 14 * u, .h = 2 * u }, line_col, u);
            for (0..5) |i| {
                const yy = m.y + 8 * u + @as(f32, @floatFromInt(i)) * 10 * u;
                d.rect(dl, .{ .x = m.x + 5 * u, .y = yy - 2.5 * u, .w = 5 * u, .h = 5 * u }, pv.accent.alpha(0.6), u);
                d.rect(dl, .{ .x = m.x + 13 * u, .y = yy - 1 * u, .w = (28 + @as(f32, @floatFromInt((i * 13) % 22))) * u, .h = 2.2 * u }, line_col, u);
            }
        },
        .office => {
            d.rectFlags(dl, .{ .x = m.x, .y = m.y, .w = 28 * u, .h = m.h }, pv.sidebar, radius, c.ImDrawFlags_RoundLeft);
            for (0..3) |i| {
                const yy = m.y + 5 * u + @as(f32, @floatFromInt(i)) * 6 * u;
                d.rect(dl, .{ .x = m.x + 3 * u, .y = yy, .w = 4 * u, .h = 4 * u }, pv.accent.mix(d.Rgba.white, 0.3), u);
                d.rect(dl, .{ .x = m.x + 9 * u, .y = yy + 1 * u, .w = 14 * u, .h = 2 * u }, d.Rgba.white.alpha(0.6), u);
            }
            for (0..5) |i| d.rect(dl, .{ .x = m.x + 3 * u, .y = m.y + 26 * u + @as(f32, @floatFromInt(i)) * 5.5 * u, .w = 22 * u, .h = 3.5 * u }, if (i == 1) pv.accent else d.Rgba.white.alpha(0.12), u);
            for (0..5) |i| {
                const yy = m.y + 8 * u + @as(f32, @floatFromInt(i)) * 10 * u;
                d.rect(dl, .{ .x = m.x + 32 * u, .y = yy - 2.5 * u, .w = 5 * u, .h = 5 * u }, pv.accent.alpha(0.5), u);
                d.rect(dl, .{ .x = m.x + 40 * u, .y = yy - 1 * u, .w = (28 + @as(f32, @floatFromInt((i * 13) % 22))) * u, .h = 2.2 * u }, pv.text.alpha(0.35), u);
            }
        },
        .zen => {
            const cx = m.x + m.w * 0.22;
            const cw = m.w * 0.56;
            d.rect(dl, .{ .x = cx, .y = m.y + 5 * u, .w = 20 * u, .h = 3 * u }, pv.text.alpha(0.7), u);
            for (0..5) |i| d.rect(dl, .{ .x = cx, .y = m.y + 14 * u + @as(f32, @floatFromInt(i)) * 7 * u, .w = cw * (0.5 + @as(f32, @floatFromInt((i * 7) % 5)) / 10), .h = 2.4 * u }, line_col, u);
            d.rect(dl, .{ .x = cx, .y = m.bottom() - 10 * u, .w = cw, .h = 6 * u }, pv.elevated, 3 * u);
        },
    }
}

/// E-mail só aparece ao clicar em "Mostrar" (não fica na tela num print).
var show_email = false;
var mask_buf: [64]u8 = undefined;

/// "ab•••••@g••••.com": as duas primeiras letras e o fim do domínio.
fn maskEmail(buf: []u8, email: []const u8) []const u8 {
    return @import("../core/seguranca.zig").mascararEmail(buf, email);
}

/// A foto de Minha conta troca com um clique (o lápis no canto avisa): o
/// mesmo seletor do menu do painel (ui/conta_menu.zig).
fn avatarEdit(p: *Page, cx: f32, cy: f32) void {
    const ctx = p.ctx;
    const ar: d.Rect = .{ .x = cx - 40, .y = cy - 40, .w = 80, .h = 80 };
    const hb = d.hit(ctx, p.id(), ar);
    qa.mark(ar, "account-avatar", .{});
    const busy = ctx.st.conta.image_busy and ctx.st.conta.image_going.eql(.{ .kind = .avatar });
    if (hb.hovered or busy) {
        d.circle(p.dl, cx, cy, 40, d.Rgba.black.alpha(0.45));
        const t = if (busy) i18n.tr("ENVIANDO…", "UPLOADING…") else i18n.tr("TROCAR", "CHANGE");
        d.text(p.dl, p.font(.bold), 11, cx - d.width(p.font(.bold), 11, t) / 2, cy - 6, d.Rgba.white, t);
    }
    // O lápis num círculo no canto de baixo, por cima da borda da foto.
    const bx = cx + 28;
    const by = cy + 28;
    d.circle(p.dl, bx, by, 15, ctx.col(.rail));
    d.circle(p.dl, bx, by, 12, if (hb.hovered) ctx.col(.accent).mix(d.Rgba.black, 0.12) else ctx.col(.accent));
    icons.pencil(p.dl, bx, by, 0.5, ctx.col(.accent_text).u());
    d.tip(ctx, ar, i18n.tr("Trocar foto", "Change avatar"), hb.hovered);
    if (hb.clicked and !busy) @import("conta_menu.zig").pickAvatar(ctx);
}

/// A imagem do banner da conta na faixa do cartão, cortando o excesso (como no perfil).
/// false = sem banner, ou ainda baixando.
fn accountBanner(ctx: *d.Ctx, dl: *c.ImDrawList, br: d.Rect, uid: types.Id, pf: ?types.Profile) bool {
    const prof = pf orelse return false;
    if (prof.banner.len == 0) return false;
    var ub: [192]u8 = undefined;
    const url = @import("profile.zig").bannerUrl(&ub, uid, prof.banner);
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    switch (ctx.images.getEx(url, br.w * scale, br.w * scale, ctx.st.window_focused)) {
        .ready => |t| {
            const iw: f32 = @floatFromInt(t.w);
            const ih: f32 = @floatFromInt(t.h);
            const vh = @min(1.0, br.h / br.w * iw / ih);
            const v0 = (1 - vh) / 2;
            c.ImDrawList_AddImageRounded(dl, t.ref, d.v(br.x, br.y), d.v(br.right(), br.bottom()), d.v(0, v0), d.v(1, v0 + vh), d.Rgba.white.col(1), 10, c.ImDrawFlags_RoundCornersTop);
            return true;
        },
        else => return false,
    }
}

fn account(p: *Page) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    const me = ctx.store.user(ctx.store.me) orelse return;
    p.title(i18n.tr("Minha conta", "My Account"));
    const card: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 250 };
    d.rect(p.dl, card, ctx.col(.rail), 10);
    const banner: d.Rect = .{ .x = card.x, .y = card.y, .w = card.w, .h = 100 };
    // O banner de verdade; sem ele, a cor do banner; sem ela, a do cargo.
    const pf = ctx.store.profile(me.id, 0);
    if (!accountBanner(ctx, p.dl, banner, me.id, pf)) {
        const accent = if (pf) |x| x.accent else 0;
        const col = if (accent != 0) d.Rgba.hex(accent) else ctx.th.role(me.role);
        const tint = if (accent != 0) col.mix(ctx.col(.accent), 0.15) else ctx.col(.accent);
        c.ImDrawList_AddRectFilledMultiColor(p.dl, d.v(banner.x, banner.y), d.v(banner.right(), banner.bottom()), col.u(), tint.u(), tint.mix(d.Rgba.black, 0.3).u(), col.mix(d.Rgba.black, 0.3).u());
    }
    d.circle(p.dl, card.x + 64, banner.bottom(), 46, ctx.col(.rail));
    w.avatar(ctx, p.dl, card.x + 64, banner.bottom(), 80, me.id, .circle, ctx.col(.rail), 1);
    avatarEdit(p, card.x + 64, banner.bottom());
    d.text(p.dl, p.font(.bold), 20, card.x + 120, banner.bottom() + 10, ctx.col(.text), me.name);
    const er: d.Rect = .{ .x = card.x + 16, .y = banner.bottom() + 56, .w = card.w - 32, .h = 80 };
    d.rect(p.dl, er, ctx.col(.sidebar), 8);
    const hidden = "••••••••";
    var ub: [80]u8 = undefined;
    const uname = if (ctx.store.me_username) |x| (if (s.streamer_mode) hidden else std.fmt.bufPrint(&ub, "@{s}", .{x}) catch x) else "—";
    d.text(p.dl, p.font(.bold), 12, er.x + 14, er.y + 12, ctx.col(.muted), i18n.tr("NOME DE USUÁRIO", "USERNAME"));
    d.text(p.dl, p.font(.medium), 15, er.x + 14, er.y + 28, ctx.col(.text), uname);
    const ex = er.x + er.w / 2;
    d.text(p.dl, p.font(.bold), 12, ex, er.y + 12, ctx.col(.muted), i18n.tr("E-MAIL", "EMAIL"));
    // Escondido até pedir (botão Mostrar), e sempre no modo streamer.
    const visible = show_email and !s.streamer_mode;
    const email = if (ctx.store.me_email) |x| (if (visible) x else maskEmail(&mask_buf, x)) else if (ctx.store.demo) i18n.tr("— (demonstração)", "— (demo)") else "—";
    const ew = d.textClipped(p.dl, p.font(.medium), 15, ex, er.y + 28, ctx.col(.text), email, er.w / 2 - 80);
    if (ctx.store.me_email != null and !s.streamer_mode) {
        const lbl = if (show_email) i18n.tr("Esconder", "Hide") else i18n.tr("Mostrar", "Reveal");
        const br: d.Rect = .{ .x = ex + ew + 8, .y = er.y + 26, .w = d.width(p.font(.semibold), 13, lbl) + 4, .h = 20 };
        const hb = d.hit(ctx, p.id(), br);
        qa.mark(br, "email-toggle", .{});
        d.text(p.dl, p.font(.semibold), 13, br.x + 2, d.centerY(br, 13), if (hb.hovered) ctx.col(.text) else ctx.col(.link), lbl);
        if (hb.clicked) show_email = !show_email;
    }
    // O telefone, sempre escondido (só os quatro últimos dígitos).
    {
        const sg = &ctx.st.seguranca;
        var pb: [64]u8 = undefined;
        var lb: [160]u8 = undefined;
        const fone = if (sg.phone.len == 0) i18n.tr("nenhum", "none") else if (s.streamer_mode) hidden else @import("../core/seguranca.zig").mascararTelefone(&pb, sg.phone.slice());
        _ = d.textClipped(p.dl, p.font(.regular), 12.5, er.x + 14, er.y + 54, ctx.col(.faint), i18n.fmt(&lb, "Telefone: {s}", "Phone: {s}", .{fone}), er.w - 28);
    }
    p.y += card.h + 24;
    @import("settings_conta.zig").profile(ctx, p.dl, p.x, &p.y, p.w);
    // Nome de usuário, e-mail, senha, 2FA, os dados e a remoção da conta.
    @import("settings_seguranca.zig").section(p);
    p.heading(i18n.tr("Sessão", "Session"));
    p.note(if (ctx.store.demo) i18n.tr("Você está no modo demonstração. Sair leva à tela de login.", "You're in demo mode. Logging out takes you to the sign-in screen.") else i18n.tr("Sair desconecta e apaga o token desta conta neste computador (as outras contas guardadas continuam).", "Logging out disconnects and deletes this account's token from this computer (other saved accounts stay)."));
    if (p.button(i18n.tr("Sair", "Log Out"), true)) ctx.act(.logout);
    p.y += 8;
}

fn statRow(p: *Page, h: f32, label: []const u8, value: []const u8) void {
    const ctx = p.ctx;
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
    if (coleta.ativa) {
        sbusca.registra(.item, label, "");
        p.y += h + 8;
        return;
    }
    sbusca.aqui(ctx, p.dl, .item, label, r);
    d.rect(p.dl, r, ctx.col(.rail).alpha(0.6), ctx.th.radius + 2);
    d.text(p.dl, p.font(.medium), 15, r.x + 16, d.centerY(r, 15), ctx.col(.muted), label);
    p.markText(.{ .x = r.x + 16, .y = d.centerY(r, 15), .w = d.width(p.font(.medium), 15, label), .h = 15 });
    const vw = d.width(p.font(.bold), 18, value);
    d.text(p.dl, p.font(.bold), 18, r.right() - 16 - vw, d.centerY(r, 18), ctx.col(.accent).mix(ctx.col(.text), 0.3), value);
    p.markText(.{ .x = r.right() - 16 - vw, .y = d.centerY(r, 18), .w = vw, .h = 18 });
    p.y += h + 8;
}

fn mbText(buf: []u8, prefix: []const u8, kb: u64) []const u8 {
    if (kb < 1024) return std.fmt.bufPrint(buf, "{s}{d} KB", .{ prefix, kb }) catch "";
    return std.fmt.bufPrint(buf, "{s}{d}.{d} MB", .{ prefix, kb / 1024, (kb % 1024) * 10 / 1024 }) catch "";
}

/// Varrer a conta custa: basta de vez em quando, e só com a página aberta.
pub var mem_use: mem_use_mod.MemUse = .{};
var mem_use_ms: i64 = 0;
/// A última divisão mostrada (o QA confere que as partes somam o total).
pub var mem_partes_vistas: mem_partes.Partes = .{};

/// O nome de cada parte da RAM (core/mem_partes.zig) na página.
fn parteLabel(buf: []u8, x: mem_partes.Parte) []const u8 {
    return switch (x) {
        .programa => i18n.tr("Programa (o executável)", "Program (the executable)"),
        .bibliotecas => i18n.tr("Bibliotecas do sistema", "System libraries"),
        .fontes => i18n.tr("Fontes", "Fonts"),
        .driver => i18n.tr("Driver de vídeo", "Video driver"),
        .arquivos => i18n.tr("Outros arquivos", "Other files"),
        .pilhas => i18n.tr("Pilhas das threads", "Thread stacks"),
        .sdl => i18n.tr("Janela e texturas (SDL)", "Window and textures (SDL)"),
        .imgui => i18n.tr("Interface (Dear ImGui)", "Interface (Dear ImGui)"),
        .atlas => i18n.tr("Atlas das letras (Dear ImGui)", "Glyph atlas (Dear ImGui)"),
        .freetype => i18n.tr("Letras (FreeType)", "Glyphs (FreeType)"),
        .curl => i18n.tr("Conexões (curl)", "Connections (curl)"),
        .openssl => i18n.tr("Criptografia (OpenSSL)", "Encryption (OpenSSL)"),
        .lua => i18n.tr("Plugins (Lua)", "Plugins (Lua)"),
        .mensagens => i18n.fmt(buf, "Mensagens ({d})", "Messages ({d})", .{mem_use.n_messages}),
        .pessoas => i18n.fmt(buf, "Pessoas ({d})", "People ({d})", .{mem_use.n_people}),
        .lugares => i18n.fmt(buf, "Servidores ({d}) e canais ({d})", "Servers ({d}) and channels ({d})", .{ mem_use.n_guilds, mem_use.n_channels }),
        .resto_heap => i18n.tr("O resto: o app, o driver de vídeo e outras bibliotecas", "The rest: the app, the video driver and other libraries"),
        .heap_livre => i18n.tr("Heap livre, ainda não devolvido", "Free heap, not returned yet"),
        .anonima => if (mem_partes_vistas.tem[@intFromEnum(mem_partes.Parte.resto_heap)])
            i18n.tr("Fora do malloc (driver de vídeo e bibliotecas)", "Outside malloc (video driver and libraries)")
        else
            i18n.tr("O resto (o app, o driver de vídeo e o sistema)", "The rest (the app, the video driver and the system)"),
    };
}

/// Uma linha da divisão: as do heap ocupado entram recuadas, embaixo da linha dele.
fn parteRow(p: *Page, h: f32, label: []const u8, value: []const u8, recuo: bool) void {
    const x0 = p.x;
    const w0 = p.w;
    if (recuo) {
        p.x += 24;
        p.w -= 24;
    }
    statRow(p, h, label, value);
    p.x = x0;
    p.w = w0;
}

fn memoryRows(p: *Page) void {
    const ctx = p.ctx;
    const row_h = 40;
    if (!coleta.ativa and (ctx.now_ms - mem_use_ms >= 2000 or ctx.now_ms < mem_use_ms)) {
        mem_use_ms = ctx.now_ms;
        mem_use = mem_use_mod.of(ctx.store);
    }
    var l: [64]u8 = undefined;
    var v: [32]u8 = undefined;
    p.heading(i18n.tr("Para onde vai a memória", "Where the memory goes"));
    const pt = @import("../app_memoria.zig").partes(mem_use);
    mem_partes_vistas = pt;
    if (pt.total_kb == 0) {
        p.note(i18n.tr("Medindo…", "Measuring…"));
        return;
    }
    var heap_aberto = false;
    for (std.enums.values(mem_partes.Parte)) |x| {
        if (!pt.tem[@intFromEnum(x)]) continue;
        // O heap ocupado (só com o mapa: fora do Linux não se sabe o que é heap).
        if (x.doHeap() and !heap_aberto and pt.tem[@intFromEnum(mem_partes.Parte.resto_heap)]) {
            heap_aberto = true;
            statRow(p, row_h, i18n.tr("Heap em uso (malloc)", "Heap in use (malloc)"), mbText(&v, "", pt.heapUsado()));
        }
        // Uma parte zerada (menos de 1 KB) só enche a lista; a busca ainda acha o nome.
        if (pt.get(x) == 0 and !coleta.ativa) continue;
        const est = x == .mensagens or x == .pessoas or x == .lugares;
        parteRow(p, row_h, parteLabel(&l, x), mbText(&v, if (est) "~" else "", pt.get(x)), x.doHeap() and heap_aberto);
    }
    statRow(p, row_h, if (sys.windows) i18n.tr("Total (memória privada)", "Total (private memory)") else i18n.tr("Total (PSS, a soma das partes)", "Total (PSS, the sum of the parts)"), mbText(&v, "", pt.soma()));
    p.note(i18n.tr("Cada parte sai do mapa de memória do processo e do que o malloc e as bibliotecas contam, e as partes somam o total. Com ~ é estimativa (o resto do heap fica com a diferença).", "Each part comes from the process memory map and from what malloc and the libraries count, and the parts add up to the total. Values with ~ are estimates (the rest of the heap gets the difference)."));
    statRow(p, row_h, i18n.fmt(&l, "Imagens ({d})", "Images ({d})", .{ctx.images.readyCount()}), mbText(&v, "", ctx.images.bytes / 1024));
    p.note(i18n.tr("As imagens ficam na memória da placa de vídeo, fora da conta acima; no renderizador por software, elas são parte do SDL.", "Images live in video memory, outside the count above; with the software renderer, they are part of SDL."));
}

fn performance(p: *Page) void {
    const ctx = p.ctx;
    p.title(i18n.tr("Desempenho", "Performance"));
    p.note(i18n.tr("Números ao vivo deste processo.", "Live numbers from this process."));
    var buf: [128]u8 = undefined;
    // (A busca lendo a página fora da tela não é alguém olhando os números.)
    if (!coleta.ativa) @atomicStore(bool, &ctx.stats.ram_seen, true, .monotonic);
    const built = ctx.stats.frames_built;
    const skipped = ctx.stats.frames_skipped;
    const stats = [_]struct { label: []const u8, value: []const u8 }{
        // No Windows o número é a memória privada do processo, não o PSS (platform/window.zig).
        .{ .label = if (sys.windows) i18n.tr("RAM (privada)", "RAM (private)") else "RAM (PSS)", .value = mbText(buf[0..32], "", ctx.stats.ram_kb) },
        .{ .label = i18n.tr("Tempo de CPU por quadro", "CPU time per frame"), .value = std.fmt.bufPrint(buf[32..64], "{d}.{d:0>2} ms", .{ ctx.stats.frame_us / 1000, (ctx.stats.frame_us % 1000) / 10 }) catch "" },
        .{ .label = i18n.tr("Quadros iguais, sem desenhar", "Unchanged frames, not drawn"), .value = std.fmt.bufPrint(buf[96..128], "{d}% ({d})", .{ skipped * 100 / @max(built, 1), skipped }) catch "" },
        .{ .label = i18n.tr("CPU parado", "Idle CPU"), .value = i18n.tr("0% (dorme esperando eventos)", "0% (sleeps until there are events)") },
        .{ .label = i18n.tr("Mensagens por canal", "Messages per channel"), .value = i18n.fmt(buf[64..96], "até {d} na memória", "up to {d} in memory", .{ctx.store.max_messages}) },
    };
    for (stats) |st| statRow(p, 56, st.label, st.value);
    // Para relatar um problema de desempenho (app_relatorio.zig): só números e nomes técnicos.
    if (p.buttonSoft(i18n.tr("Copiar relatório", "Copy report"))) {
        if (@import("../app_relatorio.zig").texto(ctx.st.gpa, ctx.store, ctx.images, ctx.stats, &ctx.st.settings)) |t| ctx.act(.{ .copy = t }) else |_| {}
    }
    p.note(i18n.tr("Copia em texto a versão, o sistema, o renderizador e a placa de vídeo, a RAM por partes, o tempo do quadro, a CPU de cada thread, o FFmpeg e os caches, para colar numa issue. Sem token, nomes nem mensagens. O mesmo sai em JSON no comando larpercord ctl stats.", "Copies as text the version, system, renderer and graphics card, RAM by part, frame time, CPU per thread, FFmpeg and the caches, to paste in an issue. No token, names or messages. The same comes as JSON from the larpercord ctl stats command."));
    memoryRows(p);
    rendererSection(p);
    p.divider();
    p.heading(i18n.tr("Limites de memória", "Memory limits"));
    const s = &ctx.st.settings;
    p.slider(i18n.tr("Imagens na memória", "Images in memory"), &s.image_cache_mb, 16, 128, "{d:.0} MB", 1);
    p.slider(i18n.tr("Cada GIF", "Each GIF"), &s.gif_limit_mb, 4, 32, "{d:.0} MB", 1);
    p.slider(i18n.tr("Mensagens na memória", "Messages in memory"), &s.message_budget, 500, 5000, "{d:.0}", 1);
    p.note(i18n.tr("Menos memória custa um pouco de rede e CPU: o que saiu é buscado de novo ao voltar para a tela, e GIFs grandes pulam quadros.", "Less memory costs a little network and CPU: what left is fetched again when it comes back on screen, and big GIFs skip frames."));
}

/// O nome de um renderizador do SDL como as pessoas conhecem.
fn rendererLabel(name: []const u8) []const u8 {
    const known = [_]struct { id: []const u8, pt: []const u8, en: []const u8 }{
        .{ .id = "opengl", .pt = "OpenGL", .en = "OpenGL" },
        .{ .id = "opengles2", .pt = "OpenGL ES 2", .en = "OpenGL ES 2" },
        .{ .id = "vulkan", .pt = "Vulkan", .en = "Vulkan" },
        .{ .id = "direct3d", .pt = "Direct3D 9", .en = "Direct3D 9" },
        .{ .id = "direct3d11", .pt = "Direct3D 11", .en = "Direct3D 11" },
        .{ .id = "direct3d12", .pt = "Direct3D 12", .en = "Direct3D 12" },
        .{ .id = "metal", .pt = "Metal", .en = "Metal" },
        .{ .id = "gpu", .pt = "SDL GPU", .en = "SDL GPU" },
        .{ .id = "software", .pt = "Software (lento, sem placa de vídeo)", .en = "Software (slow, no graphics card)" },
    };
    for (known) |k| if (std.mem.eql(u8, name, k.id)) return i18n.tr(k.pt, k.en);
    return name;
}

/// Configurações → Desempenho: o renderizador (o automático ou um dos que o SDL tem
/// neste computador). Vale no próximo início.
fn rendererSection(p: *Page) void {
    const s = &p.ctx.st.settings;
    p.divider();
    p.heading(i18n.tr("Renderizador", "Renderer"));
    var names: [16][]const u8 = undefined;
    var labels: [16][]const u8 = undefined;
    names[0] = "";
    labels[0] = i18n.tr("Automático", "Automatic");
    var n: usize = 1;
    const count: usize = @intCast(@max(c.SDL_GetNumRenderDrivers(), 0));
    for (0..count) |i| {
        if (n == names.len) break;
        const raw = c.SDL_GetRenderDriver(@intCast(i)) orelse continue;
        names[n] = std.mem.span(raw);
        labels[n] = rendererLabel(names[n]);
        n += 1;
    }
    // Um nome que o SDL daqui não tem (settings.kdl de outro computador, editado à
    // mão) não marca nenhum: assim clicar em Automático limpa o nome salvo.
    var cur: u8 = if (s.renderer.len == 0) 0 else std.math.maxInt(u8);
    for (names[1..n], 1..) |nm, i| if (std.mem.eql(u8, nm, s.renderer.slice())) {
        cur = @intCast(i);
    };
    var sel = cur;
    p.radio(labels[0..n], &.{}, &sel);
    if (sel != cur) s.renderer.set(names[sel]);
    if (cur == std.math.maxInt(u8)) {
        var ub: [200]u8 = undefined;
        p.note(i18n.fmt(&ub, "O renderizador salvo, \"{s}\", não existe neste computador: está no automático.", "The saved renderer, \"{s}\", doesn't exist on this computer: the automatic one is in use.", .{s.renderer.slice()}));
        qa.mark(.{ .x = p.x, .y = p.y - 20, .w = 10, .h = 10 }, "renderer-unlisted", .{});
    }
    const win = @import("../platform/window.zig");
    const active = std.mem.sliceTo(&win.active_renderer, 0);
    var buf: [400]u8 = undefined;
    p.note(i18n.fmt(&buf, "Em uso agora: {s}. A troca vale na próxima vez que o larperCord abrir.", "In use now: {s}. A change applies the next time larperCord opens.", .{rendererLabel(active)}));
    qa.mark(.{ .x = p.x, .y = p.y - 20, .w = 10, .h = 10 }, "renderer-active:{s}", .{active});
    if (win.renderer_fallback) qa.mark(.{ .x = p.x, .y = p.y, .w = 10, .h = 10 }, "renderer-fallback", .{});
    if (win.renderer_fallback) p.note(i18n.tr("O renderizador escolhido não abriu neste computador, então ficou o automático.", "The chosen renderer didn't open on this computer, so the automatic one is in use."));
    // A variável vale mais que a escolha daqui (platform/window.zig): sem avisar,
    // trocar aqui pareceria não funcionar.
    if (c.SDL_getenv("LARPER_RENDERER") != null) {
        p.note(i18n.tr("A variável LARPER_RENDERER está definida e vale mais que esta escolha.", "The LARPER_RENDERER variable is set and wins over this choice."));
        qa.mark(.{ .x = p.x, .y = p.y - 20, .w = 10, .h = 10 }, "renderer-env", .{});
    }
}

fn textSection(p: *Page) void {
    const s = &p.ctx.st.settings;
    const defaults: @TypeOf(s.*) = .{};
    p.divider();
    p.heading(i18n.tr("Texto", "Text"));
    p.slider(i18n.tr("Peso do texto", "Text weight"), &s.text_weight, 1, 1.6, "{d:.2}", 1);
    p.note(i18n.tr("Como as letras encaixam nos pixels. Natural mantém o desenho da fonte. As outras opções deixam o traço mais duro, e o texto pode ficar mais largo.", "How letters fit the pixel grid. Natural keeps the font's design. The others make strokes harder, and text may get wider."));
    const modes = [_][]const u8{ i18n.tr("Natural", "Natural"), i18n.tr("Hastes alinhadas", "Aligned stems"), i18n.tr("Encaixe total", "Full fit") };
    p.segmented(&modes, &s.text_hinting);
    if (s.text_weight != defaults.text_weight or s.text_hinting != defaults.text_hinting) {
        if (p.buttonSoft(i18n.tr("Voltar ao padrão", "Reset to default"))) {
            s.text_weight = defaults.text_weight;
            s.text_hinting = defaults.text_hinting;
        }
    }
    const missing = @import("fonts.zig").missingLetters();
    if (missing.len > 0) {
        const plain_letters = @import("../core/plain_letters.zig");
        var names: [240]u8 = undefined;
        var n: usize = 0;
        var seen: [8]?*const plain_letters.Script = @splat(null);
        var shown: usize = 0;
        for (missing) |cp| {
            // A escrita ganhou uma fonte reserva e falta só esta letra nela: não é uma escrita
            // sem fonte.
            if (p.ctx.fonts.scriptHasFont(cp)) continue;
            const sc = plain_letters.scriptOf(cp);
            if (sc) |x| {
                if (std.mem.indexOfScalar(?*const plain_letters.Script, seen[0..shown], x) != null) continue;
            }
            if (shown == seen.len) break;
            seen[shown] = sc;
            shown += 1;
            const piece = if (sc) |x| std.fmt.bufPrint(names[n..], "{s}{s}", .{ if (n > 0) ", " else "", i18n.tr(x.pt, x.en) }) else std.fmt.bufPrint(names[n..], "{s}U+{X:0>4}", .{ if (n > 0) ", " else "", cp });
            n += (piece catch break).len;
        }
        var buf: [320]u8 = undefined;
        if (n > 0) p.note(i18n.fmt(&buf, "Ainda sem fonte neste app, e por isso aparecem como ?: {s}.", "No font in this app yet, so these show as ?: {s}.", .{names[0..n]}));
    }
}

fn debugSection(p: *Page) void {
    const debug_log = @import("../platform/debug_log.zig");
    const ctx = p.ctx;
    p.divider();
    p.heading(i18n.tr("Depuração", "Debugging"));
    p.toggle(i18n.tr("Salvar registro de depuração", "Save debug log"), i18n.tr("Para relatar um problema: ligue, faça o problema acontecer e mande o arquivo. Fica ligado até você desligar ou fechar o app.", "To report a problem: turn it on, make the problem happen and send the file. Stays on until you turn it off or close the app."), &debug_log.ui_on);
    if (debug_log.path()) |path| {
        if (p.buttonSoft(i18n.tr("Abrir a pasta do registro", "Open the log folder")) and !qa.on()) debug_log.openFolder();
        if (p.buttonSoft(i18n.tr("Copiar o caminho do arquivo", "Copy the file path"))) {
            if (ctx.st.gpa.dupe(u8, path)) |owned| ctx.act(.{ .copy = owned }) else |_| {}
        }
    }
    p.note(i18n.tr("O token nunca entra no arquivo. Ele traz IDs de canais e servidores, nomes de arquivos de mídia e dados da chamada, então dê uma olhada antes de mandar.", "Your token never goes in the file. It has channel and server IDs, media file names and call data, so take a look before you send it."));
    // O Inspetor (src/inspect/): ver os elementos, a rede, o gateway e o log com o app aberto.
    var ib: [96]u8 = undefined;
    var kb: [32]u8 = undefined;
    if (p.buttonSoft(i18n.fmt(&ib, "Abrir o Inspetor ({s})", "Open the Inspector ({s})", .{teclas.first(&ctx.st.teclas, .inspetor, &kb)}))) {
        ctx.act(.close_settings);
        @import("../inspect/ui.zig").open();
    }
    p.note(i18n.tr("Ferramentas de desenvolvedor: clicar num elemento e ver de que linha do tema ele vem, o que saiu e chegou da rede e do gateway (sem o token), o log e o custo de cada quadro. Fica só na memória.", "Developer tools: click an element to see which theme line it comes from, what went to and came from the network and the gateway (without your token), the log and the cost of each frame. Stays in memory only."));
    challengeCounts(p);
}

/// A pergunta do "Apagar todos os dados" está aberta, e o último quadro em que a página
/// apareceu (saiu dela ou fechou as configurações: a pergunta volta fechada).
var wipe_confirm = false;
var wipe_frame: c_int = -10;

/// "Apagar todos os dados" (platform/apagar.zig): o mesmo que o --purge dos instaladores,
/// sem desinstalar. O botão pergunta antes; confirmar apaga e fecha o app.
fn dataSection(p: *Page) void {
    if (sys.web) return;
    const apagar = @import("../platform/apagar.zig");
    const ctx = p.ctx;
    const frame = c.ImGui_GetFrameCount();
    if (frame - wipe_frame > 1) wipe_confirm = false;
    wipe_frame = frame;
    p.divider();
    p.heading(i18n.tr("Dados neste computador", "Data on this computer"));
    var ps: apagar.Pastas = .{};
    apagar.pastas(&ps);
    var shown: [2][520]u8 = undefined;
    var buf: [1300]u8 = undefined;
    p.note(i18n.fmt(&buf, "O larperCord guarda tudo em {s} e {s}.", "larperCord keeps everything in {s} and {s}.", .{ shownPath(&shown[0], ps.get(0)), shownPath(&shown[1], ps.get(1)) }));
    if (!wipe_confirm) {
        if (p.button(i18n.tr("Apagar todos os dados…", "Delete all data…"), true)) wipe_confirm = true;
        return;
    }
    const y0 = p.y;
    p.note(i18n.tr(
        "Isto apaga deste computador as configurações, os seus temas, mascotes, sons e plugins, os rascunhos e as mensagens salvas, o cache das conversas, o FFmpeg baixado, os registros de depuração e as contas salvas, junto com os tokens guardados no chaveiro. Não dá para desfazer. A sua conta do Discord não muda, e o programa continua instalado.",
        "This deletes from this computer your settings, your themes, mascots, sounds and plugins, drafts and saved messages, the conversation cache, the downloaded FFmpeg, the debug logs and the saved accounts, along with the tokens kept in the keyring. It can't be undone. Your Discord account doesn't change, and the program stays installed.",
    ));
    p.note(i18n.tr("O larperCord fecha logo em seguida.", "larperCord closes right after."));
    qa.mark(.{ .x = p.x, .y = y0, .w = 10, .h = 10 }, "wipe-confirm", .{});
    // Cancelar vem primeiro e sem a cor de perigo.
    if (p.buttonSoft(i18n.tr("Cancelar", "Cancel"))) wipe_confirm = false;
    p.sameLine();
    if (p.button(i18n.tr("Apagar tudo e fechar", "Delete everything and close"), true)) {
        wipe_confirm = false;
        ctx.act(.wipe_data);
    }
}

/// O caminho como o sistema mostra (barras invertidas no Windows).
fn shownPath(buf: *[520]u8, p: ?[:0]const u8) []const u8 {
    const path = p orelse return "?";
    const n = @min(path.len, buf.len);
    @memcpy(buf[0..n], path[0..n]);
    if (sys.windows) {
        for (buf[0..n]) |*ch| {
            if (ch.* == '/') ch.* = '\\';
        }
    }
    return buf[0..n];
}

/// Quantas vezes o Discord desafiou a conta desde que o app abriu (net/challenge.zig).
fn challengeCounts(p: *Page) void {
    const challenge = @import("../net/challenge.zig");
    const ctx = p.ctx;
    p.heading(i18n.tr("Desafios do Discord", "Discord challenges"));
    p.note(i18n.tr("Desde que o app abriu. Cada um também vai para o registro, quando ele está ligado.", "Since the app opened. Each one also goes in the log when it's on."));
    const rows = [_]struct { k: challenge.Kind, pt: []const u8, en: []const u8 }{
        .{ .k = .captcha, .pt = "Pedidos de captcha", .en = "Captcha requests" },
        .{ .k = .verification, .pt = "Pedidos de verificação", .en = "Verification requests" },
        .{ .k = .unauthorized, .pt = "Sessão recusada (401)", .en = "Session rejected (401)" },
    };
    const w_row = @min(p.w, 560);
    for (rows) |row| {
        const n = challenge.count(row.k);
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = w_row, .h = 30 };
        p.markText(r);
        qa.mark(r, "challenge:{s}:{d}", .{ @tagName(row.k), n });
        d.text(p.dl, p.font(.medium), 15, r.x, r.y + 5, ctx.col(.text), i18n.tr(row.pt, row.en));
        var nb: [12]u8 = undefined;
        const txt = std.fmt.bufPrint(&nb, "{d}", .{n}) catch "?";
        const tw = d.width(p.font(.semibold), 15, txt);
        d.text(p.dl, p.font(.semibold), 15, r.right() - tw, r.y + 5, if (n > 0) ctx.col(.text) else ctx.col(.faint), txt);
        d.line(p.dl, r.x, r.bottom(), r.right(), r.bottom(), ctx.col(.border), 1);
        p.y += 36;
    }
}

/// O último clique no mascote do "Sobre" e qual reação ele ganhou.
var about_react_ms: i64 = -1;
var about_variant: u8 = 0;

/// Quantos cliques o mascote do "Sobre" já ganhou (o QA confere a reação).
pub fn aboutClicks() u8 {
    return about_variant;
}

fn about(p: *Page) void {
    const ctx = p.ctx;
    p.title(i18n.tr("Sobre", "About"));
    // O mascote ao lado do nome: clicar nele faz ele reagir (cada clique, uma reação).
    const ms: f32 = 96;
    // (A busca lendo a página fora da tela não acorda o mascote.)
    if (!coleta.ativa) {
        const mr: d.Rect = .{ .x = p.x, .y = p.y - 8, .w = ms, .h = ms * 0.92 };
        const hb = d.hit(ctx, p.id(), mr);
        qa.mark(mr, "about-mascot", .{});
        if (hb.clicked) {
            about_react_ms = ctx.now_ms;
            about_variant +%= 1;
        }
        const react_t: f32 = if (about_react_ms >= 0) @as(f32, @floatFromInt(ctx.now_ms - about_react_ms)) / 1000.0 else -1;
        if (react_t >= 0 and react_t < mascote.reaction_seconds) anim.active = true;
        const idle_t = mascote.pace(ctx.now_ms, mascote.age(.about, ctx.now_ms), 6, ctx.st.window_focused);
        mascote.idle(.of(ctx.st.settings.mascot), p.dl, mr.x + ms / 2, mr.y + ms * 0.5, ms, idle_t, ctx.col(.bg).luma() > 0.5, react_t, about_variant);
        d.text(p.dl, p.font(.bold), 28, p.x + ms + 14, p.y + 22, ctx.col(.accent), "larperCord");
    }
    p.y += ms;
    p.note(i18n.tr("Cliente de Discord nativo: Zig + SDL3 + Dear ImGui + FreeType.", "Native Discord client: Zig + SDL3 + Dear ImGui + FreeType."));
    p.note(i18n.tr("Temas em KDL que reorganizam a interface inteira, recarregados ao salvar.", "KDL themes that rearrange the whole interface, reloaded on save."));
    // Em russo a frase passa de 150 bytes, em japonês de 100.
    var about_buf: [256]u8 = undefined;
    p.note(i18n.fmt(&about_buf, "Versão {s} · voz com E2EE (DAVE), mixer por pessoa e Opus 48 kHz.", "Version {s} · voice with E2EE (DAVE), per-person mixer and Opus 48 kHz.", .{@import("build_options").version}));
    p.note(i18n.tr("Cliente não oficial: usar contas de usuário fora do app oficial vai contra os termos do Discord.", "Unofficial client: using user accounts outside the official app is against Discord's terms."));
    p.divider();
    p.heading(i18n.tr("Feito com", "Built with"));
    // O build do Windows não tem fontconfig e usa as fontes do sistema (ui/fonts.zig).
    const fonts_line = if (sys.windows) i18n.tr("Segoe UI, Consolas, Segoe UI Emoji (fontes do Windows)", "Segoe UI, Consolas, Segoe UI Emoji (Windows fonts)") else "Inter, JetBrains Mono, Noto Color Emoji";
    for ([_][]const u8{ "Zig 0.17", "SDL 3.4", "Dear ImGui 1.93 (dear_bindings)", if (sys.windows) "FreeType" else "FreeType + fontconfig", "GNU FriBidi", "libcurl + zlib", "stb_image", "dr_mp3 + dr_wav", "Lua 5.4 (plugins)", fonts_line }) |t| p.note(t);
}
