//! O que as configurações do servidor mostram do servidor inteiro e o Store não guarda
//! (core/servidor_geral.zig): ele vem do GET /guilds/{id} ao abrir a tela, e o
//! formulário compara com ele. O que muda sai junto na barra "Salvar alterações".
//!
//! Visão geral (com "Gerenciar servidor"): notificações padrão, o canal de mensagens do
//! sistema e o que ele manda (boas-vindas, figurinha de resposta, impulsos, dicas), o
//! canal inativo com o prazo e a barra de progresso do impulso.
//!
//! Aqui ficam também os seletores de canal e as fichas que as outras abas novas usam.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const invites = @import("invites.zig");
const dropdown = @import("dropdown.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const geral = sv.geral;
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const Id = types.Id;

const bit = sv.bit;

// --- Estado ------------------------------------------------------------------------------

var guild_de: Id = 0;
var base: geral.Config = .{};
var edit: geral.Config = .{};
var carregado = false;
var falhou = false;
var cfg_req: u32 = 0;
var salvar_req: u32 = 0;
var falha: ?ui.Falha = null;
/// O pedido de um clique (2FA, alertas, pausas, recursos), um por vez, e o que ele era.
var acao_req: u32 = 0;
var acao: Acao = .nada;
var acao_falha: ?ui.Falha = null;

const Acao = enum {
    nada,
};

pub fn limpar() void {
    guild_de = 0;
    base = .{};
    edit = .{};
    carregado = false;
    falhou = false;
    cfg_req = 0;
    salvar_req = 0;
    falha = null;
    acao_req = 0;
    acao = .nada;
    acao_falha = null;
}

/// Pede o servidor inteiro (ao abrir a tela; de novo ao entrar numa aba que mostra
/// algo dele, se não há mudança por salvar).
pub fn carregar(ctx: *d.Ctx) void {
    if (guild_de != ui.guild) {
        limpar();
        guild_de = ui.guild;
    } else if (mudou() or cfg_req != 0) return;
    cfg_req = ui.novoReq();
    falhou = false;
    ctx.act(.{ .servidor = .{ .config = .{ .req = cfg_req, .guild = ui.guild } } });
}

/// O servidor como veio (null = ainda não, ou é de outro servidor).
pub fn config() ?*const geral.Config {
    if (!carregado or guild_de != ui.guild) return null;
    return &base;
}

pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .config => |x| {
            if (x.req != cfg_req) return true;
            cfg_req = 0;
            if (!x.ok) {
                falhou = !carregado;
                return true;
            }
            base = x.cfg;
            edit = x.cfg;
            carregado = true;
            falhou = false;
            return true;
        },
        else => return false,
    }
}

fn mudou() bool {
    return !geral.diferenca(base, edit).vazia();
}

/// Uma resposta de mudança (true = era nossa).
pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0) return false;
    if (f.req == salvar_req) {
        salvar_req = 0;
        if (f.ok) {
            falha = null;
            base = edit;
            st.showToast(now_ms, false, "servidor salvo", "server saved", .{});
            recarregar = true;
        } else falha = ui.Falha.de(f);
        return true;
    }
    if (f.req == acao_req) {
        acao_req = 0;
        if (f.ok) {
            acao_falha = null;
            recarregar = true;
            st.showToast(now_ms, false, "feito", "done", .{});
        } else {
            acao_falha = ui.Falha.de(f);
            const er = sv.erro(f.status, f.code);
            st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(er.pt, er.en)});
        }
        return true;
    }
    return false;
}

/// Depois de uma mudança que deu certo, o servidor vem de novo do Discord.
var recarregar = false;

// --- Peças que as outras abas usam -----------------------------------------------------------

pub const Tipos = enum { texto, voz, texto_forum, qualquer };

fn serve(kind: types.ChannelKind, t: Tipos) bool {
    return switch (t) {
        .texto => kind == .text,
        .voz => kind == .voice,
        .texto_forum => kind == .text or kind == .forum,
        .qualquer => kind != .category,
    };
}

pub fn nomeCanal(ctx: *d.Ctx, buf: []u8, id: Id) []const u8 {
    if (id == geral.criar_canal) return i18n.tr("Criar um para mim", "Create one for me");
    const cs = ctx.store.channel(id) orelse return i18n.tr("(canal sem acesso)", "(channel without access)");
    return std.fmt.bufPrint(buf, "{s}{s}", .{ if (cs.info.kind == .voice) "🔊 " else "#", d.utf8Prefix(cs.info.name, 60) }) catch cs.info.name;
}

