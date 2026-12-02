//! As abas da Comunidade nas configurações do servidor (core/comunidade.zig e
//! core/servidor_geral.zig), todas com "Gerenciar servidor":
//!
//!  - Comunidade: fora dela, o que falta para ligar (verificação ao menos "Baixo", o
//!    filtro de conteúdo para todo mundo, os canais de regras e de novidades, que o
//!    Discord pode criar) e "Ligar a Comunidade" (com Administrador); dentro, os dois
//!    canais (na barra de salvar da Visão geral) e "Desligar a Comunidade".
//!  - Tela de boas-vindas e regras (só na Comunidade): a tela com descrição e até 5
//!    canais (com descrição e emoji) e a triagem de regras (até 16), cada uma com o seu
//!    "Salvar".
//!  - Boas-vindas com perguntas (só na Comunidade, e com "Gerenciar cargos", que o PUT
//!    pede): ligar, os canais padrão (contando em quantos o @everyone escreve) e as
//!    perguntas, cada opção dando cargos e canais.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const geral = sv.geral;
const com = sv.comunidade;
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const gui = @import("servidor_geral.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const bit = sv.bit;

// --- Estado ------------------------------------------------------------------------------

var guild_de: Id = 0;
// Ligar a Comunidade.
var nova: geral.Comunidade = .{};
var nova_de: Id = 0;
var desligar_confirma = false;
var regras_key: u8 = 0;
var novidades_key: u8 = 0;

// A tela de boas-vindas.
var tela: com.Tela = .{};
var tela_req: u32 = 0;
var tela_ok = false;
var tela_falhou = false;
var tela_salvar: u32 = 0;
var tela_falha: ?ui.Falha = null;
var tela_canal_keys: [com.max_canais_tela]u8 = @splat(0);

// A triagem de regras.
var triagem: com.Triagem = .{};
var triagem_ligada = false;
var regras_bufs: std.ArrayList([com.max_regra * 4 + 1]u8) = .empty;
var triagem_desc: [com.max_desc_triagem * 4 + 1]u8 = @splat(0);
var triagem_req: u32 = 0;
var triagem_ok = false;
var triagem_falhou = false;
var triagem_salvar: u32 = 0;
var triagem_falha: ?ui.Falha = null;

// As boas-vindas com perguntas.
var ob: com.Onboarding = .{};
var ob_req: u32 = 0;
var ob_ok = false;
var ob_falhou = false;
var ob_salvar: u32 = 0;
var ob_falha: ?ui.Falha = null;
var ob_seq: u64 = 0;
/// A lista aberta numa opção: de cargos ou de canais, de qual pergunta e opção.
var dd_tipo: enum { nada, cargo, canal } = .nada;
var dd_p: usize = 0;
var dd_o: usize = 0;
var dd_key: u8 = 0;

pub fn limpar() void {
    guild_de = 0;
    nova = .{};
    nova_de = 0;
    desligar_confirma = false;
    tela = .{};
    tela_req = 0;
    tela_ok = false;
    tela_falhou = false;
    tela_salvar = 0;
    tela_falha = null;
    triagem.deinit(ca);
    triagem = .{};
    triagem_ligada = false;
    regras_bufs.clearAndFree(ca);
    @memset(&triagem_desc, 0);
    triagem_req = 0;
    triagem_ok = false;
    triagem_falhou = false;
    triagem_salvar = 0;
    triagem_falha = null;
    ob.deinit(ca);
    ob = .{};
    ob_req = 0;
    ob_ok = false;
    ob_falhou = false;
    ob_salvar = 0;
    ob_falha = null;
    dd_tipo = .nada;
}

fn mesmoServidor() void {
    if (guild_de != ui.guild) {
        limpar();
        guild_de = ui.guild;
    }
}

pub fn carregarTela(ctx: *d.Ctx) void {
    mesmoServidor();
    tela_req = ui.novoReq();
    tela_falhou = false;
    ctx.act(.{ .servidor = .{ .tela = .{ .req = tela_req, .guild = ui.guild } } });
    triagem_req = ui.novoReq();
    triagem_falhou = false;
    const ligada = if (gui.config()) |cfg| cfg.tem(.triagem) else false;
    ctx.act(.{ .servidor = .{ .triagem = .{ .req = triagem_req, .guild = ui.guild, .ligada = ligada } } });
}

pub fn carregarOnboarding(ctx: *d.Ctx) void {
    mesmoServidor();
    ob_req = ui.novoReq();
    ob_falhou = false;
    ctx.act(.{ .servidor = .{ .onboarding = .{ .req = ob_req, .guild = ui.guild } } });
}

pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .tela => |x| {
            if (x.req != tela_req) return false;
            tela_req = 0;
            if (x.tela) |t| {
                tela = t.*;
                ca.destroy(t);
                // O `enabled` só vem para quem gerencia; o recurso diz também.
                if (gui.config()) |cfg| if (cfg.tem(.tela_boas_vindas)) {
                    tela.ligada = true;
                };
            }
            tela_ok = x.ok;
            tela_falhou = !x.ok;
            return true;
        },
        .triagem => |x| {
            if (x.req != triagem_req) return false;
            triagem_req = 0;
            triagem.deinit(ca);
            triagem = x.form;
            triagem_ok = x.ok;
            triagem_falhou = !x.ok;
            if (x.ok) {
                triagem_ligada = triagem.ligada;
                com.copia(&triagem_desc, triagem.descricao);
                regras_bufs.clearRetainingCapacity();
                for (triagem.regras) |r| {
                    var b: [com.max_regra * 4 + 1]u8 = undefined;
                    com.copia(&b, r);
                    regras_bufs.append(ca, b) catch {};
                }
            }
            return true;
        },
        .onboarding => |x| {
            if (x.req != ob_req) return false;
            ob_req = 0;
            if (x.ob) |o| {
                ob.deinit(ca);
                ob = o.*;
                ca.destroy(o);
            }
            ob_ok = x.ok;
            ob_falhou = !x.ok;
            dd_tipo = .nada;
            return true;
        },
        else => return false,
    }
}

pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0) return false;
    const qual: Qual = if (f.req == tela_salvar) .tela else if (f.req == triagem_salvar) .triagem else if (f.req == ob_salvar) .ob else return false;
    const falha_ptr = switch (qual) {
        .tela => &tela_falha,
        .triagem => &triagem_falha,
        .ob => &ob_falha,
    };
    switch (qual) {
        .tela => tela_salvar = 0,
        .triagem => triagem_salvar = 0,
        .ob => ob_salvar = 0,
    }
    if (!f.ok) {
        falha_ptr.* = ui.Falha.de(f);
        const er = sv.erro(f.status, f.code);
        st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(er.pt, er.en)});
        return true;
    }
    falha_ptr.* = null;
    st.showToast(now_ms, false, "salvo", "saved", .{});
    // O recurso que o `enabled` liga no Discord (o servidor só volta na próxima leitura).
    switch (qual) {
        .tela => gui.recursoLocal(.tela_boas_vindas, tela.ligada),
        .triagem => gui.recursoLocal(.triagem, triagem_ligada),
        .ob => gui.recursoLocal(.onboarding, ob.ligado),
    }
    // O que o Discord guardou volta para a tela (e o servidor, com os recursos novos).
    recarregar = qual;
    return true;
}

const Qual = enum { tela, triagem, ob };
var recarregar: ?Qual = null;

// --- Comunidade ----------------------------------------------------------------------------

fn admin(ctx: *d.Ctx) bool {
    const e = ui.euEm(ctx.store, ui.guild);
    return e.dono or e.perms & bit.administrator != 0;
}

pub fn paginaComunidade(p: *ui.Pg) void {
    const ctx = p.ctx;
    mesmoServidor();
    if (!gui.esperaConfig(p)) {
        p.titulo(i18n.tr("Comunidade", "Community"));
        return;
    }
    const cfg = gui.config().?;
    if (cfg.tem(.comunidade)) return visaoComunidade(p);
    if (nova_de != ui.guild) {
        nova = .{ .verificacao = @max(cfg.verificacao, 1), .regras = cfg.regras, .novidades = cfg.novidades };
        nova_de = ui.guild;
    }
    p.titulo(i18n.tr("Ligar a Comunidade", "Enable Community"));
    p.nota(i18n.tr("Um servidor da Comunidade ganha a tela de boas-vindas, a triagem de regras, as boas-vindas com perguntas, canais de anúncios e as análises. O Discord pede algumas coisas antes:", "A Community server gets the welcome screen, rules screening, onboarding questions, announcement channels and insights. Discord asks for a few things first:"));
    const on = !gui.ocupado();
    // Verificação.
    const fv = geral.falta(nova);
    marca(p, !fv.verificacao, i18n.tr("Verificação ao menos \"Baixo\" (e-mail verificado)", "Verification level at least \"Low\" (verified email)"));
    for (geral.niveis_verificacao[1..], 1..) |nv, i| {
        var mb: [32]u8 = undefined;
        if (gui.opcao(p, 0x4400 + i, std.fmt.bufPrint(&mb, "sv-com-verificacao:{d}", .{i}) catch "", i18n.tr(nv.t.pt, nv.t.en), "", nova.verificacao == i, on)) nova.verificacao = @intCast(i);
    }
    // Filtro.
    marca(p, true, i18n.tr("O filtro de mídia explícita vai valer para todo mundo", "The explicit media filter will scan everyone"));
    // Canais.
    marca(p, !fv.regras, i18n.tr("Um canal de regras", "A rules channel"));
    if (gui.seletorCanal(p, &regras_key, 0x4408, "sv-com-regras", nova.regras, .texto, null, true, on)) |id| nova.regras = id;
    marca(p, !fv.novidades, i18n.tr("Um canal para as novidades do Discord à moderação", "A channel for Discord's updates to moderators"));
    if (gui.seletorCanal(p, &novidades_key, 0x4409, "sv-com-novidades", nova.novidades, .texto, null, true, on)) |id| nova.novidades = id;
    p.nota(i18n.tr("\"Criar um para mim\": o Discord cria o canal, visível só para a moderação no caso das novidades.", "\"Create one for me\": Discord creates the channel (the updates one visible to moderators only)."));
    _ = p.interruptor(i18n.tr("Notificações padrão só com @menções (recomendado)", "Default notifications to only @mentions (recommended)"), "", &nova.so_mencoes, on);
    if (gui.falhaComunidade()) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    const pode = admin(ctx);
    if (!pode) p.nota(i18n.tr("Só quem é Administrador liga a Comunidade.", "Only an Administrator can enable Community."));
    if (p.botao(if (gui.ocupado()) i18n.tr("Ligando…", "Enabling…") else i18n.tr("Ligar a Comunidade", "Enable Community"), .primario, on and pode and geral.falta(nova).nada())) {
        nova.filtro = 2;
        gui.mandaComunidade(ctx, .{ .comunidade = .{ .req = ui.novoReq(), .guild = ui.guild, .c = nova } });
    }
}