/// Um seletor de canal do servidor aberto: o botão com o escolhido e a lista. `nenhum`:
/// o texto da opção "nenhum" (0), ou null sem ela; `criar`: a opção "Criar um para mim".
/// Devolve o canal escolhido (0 = nenhum) no clique.
pub fn seletorCanal(p: *ui.Pg, key: *const u8, hit: usize, mark: []const u8, atual: Id, tipos: Tipos, nenhum: ?[]const u8, criar: bool, on: bool) ?Id {
    const ctx = p.ctx;
    var nb: [90]u8 = undefined;
    const lbl = if (atual != 0) nomeCanal(ctx, &nb, atual) else nenhum orelse i18n.tr("Escolher canal…", "Pick a channel…");
    const ar: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(340, p.w), .h = 34 };
    p.y += 44;
    qa.mark(ar, "{s}", .{mark});
    if (p.visivel(ar.h) and ui.botaoEm(ctx, p.dl, hit, ar, lbl, .suave, on)) dropdown.toggle(@intFromPtr(key));
    var ids: [256]Id = undefined;
    var n: usize = 0;
    if (nenhum != null) {
        ids[n] = 0;
        n += 1;
    }
    if (criar) {
        ids[n] = geral.criar_canal;
        n += 1;
    }
    for (ctx.store.channelsOf(ui.guild)) |id| if (ctx.store.channel(id)) |cs| if (serve(cs.info.kind, tipos) and n < ids.len) {
        ids[n] = id;
        n += 1;
    };
    var escolhido: ?Id = null;
    if (dropdown.begin(ctx, @intFromPtr(key), ar, @max(ar.w, 260), @as(f32, @floatFromInt(@max(n, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (ids[0..n]) |id| {
            const row = dd.row(30, id == atual);
            qa.mark(row.rect, "{s}:{d}", .{ mark, id });
            var cb: [90]u8 = undefined;
            const t = if (id == 0) nenhum.? else nomeCanal(ctx, &cb, id);
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), if (id == 0) ctx.col(.muted) else ctx.col(.text), t, row.rect.w - 16);
            if (row.hit.clicked) {
                escolhido = id;
                dropdown.close();
            }
        }
    }
    return escolhido;
}

/// Fichas numa linha (quebrando): devolve a clicada.
pub fn fichas(p: *ui.Pg, hit: usize, mark: []const u8, labels: []const []const u8, sel: ?usize, on: bool) ?usize {
    const ctx = p.ctx;
    var x = p.x;
    var clicada: ?usize = null;
    for (labels, 0..) |t, i| {
        const cw = d.width(ctx.ui.get(.medium), 12.5, t) + 22;
        if (x + cw > p.x + p.w and x > p.x) {
            x = p.x;
            p.y += 34;
        }
        const r: d.Rect = .{ .x = x, .y = p.y, .w = cw, .h = 28 };
        qa.mark(r, "{s}:{d}", .{ mark, i });
        if (p.visivel(r.h)) {
            if (!on) c.ImGui_BeginDisabled(true);
            if (invites.chip(ctx, p.dl, hit + i, r, t, sel != null and sel.? == i) and on) clicada = i;
            if (!on) c.ImGui_EndDisabled();
        }
        x += cw + 6;
    }
    p.y += 40;
    return clicada;
}

/// Uma opção de uma lista de escolha única (verificação, filtro): título, descrição e
/// a bolinha. Devolve true no clique.
pub fn opcao(p: *ui.Pg, hit: usize, mark: []const u8, titulo: []const u8, desc: []const u8, marcada: bool, on: bool) bool {
    const ctx = p.ctx;
    const desc_w = p.w - 56;
    const desc_h = if (desc.len > 0) inbox.wrapText(null, p.font(.regular), 13, 0, 0, desc_w, desc, 3, ctx.col(.muted)) else 0;
    const h: f32 = 22 + @round(desc_h) + 16;
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
    p.y += h + 6;
    if (!p.visivel(h)) return false;
    const hb = d.hit(ctx, hit, r);
    qa.mark(r, "{s}", .{mark});
    const fade: f32 = if (on) 1 else 0.45;
    d.rect(p.dl, r, (if (marcada) ctx.col(.selected) else if (hb.hovered and on) ctx.col(.hover) else ctx.col(.rail).alpha(0.45)).alpha(fade), ctx.th.radius);
    const cx = r.x + 20;
    const cy = r.y + 18;
    c.ImDrawList_AddCircleEx(p.dl, d.v(cx, cy), 8, (if (marcada) ctx.col(.accent) else ctx.col(.muted)).alpha(fade).u(), 0, 2, 0);
    if (marcada) d.circle(p.dl, cx, cy, 4, ctx.col(.accent).alpha(fade));
    _ = d.textClipped(p.dl, p.font(.semibold), 14.5, r.x + 40, r.y + 9, ctx.col(.text).alpha(fade), titulo, desc_w);
    if (desc.len > 0) _ = inbox.wrapText(p.dl, p.font(.regular), 13, r.x + 40, r.y + 31, desc_w, desc, 3, ctx.col(.muted).alpha(fade));
    return on and hb.clicked;
}

/// "Carregando" ou "não deu" (com tentar de novo) enquanto o servidor não veio.
/// Devolve true quando dá para desenhar a página.
pub fn esperaConfig(p: *ui.Pg) bool {
    if (config() != null) return true;
    if (falhou) {
        p.nota(i18n.tr("Não consegui ler as configurações do servidor.", "Couldn't load the server settings."));
        if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, cfg_req == 0)) carregar(p.ctx);
    } else {
        w.typingDots(p.dl, p.x + 20, p.y + 10, p.ctx.col(.muted), p.ctx.now_ms);
        p.y += 30;
    }
    return false;
}