/// Uma linha de requisito: o visto (feito) ou o círculo (falta).
fn marca(p: *ui.Pg, ok: bool, t: []const u8) void {
    const ctx = p.ctx;
    const cy = p.y + 9;
    if (ok) {
        d.line(p.dl, p.x + 2, cy, p.x + 6, cy + 4, ctx.col(.accent), 2);
        d.line(p.dl, p.x + 6, cy + 4, p.x + 13, cy - 4, ctx.col(.accent), 2);
    } else c.ImDrawList_AddCircleEx(p.dl, d.v(p.x + 8, cy), 6, ctx.col(.muted).u(), 0, 1.5, 0);
    const h = inbox.wrapText(p.dl, p.font(.semibold), 14, p.x + 24, p.y, p.w - 24, t, 2, if (ok) ctx.col(.text) else ctx.col(.muted));
    qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = h }, "sv-com-req:{s}", .{if (ok) "ok" else "falta"});
    p.y += h + 10;
}

fn visaoComunidade(p: *ui.Pg) void {
    const ctx = p.ctx;
    p.titulo(i18n.tr("Visão geral da Comunidade", "Community Overview"));
    const ed = gui.editavel();
    const on = !gui.salvando();
    p.cabecalho(i18n.tr("Canal de regras", "Rules or Guidelines Channel"));
    if (gui.seletorCanal(p, &regras_key, 0x440a, "sv-com-regras", ed.regras, .texto, null, false, on)) |id| ed.regras = id;
    p.nota(i18n.tr("Onde ficam as regras: aparece na tela de quem entra e no topo da lista para quem ainda não leu.", "Where the rules live: shown to newcomers and on top of the list for whoever hasn't read them."));
    p.cabecalho(i18n.tr("Canal de novidades da moderação", "Community Updates Channel"));
    if (gui.seletorCanal(p, &novidades_key, 0x440b, "sv-com-novidades", ed.novidades, .texto, null, false, on)) |id| ed.novidades = id;
    p.nota(i18n.tr("Onde o Discord manda avisos e mudanças de política aos moderadores.", "Where Discord sends notices and policy updates to moderators."));
    p.divisoria();
    p.cabecalho(i18n.tr("Desligar a Comunidade", "Disable Community"));
    p.nota(i18n.tr("O servidor perde a tela de boas-vindas, a triagem, as boas-vindas com perguntas e os canais de anúncios viram canais comuns.", "The server loses the welcome screen, screening and onboarding, and announcement channels become regular ones."));
    if (gui.falhaComunidade()) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    const lbl = if (gui.ocupado()) i18n.tr("Desligando…", "Disabling…") else if (desligar_confirma) i18n.tr("Clique de novo para desligar", "Click again to disable") else i18n.tr("Desligar a Comunidade", "Disable Community");
    if (p.botao(lbl, .perigo, !gui.ocupado() and admin(ctx))) {
        if (!desligar_confirma) desligar_confirma = true else {
            desligar_confirma = false;
            nova_de = 0;
            gui.mandaComunidade(ctx, .{ .recurso = .{ .req = ui.novoReq(), .guild = ui.guild, .r = .comunidade, .on = false } });
        }
    }
    if (!admin(ctx)) p.nota(i18n.tr("Só quem é Administrador desliga a Comunidade.", "Only an Administrator can disable Community."));
}

// --- Tela de boas-vindas e triagem -----------------------------------------------------------