// --- A página com a barra de salvar ------------------------------------------------------------

/// Uma página que mexe no formulário do servidor: rola e, com mudança, mostra a barra.
pub fn pagina(ctx: *d.Ctx, dl: *c.ImDrawList, content: d.Rect, area: d.Rect, f: *const fn (p: *ui.Pg) void) void {
    if (guild_de != ui.guild and cfg_req == 0) carregar(ctx);
    if (recarregar and salvar_req == 0 and acao_req == 0 and cfg_req == 0) {
        recarregar = false;
        cfg_req = ui.novoReq();
        ctx.act(.{ .servidor = .{ .config = .{ .req = cfg_req, .guild = ui.guild } } });
    }
    const pendente = carregado and (mudou() or salvar_req != 0);
    const barra_h: f32 = if (pendente) 64 else 0;
    const page: d.Rect = .{ .x = area.x, .y = area.y, .w = area.w, .h = area.h - barra_h };
    c.ImGui_SetCursorScreenPos(d.v(content.x, page.y));
    _ = c.ImGui_BeginChild("##sv-pagina", d.v(content.w, page.h), 0, c.ImGuiWindowFlags_NoBackground);
    const cdl = c.ImGui_GetWindowDrawList();
    const o = c.ImGui_GetCursorScreenPos();
    ctx.dl = cdl;
    var p: ui.Pg = .{ .ctx = ctx, .dl = cdl, .x = page.x, .y = o.y, .w = page.w, .top = page.y, .bottom = page.bottom() };
    f(&p);
    c.ImGui_SetCursorScreenPos(d.v(content.x, p.y + 60));
    c.ImGui_Dummy(d.v(1, 1));
    c.ImGui_EndChild();
    ctx.dl = dl;
    if (!pendente) return;
    const br: d.Rect = .{ .x = area.x - 10, .y = area.bottom() - barra_h + 6, .w = area.w + 20, .h = 52 };
    const problema = geral.validar(edit);
    switch (ui.barraSalvar(ctx, dl, br, salvar_req != 0, falha, problema == null)) {
        .nada => {},
        .desfazer => {
            edit = base;
            falha = null;
        },
        .salvar => {
            const e = geral.diferenca(base, edit);
            if (e.vazia()) return;
            falha = null;
            salvar_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .salvar_config = .{ .req = salvar_req, .guild = ui.guild, .e = e } } });
        },
    }
}

fn problemaLinha(p: *ui.Pg) void {
    const pr = geral.validar(edit) orelse return;
    const tx = pr.texto();
    const h = inbox.wrapText(p.dl, p.font(.medium), 13.5, p.x, p.y, p.w, i18n.tr(tx.pt, tx.en), 3, p.ctx.col(.danger));
    qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = h }, "sv-config-problema", .{});
    p.y += h + 10;
}

// --- Visão geral: o resto ---------------------------------------------------------------------