fn espera(p: *ui.Pg, req: u32, falhou: bool, ok: bool, comp: *const fn (*d.Ctx) void) bool {
    if (ok) return true;
    if (falhou) {
        p.nota(i18n.tr("Não consegui ler isso do Discord.", "Couldn't load this from Discord."));
        if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, req == 0)) comp(p.ctx);
    } else {
        w.typingDots(p.dl, p.x + 20, p.y + 10, p.ctx.col(.muted), p.ctx.now_ms);
        p.y += 30;
    }
    return false;
}

fn problema(p: *ui.Pg, t: com.Texto) void {
    const h = inbox.wrapText(p.dl, p.font(.medium), 13.5, p.x, p.y, p.w, i18n.tr(t.pt, t.en), 3, p.ctx.col(.danger));
    qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = h }, "sv-com-problema", .{});
    p.y += h + 10;
}

/// Uma caixa de texto sem rótulo, numa linha (o ID do ImGui com `k`).
fn caixa(p: *ui.Pg, k: usize, x: f32, wd: f32, hint: [:0]const u8, buf: []u8, on: bool) void {
    const r: d.Rect = .{ .x = x, .y = p.y, .w = wd, .h = 34 };
    if (!p.visivel(r.h)) return;
    c.ImGui_PushIDInt(@intCast(k));
    defer c.ImGui_PopID();
    if (!on) c.ImGui_BeginDisabled(true);
    _ = forum.textInput(p.ctx, p.dl, r, "##sv-com-caixa", hint.ptr, buf, 0);
    if (!on) c.ImGui_EndDisabled();
}

/// O × de tirar uma linha.
fn xis(p: *ui.Pg, hit: usize, r: d.Rect, mark: []const u8) bool {
    const ctx = p.ctx;
    if (!p.visivel(r.h)) return false;
    const hb = d.hit(ctx, hit, r);
    qa.mark(r, "{s}", .{mark});
    if (hb.hovered) d.rect(p.dl, r, ctx.col(.hover), ctx.th.radius);
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    const ink = if (hb.hovered) ctx.col(.danger) else ctx.col(.muted);
    d.line(p.dl, cx - 5, cy - 5, cx + 5, cy + 5, ink, 1.8);
    d.line(p.dl, cx + 5, cy - 5, cx - 5, cy + 5, ink, 1.8);
    return hb.clicked;
}

pub fn paginaBoasVindas(p: *ui.Pg) void {
    const ctx = p.ctx;
    mesmoServidor();
    if (recarregar) |r| if (r != .ob and tela_req == 0 and triagem_req == 0) {
        recarregar = null;
        carregarTela(ctx);
    };
    p.titulo(i18n.tr("Tela de boas-vindas", "Welcome Screen"));
    p.nota(i18n.tr("O que quem entra vê primeiro: uma mensagem e até 5 canais para começar.", "What newcomers see first: a message and up to 5 channels to get started."));
    if (espera(p, tela_req, tela_falhou, tela_ok, carregarTela)) telaEditor(p);
    p.divisoria();
    p.titulo(i18n.tr("Triagem de regras", "Rules Screening"));
    p.nota(i18n.tr("Quem entra só manda mensagens, reage ou fala em call depois de aceitar as regras.", "Newcomers can only message, react or talk in voice after accepting the rules."));
    if (espera(p, triagem_req, triagem_falhou, triagem_ok, carregarTela)) triagemEditor(p);
}