var afk_key: u8 = 0;
var sistema_key: u8 = 0;

/// O que vem depois do nome e do ícone na Visão geral.
pub fn secaoVisao(p: *ui.Pg) void {
    p.divisoria();
    if (!esperaConfig(p)) return;
    problemaLinha(p);
    // Canal inativo.
    p.cabecalho(i18n.tr("Canal inativo", "Inactive Channel"));
    if (seletorCanal(p, &afk_key, 0x4100, "sv-afk-canal", edit.afk, .voz, i18n.tr("Sem canal inativo", "No Inactive Channel"), false, salvar_req == 0)) |id| edit.afk = id;
    p.cabecalho(i18n.tr("Tempo até ficar inativo", "Inactive Timeout"));
    var lb: [geral.afk_prazos.len][]const u8 = undefined;
    var bufs: [geral.afk_prazos.len][24]u8 = undefined;
    var sel: ?usize = null;
    for (geral.afk_prazos, 0..) |s, i| {
        lb[i] = if (s < 3600) i18n.fmt(&bufs[i], "{d} min", "{d} min", .{s / 60}) else i18n.tr("1 hora", "1 hour");
        if (s == edit.afk_s) sel = i;
    }
    if (fichas(p, 0x4108, "sv-afk-prazo", &lb, sel, salvar_req == 0)) |i| edit.afk_s = geral.afk_prazos[i];
    p.nota(i18n.tr("Quem fica parado numa call por mais que isso vai para o canal inativo e fica mudo.", "Members idle in a voice channel for longer than this get moved to the inactive channel and muted."));
    p.divisoria();

    // Mensagens do sistema.
    p.cabecalho(i18n.tr("Canal de mensagens do sistema", "System Messages Channel"));
    if (seletorCanal(p, &sistema_key, 0x4101, "sv-sistema-canal", edit.sistema, .texto, i18n.tr("Sem mensagens do sistema", "No System Messages"), false, salvar_req == 0)) |id| edit.sistema = id;
    p.nota(i18n.tr("O canal onde o Discord manda os avisos do servidor.", "The channel where Discord posts server notices."));
    const on = salvar_req == 0 and edit.sistema != 0;
    const avisos = [_]struct { bit: u32, pt: []const u8, en: []const u8 }{
        .{ .bit = geral.sem_entradas, .pt = "Mandar uma mensagem de boas-vindas aleatória quando alguém entra.", .en = "Send a random welcome message when someone joins this server." },
        .{ .bit = geral.sem_figurinha_resposta, .pt = "Sugerir responder às boas-vindas com uma figurinha.", .en = "Prompt members to reply to welcome messages with a sticker." },
        .{ .bit = geral.sem_impulsos, .pt = "Mandar uma mensagem quando alguém impulsiona o servidor.", .en = "Send a message when someone boosts this server." },
        .{ .bit = geral.sem_dicas, .pt = "Mandar dicas para configurar o servidor.", .en = "Send helpful tips for server setup." },
    };
    for (avisos) |a| {
        var v = geral.mandaMensagem(edit.sistema_flags, a.bit);
        if (p.interruptor(i18n.tr(a.pt, a.en), "", &v, on)) edit.sistema_flags = geral.comMensagem(edit.sistema_flags, a.bit, v);
    }
    p.divisoria();

    // Notificações padrão.
    p.cabecalho(i18n.tr("Notificações padrão", "Default Notification Settings"));
    p.nota(i18n.tr("O que quem não mudou as próprias notificações recebe. Num servidor grande, só menções evita barulho.", "What members who haven't changed their own notification settings get. In a large server, only mentions keeps the noise down."));
    if (opcao(p, 0x4110, "sv-notif:todas", i18n.tr("Todas as mensagens", "All Messages"), "", edit.notificacoes == 0, salvar_req == 0)) edit.notificacoes = 0;
    if (opcao(p, 0x4111, "sv-notif:mencoes", i18n.tr("Só @menções", "Only @mentions"), "", edit.notificacoes == 1, salvar_req == 0)) edit.notificacoes = 1;
    p.divisoria();

    // A barra do impulso.
    _ = p.interruptor(i18n.tr("Mostrar a barra de progresso do impulso", "Show Boost Progress Bar"), i18n.tr("Uma barra no topo da lista de canais com quanto falta para o próximo nível.", "A bar at the top of the channel list showing how close the server is to the next level."), &edit.barra_impulso, salvar_req == 0);
}