fn telaEditor(p: *ui.Pg) void {
    const ctx = p.ctx;
    const on = tela_salvar == 0;
    _ = p.interruptor(i18n.tr("Mostrar a tela de boas-vindas", "Enable Welcome Screen"), "", &tela.ligada, on);
    _ = p.campo(i18n.tr("Descrição do servidor", "Server description"), "##sv-tela-desc", i18n.trZ("Até 140 caracteres", "Up to 140 characters").ptr, &tela.descricao, on);
    p.cabecalho(i18n.tr("Canais (até 5)", "Channels (up to 5)"));
    var tirar: ?usize = null;
    for (0..tela.n) |k| {
        const cc = &tela.canais[k];
        c.ImGui_PushIDInt(@intCast(k));
        if (gui.seletorCanal(p, &tela_canal_keys[k], 0x4410, "sv-tela-canal", cc.canal, .texto_forum, null, false, on)) |id| cc.canal = id;
        c.ImGui_PopID();
        const ew: f32 = 70;
        caixa(p, 100 + k, p.x, p.w - ew - 50, i18n.trZ("Descrição do canal (até 50)", "Channel description (up to 50)"), &cc.descricao, on);
        caixa(p, 200 + k, p.x + p.w - ew - 44, ew, i18n.trZ("Emoji", "Emoji"), &cc.emoji, on);
        if (xis(p, 0x4418 + k, .{ .x = p.x + p.w - 34, .y = p.y, .w = 34, .h = 34 }, "sv-tela-tirar") and on) tirar = k;
        p.y += 44;
        if (cc.emoji_id != 0 and com.txt(&cc.emoji).len == 0) {
            p.y -= 6;
            p.nota(i18n.tr("Com um emoji do servidor (fica enquanto o campo do emoji estiver vazio).", "With a server emoji (kept while the emoji field is empty)."));
        }
        p.y += 6;
    }
    if (tirar) |k| {
        for (k..tela.n - 1) |q| tela.canais[q] = tela.canais[q + 1];
        tela.n -= 1;
        tela.canais[tela.n] = .{};
    }
    if (tela.n < com.max_canais_tela) {
        if (p.botao(i18n.tr("Adicionar canal", "Add Channel"), .suave, on)) {
            tela.canais[tela.n] = .{};
            tela.n += 1;
        }
    }
    const pr = com.validarTela(&tela);
    if (pr) |x| problema(p, x.texto());
    if (tela_falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    if (p.botao(if (tela_salvar != 0) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar a tela de boas-vindas", "Save Welcome Screen"), .primario, on and pr == null)) {
        const corpo = com.corpoTela(ca, &tela) catch return;
        tela_salvar = ui.novoReq();
        tela_falha = null;
        ctx.act(.{ .servidor = .{ .salvar_tela = .{ .req = tela_salvar, .guild = ui.guild, .corpo = corpo } } });
    }
}

fn triagemEditor(p: *ui.Pg) void {
    const ctx = p.ctx;
    const on = triagem_salvar == 0;
    _ = p.interruptor(i18n.tr("Pedir que aceitem as regras", "Require members to accept the rules"), "", &triagem_ligada, on);
    _ = p.campo(i18n.tr("Descrição (opcional)", "Description (optional)"), "##sv-triagem-desc", i18n.trZ("Até 300 caracteres", "Up to 300 characters").ptr, &triagem_desc, on);
    p.cabecalho(i18n.tr("Regras", "Rules"));
    var tirar: ?usize = null;
    for (regras_bufs.items, 0..) |*b, k| {
        var nb: [8]u8 = undefined;
        _ = d.textClipped(p.dl, p.font(.semibold), 14, p.x, p.y + 9, p.ctx.col(.muted), std.fmt.bufPrint(&nb, "{d}.", .{k + 1}) catch "", 26);
        caixa(p, 300 + k, p.x + 28, p.w - 70, i18n.trZ("Até 300 caracteres", "Up to 300 characters"), b, on);
        if (xis(p, 0x4420 + k, .{ .x = p.x + p.w - 34, .y = p.y, .w = 34, .h = 34 }, "sv-triagem-tirar") and on) tirar = k;
        p.y += 42;
    }
    if (tirar) |k| _ = regras_bufs.orderedRemove(k);
    if (regras_bufs.items.len < com.max_regras) {
        if (p.botao(i18n.tr("Adicionar regra", "Add Rule"), .suave, on)) regras_bufs.append(ca, @splat(0)) catch {};
    }
    var lista: [com.max_regras + 1][]const u8 = undefined;
    const n = @min(regras_bufs.items.len, lista.len);
    for (regras_bufs.items[0..n], 0..) |*b, k| lista[k] = com.txt(b);
    const pr = com.validarTriagem(triagem_ligada, com.txt(&triagem_desc), lista[0..n]);
    if (pr) |x| problema(p, x.texto());
    if (triagem.outros.len > 0) p.nota(i18n.tr("As outras perguntas do formulário (as de candidatura) continuam como estão.", "The form's other questions (application ones) stay as they are."));
    if (triagem_falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    if (p.botao(if (triagem_salvar != 0) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar as regras", "Save Rules"), .primario, on and pr == null)) {
        const corpo = com.corpoTriagem(ca, triagem_ligada, com.txt(&triagem_desc), triagem.rotulo, lista[0..n], triagem.outros) catch return;
        triagem_salvar = ui.novoReq();
        triagem_falha = null;
        ctx.act(.{ .servidor = .{ .salvar_triagem = .{ .req = triagem_salvar, .guild = ui.guild, .corpo = corpo } } });
    }
}

// --- Boas-vindas com perguntas ---------------------------------------------------------------

/// Quantos canais padrão deixam o @everyone escrever.
fn escrevem(ctx: *d.Ctx) usize {
    const base: u64 = if (ctx.store.roles.get(ui.guild)) |r| r.permissions else 0;
    var n: usize = 0;
    for (ob.padrao.items) |id| if (ctx.store.channel(id)) |cs| {
        if (com.todosEscrevem(base, cs.info.overwrites, ui.guild)) n += 1;
    };
    return n;
}

pub fn paginaOnboarding(p: *ui.Pg) void {
    const ctx = p.ctx;
    mesmoServidor();
    if (recarregar) |r| if (r == .ob and ob_req == 0) {
        recarregar = null;
        carregarOnboarding(ctx);
    };
    p.titulo(i18n.tr("Boas-vindas com perguntas", "Onboarding"));
    p.nota(i18n.tr("Quem entra escolhe os canais e cargos respondendo às perguntas; os canais padrão todo mundo recebe.", "Newcomers pick channels and roles by answering the questions; everyone gets the default channels."));
    if (!espera(p, ob_req, ob_falhou, ob_ok, carregarOnboarding)) return;
    const on = ob_salvar == 0;
    _ = p.interruptor(i18n.tr("Ligar as boas-vindas", "Enable Onboarding"), "", &ob.ligado, on);
    const modos = [_][]const u8{ i18n.tr("Contam só os canais padrão", "Default channels only"), i18n.tr("Contam canais e perguntas", "Default channels and questions") };
    p.cabecalho(i18n.tr("O que conta nos requisitos", "What counts toward the requirements"));
    if (gui.fichas(p, 0x4430, "sv-ob-modo", &modos, ob.modo, on)) |i| ob.modo = @intCast(i);
    p.divisoria();
    padroes(p, on);
    p.divisoria();
    perguntas(p, on);
    p.divisoria();
    const pr = com.validarOnboarding(&ob, escrevem(ctx));
    if (pr) |x| problema(p, x.texto());
    if (ob.ligado) p.nota(i18n.tr("O Discord pode pedir mais canais padrão ao ligar; se pedir, o motivo aparece aqui.", "Discord may ask for more default channels when enabling; if it does, the reason shows up here."));
    if (ob_falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    if (p.botao(if (ob_salvar != 0) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar as boas-vindas", "Save Onboarding"), .primario, on and pr == null)) {
        const corpo = com.corpoOnboarding(ca, &ob) catch return;
        ob_salvar = ui.novoReq();
        ob_falha = null;
        ctx.act(.{ .servidor = .{ .salvar_onboarding = .{ .req = ob_salvar, .guild = ui.guild, .corpo = corpo } } });
    }
}

/// Os canais padrão: uma caixa de marcar em cada canal do servidor.
fn padroes(p: *ui.Pg, on: bool) void {
    const ctx = p.ctx;
    p.cabecalho(i18n.tr("Canais padrão", "Default Channels"));
    var sb: [160]u8 = undefined;
    const ne = escrevem(ctx);
    p.nota(i18n.fmt(&sb, "{d} escolhidos; em {d} deles o @everyone manda mensagens.", "{d} picked; @everyone can send messages in {d} of them.", .{ ob.padrao.items.len, ne }));
    var k: usize = 0;
    for (ctx.store.channelsOf(ui.guild)) |id| {
        const cs = ctx.store.channel(id) orelse continue;
        if (cs.info.kind == .category) continue;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 30 };
        p.y += 32;
        defer k += 1;
        if (!p.visivel(r.h)) continue;
        const marcado = std.mem.indexOfScalar(Id, ob.padrao.items, id) != null;
        const hb = d.hit(ctx, 0x4500 + (k % 250), r);
        qa.mark(r, "sv-ob-padrao:{d}", .{id});
        if (hb.hovered and on) d.rect(p.dl, r, ctx.col(.hover), ctx.th.radius);
        const bx: d.Rect = .{ .x = r.x + 6, .y = r.y + 6, .w = 18, .h = 18 };
        d.rect(p.dl, bx, if (marcado) ctx.col(.accent) else ctx.col(.elevated), 4);
        d.border(p.dl, bx, ctx.col(.border), 4, 1);
        if (marcado) {
            d.line(p.dl, bx.x + 4, bx.y + 9, bx.x + 8, bx.y + 13, ctx.col(.accent_text), 2);
            d.line(p.dl, bx.x + 8, bx.y + 13, bx.x + 14, bx.y + 5, ctx.col(.accent_text), 2);
        }
        var nb: [90]u8 = undefined;
        _ = d.textClipped(p.dl, p.font(.medium), 14, r.x + 34, d.centerY(r, 14), ctx.col(.text), gui.nomeCanal(ctx, &nb, id), r.w - 40);
        if (hb.clicked and on) {
            if (std.mem.indexOfScalar(Id, ob.padrao.items, id)) |at| _ = ob.padrao.orderedRemove(at) else if (ob.padrao.items.len < com.max_padrao) ob.padrao.append(ca, id) catch {};
        }
    }
}

fn perguntas(p: *ui.Pg, on: bool) void {
    const ctx = p.ctx;
    p.cabecalho(i18n.tr("Perguntas", "Questions"));
    if (ob.perguntas.items.len == 0) p.nota(i18n.tr("Nenhuma pergunta: quem entra recebe só os canais padrão.", "No questions: newcomers just get the default channels."));
    var tirar: ?usize = null;
    for (ob.perguntas.items, 0..) |*q, i| {
        c.ImGui_PushIDInt(@intCast(1000 + i));
        defer c.ImGui_PopID();
        const box_top = p.y;
        p.y += 10;
        const x0 = p.x;
        p.x += 12;
        p.w -= 24;
        var nb: [32]u8 = undefined;
        _ = d.textClipped(p.dl, p.font(.bold), 15, p.x, p.y, ctx.col(.text), i18n.fmt(&nb, "Pergunta {d}", "Question {d}", .{i + 1}), p.w - 40);
        if (xis(p, 0x4440, .{ .x = p.x + p.w - 34, .y = p.y - 6, .w = 34, .h = 30 }, "sv-ob-tirar-pergunta") and on) tirar = i;
        p.y += 28;
        caixa(p, 1, p.x, p.w, i18n.trZ("A pergunta (até 100 caracteres)", "The question (up to 100 characters)"), &q.titulo, on);
        p.y += 44;
        const tipos = [_][]const u8{ i18n.tr("Múltipla escolha", "Multiple choice"), i18n.tr("Lista suspensa", "Dropdown") };
        if (gui.fichas(p, 0x4441, "sv-ob-tipo", &tipos, @intFromBool(q.lista), on)) |k| q.lista = k == 1;
        _ = p.interruptor(i18n.tr("Uma resposta só", "Single answer"), "", &q.unica, on);
        _ = p.interruptor(i18n.tr("Obrigatória", "Required"), "", &q.obrigatoria, on);
        _ = p.interruptor(i18n.tr("Perguntar na entrada", "Ask during onboarding"), i18n.tr("Desligado: só aparece em \"Canais e cargos\".", "Off: only shows up in \"Channels & Roles\"."), &q.na_entrada, on);
        p.cabecalho(i18n.tr("Opções", "Options"));
        var tirar_op: ?usize = null;
        for (q.opcoes.items, 0..) |*op, k| {
            if (opcaoEditor(p, i, k, op, on)) tirar_op = k;
        }
        if (tirar_op) |k| {
            var op = q.opcoes.orderedRemove(k);
            op.deinit(ca);
            dd_tipo = .nada;
        }
        if (q.opcoes.items.len < com.max_opcoes) {
            if (p.botao(i18n.tr("Adicionar opção", "Add Option"), .suave, on)) {
                q.opcoes.append(ca, .{ .id = com.novoId(ctx.now_ms, &ob_seq) }) catch {};
            }
        }
        p.x = x0;
        p.w += 24;
        const box: d.Rect = .{ .x = x0, .y = box_top, .w = p.w, .h = p.y - box_top };
        d.border(p.dl, box, ctx.col(.border), ctx.th.radius, 1);
        p.y += 12;
    }
    if (tirar) |i| {
        var q = ob.perguntas.orderedRemove(i);
        q.deinit(ca);
        dd_tipo = .nada;
    }
    if (ob.perguntas.items.len < com.max_perguntas) {
        if (p.botao(i18n.tr("Adicionar pergunta", "Add Question"), .suave, on)) {
            ob.perguntas.append(ca, .{ .id = com.novoId(ctx.now_ms, &ob_seq) }) catch {};
        }
    }
}

/// Uma opção: título, descrição, emoji, cargos e canais. Devolve true no × (tirar).
fn opcaoEditor(p: *ui.Pg, i: usize, k: usize, op: *com.Opcao, on: bool) bool {
    const ctx = p.ctx;
    c.ImGui_PushIDInt(@intCast(k));
    defer c.ImGui_PopID();
    const top = p.y;
    p.y += 8;
    const ew: f32 = 70;
    caixa(p, 1, p.x + 8, p.w - ew - 60, i18n.trZ("Opção (até 50 caracteres)", "Option (up to 50 characters)"), &op.titulo, on);
    caixa(p, 2, p.x + p.w - ew - 46, ew, i18n.trZ("Emoji", "Emoji"), &op.emoji, on);
    const tirar = xis(p, 0x4450, .{ .x = p.x + p.w - 38, .y = p.y, .w = 34, .h = 34 }, "sv-ob-tirar-opcao") and on;
    p.y += 42;
    caixa(p, 3, p.x + 8, p.w - 16, i18n.trZ("Descrição (opcional, até 100)", "Description (optional, up to 100)"), &op.descricao, on);
    p.y += 42;
    // Cargos e canais em fichas, com o × de cada um.
    var x = p.x + 8;
    var tira_cargo: ?usize = null;
    var tira_canal: ?usize = null;
    const total = op.cargos.items.len + op.canais.items.len;
    for (0..total) |q| {
        const e_cargo = q < op.cargos.items.len;
        const id = if (e_cargo) op.cargos.items[q] else op.canais.items[q - op.cargos.items.len];
        var nb: [90]u8 = undefined;
        const t: []const u8 = if (e_cargo) (if (ctx.store.roles.get(id)) |r| r.name else "?") else gui.nomeCanal(ctx, &nb, id);
        const cw = @min(d.width(ctx.ui.get(.medium), 13, t), 160) + 38;
        if (x + cw > p.x + p.w - 8 and x > p.x + 8) {
            x = p.x + 8;
            p.y += 32;
        }
        const r: d.Rect = .{ .x = x, .y = p.y, .w = cw, .h = 26 };
        x += cw + 6;
        if (!p.visivel(r.h)) continue;
        const hb = d.hit(ctx, 0x4480 + q, r);
        qa.mark(r, "sv-ob-ficha:{d}", .{id});
        d.rect(p.dl, r, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.7), r.h / 2);
        if (e_cargo) if (ctx.store.roles.get(id)) |ro| d.circle(p.dl, r.x + 11, r.y + 13, 4, if (ro.color != 0) d.Rgba.hex(ro.color) else ctx.col(.muted));
        _ = d.textClipped(p.dl, ctx.ui.get(.medium), 13, r.x + 20, d.centerY(r, 13), ctx.col(.text), t, cw - 36);
        const xc = r.right() - 11;
        const xy = r.y + r.h / 2;
        d.line(p.dl, xc - 3, xy - 3, xc + 3, xy + 3, ctx.col(.muted), 1.5);
        d.line(p.dl, xc + 3, xy - 3, xc - 3, xy + 3, ctx.col(.muted), 1.5);
        if (hb.clicked and on) {
            if (e_cargo) tira_cargo = q else tira_canal = q - op.cargos.items.len;
        }
    }
    if (total > 0) p.y += 34;
    if (tira_cargo) |q| _ = op.cargos.orderedRemove(q);
    if (tira_canal) |q| _ = op.canais.orderedRemove(q);
    const l1 = i18n.tr("Dar cargo…", "Add Role…");
    const l2 = i18n.tr("Dar canal…", "Add Channel…");
    const ar: d.Rect = .{ .x = p.x + 8, .y = p.y, .w = d.width(p.font(.semibold), 14, l1) + 32, .h = 32 };
    const cr: d.Rect = .{ .x = ar.right() + 8, .y = p.y, .w = d.width(p.font(.semibold), 14, l2) + 32, .h = 32 };
    p.y += 40;
    if (p.visivel(ar.h) and ui.botaoEm(ctx, p.dl, 0x4470, ar, l1, .suave, on)) {
        dd_tipo = .cargo;
        dd_p = i;
        dd_o = k;
        dropdown.toggle(@intFromPtr(&dd_key));
    }
    if (p.visivel(cr.h) and ui.botaoEm(ctx, p.dl, 0x4471, cr, l2, .suave, on)) {
        dd_tipo = .canal;
        dd_p = i;
        dd_o = k;
        dropdown.toggle(@intFromPtr(&dd_key));
    }
    if (dd_p == i and dd_o == k) switch (dd_tipo) {
        .nada => {},
        .cargo => listaCargos(p, op, ar),
        .canal => listaCanais(p, op, cr),
    };
    const box: d.Rect = .{ .x = p.x, .y = top, .w = p.w, .h = p.y - top };
    d.rect(p.dl, box, ctx.col(.rail).alpha(0.25), ctx.th.radius);
    p.y += 6;
    return tirar;
}

fn listaCargos(p: *ui.Pg, op: *com.Opcao, anchor: d.Rect) void {
    const ctx = p.ctx;
    var rids: [256]Id = undefined;
    var n: usize = 0;
    var it = ctx.store.roles.valueIterator();
    while (it.next()) |r| {
        if (r.guild != ui.guild or r.id == ui.guild or r.managed or n == rids.len) continue;
        if (std.mem.indexOfScalar(Id, op.cargos.items, r.id) != null) continue;
        rids[n] = r.id;
        n += 1;
    }
    if (dropdown.begin(ctx, @intFromPtr(&dd_key), anchor, 240, @as(f32, @floatFromInt(@max(n, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (rids[0..n]) |rid| {
            const r = ctx.store.roles.get(rid) orelse continue;
            const row = dd.row(30, false);
            qa.mark(row.rect, "sv-ob-add-cargo:{d}", .{rid});
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), r.name, row.rect.w - 16);
            if (row.hit.clicked) {
                op.cargos.append(ca, rid) catch {};
                dropdown.close();
            }
        }
    }
}

fn listaCanais(p: *ui.Pg, op: *com.Opcao, anchor: d.Rect) void {
    const ctx = p.ctx;
    var ids: [256]Id = undefined;
    var n: usize = 0;
    for (ctx.store.channelsOf(ui.guild)) |id| if (ctx.store.channel(id)) |cs| {
        if (cs.info.kind == .category or n == ids.len or std.mem.indexOfScalar(Id, op.canais.items, id) != null) continue;
        ids[n] = id;
        n += 1;
    };
    if (dropdown.begin(ctx, @intFromPtr(&dd_key), anchor, 260, @as(f32, @floatFromInt(@max(n, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (ids[0..n]) |id| {
            const row = dd.row(30, false);
            qa.mark(row.rect, "sv-ob-add-canal:{d}", .{id});
            var nb: [90]u8 = undefined;
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), gui.nomeCanal(ctx, &nb, id), row.rect.w - 16);
            if (row.hit.clicked) {
                op.canais.append(ca, id) catch {};
                dropdown.close();
            }
        }
    }
}
