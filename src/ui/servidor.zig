//! Configurações do servidor e de um canal, numa tela como a das Configurações
//! (estilo Discord): menu à esquerda, página à direita. Cada aba só aparece para
//! quem tem a permissão dela. As páginas de cargos e de permissões do canal ficam
//! em ui/servidor_cargos.zig; convites, registro, emojis e figurinhas em
//! ui/servidor_listas.zig; os diálogos (criar canal, excluir, criar servidor) em
//! ui/servidor_dialogos.zig; o AutoMod em ui/servidor_automod.zig; webhooks e
//! integrações em ui/servidor_webhooks.zig. As regras e os pedidos são de
//! core/servidor.zig.
//!
//! As abas que vieram depois, cada uma no seu arquivo:
//!  - o resto da Visão geral (ui/servidor_geral.zig).
//!  - Segurança (ui/servidor_geral.zig).
//!  - Membros, com a poda (ui/servidor_membros.zig).
//!  - Comunidade, a tela de boas-vindas, as regras e as perguntas (ui/servidor_comunidade.zig).
//!  - widget, link personalizado e modelo do servidor (ui/servidor_widget.zig).
//!  - a mesa de som (ui/servidor_sons.zig).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const invites = @import("invites.zig");
const dropdown = @import("dropdown.zig");
const settings = @import("settings.zig");
const image_uri = @import("../core/image_uri.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const Store = @import("../core/store.zig").Store;
const State = @import("state.zig").State;
const cargos = @import("servidor_cargos.zig");
const listas = @import("servidor_listas.zig");
const dialogos = @import("servidor_dialogos.zig");
const automod_ui = @import("servidor_automod.zig");
const webhooks_ui = @import("servidor_webhooks.zig");
const geral_ui = @import("servidor_geral.zig");
const membros_ui = @import("servidor_membros.zig");
const comunidade_ui = @import("servidor_comunidade.zig");
const widget_ui = @import("servidor_widget.zig");
const sons_ui = @import("servidor_sons.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const bit = sv.bit;

// --- Estado ------------------------------------------------------------------------------

pub var aberto = false;
/// O servidor da tela e, no modo de canal, o canal (0 = configurações do servidor).
pub var guild: Id = 0;
pub var canal: Id = 0;
pub var aba: Aba = .visao;
/// O fundo da aba escolhida no menu, que desliza como o das Configurações (ui/realce.zig).
var realce_menu: @import("realce.zig").Realce = .{};
/// Havia um popup aberto no quadro anterior: o Esc deste quadro foi dele.
var popup_antes = false;

pub const Aba = enum {
    visao,
    cargos,
    emojis,
    figurinhas,
    sons,
    widget,
    modelo,
    vanity,
    webhooks,
    integracoes,
    seguranca,
    automod,
    auditoria,
    banimentos,
    comunidade,
    boas_vindas,
    onboarding,
    membros,
    convites,
    canal_visao,
    canal_permissoes,
    canal_apagar,
};

var next_req: u32 = 0;

pub fn novoReq() u32 {
    next_req +%= 1;
    if (next_req == 0) next_req = 1;
    return next_req;
}

/// Como um pedido terminou mal: o status HTTP, o `code` do Discord e o porquê dele.
pub const Falha = struct {
    status: u16 = 0,
    code: u32 = 0,
    motivo: sv.Motivo = .{},

    pub fn de(f: sv.Feito) Falha {
        return .{ .status = f.status, .code = f.code, .motivo = f.motivo };
    }
};

// --- Quem pode -------------------------------------------------------------------------

/// A gente no servidor, para a regra de core/servidor.zig: dono, permissões e o cargo
/// mais alto (todos os nossos cargos, se já vieram; senão os do cartão de membro).
pub fn euEm(store: *const Store, gid: Id) sv.Eu {
    const g = store.guild(gid) orelse return .{};
    var e: sv.Eu = .{ .dono = g.owner != 0 and g.owner == store.me, .perms = store.permissions(gid), .topo_id = gid };
    const list: []const Id = if (store.my_roles.get(gid)) |l| l else if (store.memberInfo(gid, store.me)) |mi| mi.roleSlice() else &.{};
    for (list) |rid| if (store.roles.get(rid)) |r| if (sv.acima(r.position, r.id, e.topo_pos, e.topo_id)) {
        e.topo_pos = r.position;
        e.topo_id = r.id;
    };
    return e;
}

/// Nossas permissões num canal do servidor (com as exceções dele), como Eu.
pub fn euNoCanal(store: *const Store, ch: *const types.Channel) sv.Eu {
    var e = euEm(store, ch.guild);
    e.perms = store.channelPermissions(ch);
    return e;
}

fn canalEditavel(ch: *const types.Channel) bool {
    return ch.guild != 0 and ch.thread == null and !ch.group;
}

pub fn pode(store: *const Store, a: Aba) bool {
    if (a == .canal_visao or a == .canal_permissoes or a == .canal_apagar) {
        const cs = store.channel(canal) orelse return false;
        if (!canalEditavel(&cs.info)) return false;
        const e = euNoCanal(store, &cs.info);
        return switch (a) {
            .canal_permissoes => e.tem(bit.manage_roles),
            else => e.tem(bit.manage_channels),
        };
    }
    const e = euEm(store, guild);
    return switch (a) {
        .visao => e.tem(bit.manage_guild),
        .convites => e.tem(bit.manage_guild),
        .cargos => e.tem(bit.manage_roles),
        .emojis, .figurinhas => sv.podeCriarExpressao(e),
        .webhooks => e.tem(bit.manage_webhooks),
        .integracoes => e.tem(bit.manage_guild),
        .automod => e.tem(bit.manage_guild),
        .auditoria => e.tem(bit.view_audit_log),
        .banimentos => e.tem(bit.ban_members),
        .seguranca => e.tem(bit.manage_guild),
        // A busca de membros do Discord pede "Gerenciar servidor".
        .membros => e.tem(bit.manage_guild),
        .comunidade => e.tem(bit.manage_guild),
        // Só na Comunidade (o servidor inteiro vem ao abrir a tela); as perguntas
        // também pedem "Gerenciar cargos".
        .boas_vindas => e.tem(bit.manage_guild) and geral_ui.comunidade(),
        .onboarding => e.tem(bit.manage_guild) and e.tem(bit.manage_roles) and geral_ui.comunidade(),
        .widget, .modelo, .vanity => e.tem(bit.manage_guild),
        .sons => sv.podeCriarExpressao(e),
        else => false,
    };
}

/// Na ordem do menu, como o Discord agrupa (cada grupo depois de uma linha; `grupoDe`).
const abas_servidor = [_]Aba{
    .visao,
    .cargos,
    .emojis,
    .figurinhas,
    .sons,
    .widget,
    .modelo,
    .vanity,
    .webhooks,
    .integracoes,
    .seguranca,
    .automod,
    .auditoria,
    .banimentos,
    .comunidade,
    .boas_vindas,
    .onboarding,
    .membros,
    .convites,
};

/// O grupo de cada aba no menu: o servidor, apps, moderação, Comunidade e gente.
fn grupoDe(a: Aba) u8 {
    return switch (a) {
        .webhooks => 1,
        .integracoes => 1,
        .seguranca => 2,
        .automod => 2,
        .auditoria => 2,
        .banimentos => 2,
        .comunidade => 3,
        .boas_vindas => 3,
        .onboarding => 3,
        .membros => 4,
        .convites => 4,
        .canal_apagar => 5,
        else => 0,
    };
}
const abas_canal = [_]Aba{ .canal_visao, .canal_permissoes, .canal_apagar };

/// Alguma aba do servidor aparece para a gente?
pub fn temAlgo(store: *const Store, gid: Id) bool {
    const g0 = guild;
    const c0 = canal;
    defer {
        guild = g0;
        canal = c0;
    }
    guild = gid;
    canal = 0;
    for (abas_servidor) |a| if (a != .banimentos and pode(store, a)) return true;
    return false;
}

// --- Abrir e fechar ----------------------------------------------------------------------

pub fn abrirServidor(ctx: *d.Ctx, gid: Id) void {
    if (ctx.store.guild(gid) == null) return;
    trocar(gid, 0);
    aba = for (abas_servidor) |a| {
        if (a != .banimentos and pode(ctx.store, a)) break a;
    } else return;
    aberto = true;
    popup.close(ctx);
    abriuAba(ctx);
    // O servidor inteiro, que algumas abas mostram (e de que outras dependem).
    geral_ui.carregar(ctx);
}

pub fn abrirCanal(ctx: *d.Ctx, ch: Id) void {
    const cs = ctx.store.channel(ch) orelse return;
    trocar(cs.info.guild, ch);
    aba = if (pode(ctx.store, .canal_visao)) .canal_visao else if (pode(ctx.store, .canal_permissoes)) .canal_permissoes else return;
    aberto = true;
    popup.close(ctx);
    canalCarregar(ctx);
    abriuAba(ctx);
}

/// Outro servidor ou canal: o que era da tela anterior sai da memória.
fn trocar(gid: Id, ch: Id) void {
    if (gid != guild or ch != canal) {
        listas.limpar();
        cargos.limpar();
        automod_ui.limpar();
        webhooks_ui.limpar();
        limparNovas();
    }
    guild = gid;
    canal = ch;
}

pub fn fechar() void {
    aberto = false;
    listas.limpar();
    cargos.limpar();
    automod_ui.limpar();
    webhooks_ui.limpar();
    limparNovas();
    dropdown.close();
}

fn limparNovas() void {
    geral_ui.limpar();
    membros_ui.limpar();
    comunidade_ui.limpar();
    widget_ui.limpar();
    sons_ui.limpar();
}

fn irPara(ctx: *d.Ctx, a: Aba) void {
    if (a == .banimentos) {
        // A lista de banimentos de sempre, por cima desta tela (ui/moderacao.zig).
        return @import("moderacao.zig").escolheu(ctx, guild, @import("moderacao.zig").id_bans);
    }
    if (a == .canal_apagar) return dialogos.abrir(ctx, .apagar_canal, canal);
    if (a == aba) return;
    aba = a;
    dropdown.close();
    abriuAba(ctx);
}

/// Vai para a aba Cargos com o cargo `id` escolhido (clicando num cargo do registro de
/// auditoria). Sem poder mexer em cargos, não faz nada.
pub fn abrirCargo(ctx: *d.Ctx, id: Id) void {
    if (!pode(ctx.store, .cargos) or ctx.store.roles.get(id) == null) return;
    irPara(ctx, .cargos);
    cargos.selecionar(id);
}

/// A aba abriu: o que ela mostra e o Store não tem é pedido agora (uma vez).
fn abriuAba(ctx: *d.Ctx) void {
    switch (aba) {
        .convites => listas.carregarConvites(ctx),
        .auditoria => listas.carregarAuditoria(ctx, false),
        .emojis => listas.carregarExpressoes(ctx, false),
        .figurinhas => listas.carregarExpressoes(ctx, true),
        .automod => automod_ui.carregar(ctx),
        .webhooks => webhooks_ui.carregarWebhooks(ctx),
        .integracoes => webhooks_ui.carregarIntegracoes(ctx),
        .visao => geral_ui.carregar(ctx),
        .seguranca => geral_ui.carregar(ctx),
        .membros => membros_ui.carregar(ctx),
        .comunidade => geral_ui.carregar(ctx),
        .boas_vindas => comunidade_ui.carregarTela(ctx),
        .onboarding => comunidade_ui.carregarOnboarding(ctx),
        .widget => widget_ui.carregarWidget(ctx),
        .vanity => {
            geral_ui.carregar(ctx);
            widget_ui.carregarVanity(ctx);
        },
        .modelo => widget_ui.carregarModelos(ctx),
        .sons => sons_ui.carregar(ctx),
        else => {},
    }
}

// --- Menus de contexto ----------------------------------------------------------------------

/// Ids das entradas nos menus de contexto (ui/popup.zig).
pub const id_config: u8 = 170;
pub const id_criar_canal: u8 = 171;
pub const id_criar_categoria: u8 = 172;
pub const id_editar_canal: u8 = 173;
pub const id_apagar_canal: u8 = 174;
/// 235…247 (popup.choose manda para `escolheuMais`, antes dos plugins, que são 200 + i).
pub const id_mover_categoria: u8 = 235;
pub const id_explorar_canais: u8 = 236;
/// "Membros por cargo" no menu do servidor (ui/membros_cargo.zig); o 237 é das DMs.
pub const id_membros_cargo: u8 = 238;

/// Menu do servidor: as configurações, criar canal ou categoria e "Explorar canais".
pub fn guildItems(ctx: *d.Ctx, gid: Id, out: []popup.Item) usize {
    var n: usize = 0;
    if (out.len < 4) return 0;
    if (@import("explorar_canais.zig").disponivel(ctx, gid)) {
        out[n] = .{ .label = "Explorar canais…", .en = "Browse Channels…", .id = id_explorar_canais, .grupo = .mais };
        n += 1;
    }
    if (temAlgo(ctx.store, gid)) {
        out[n] = .{ .label = "Configurações do servidor…", .en = "Server Settings…", .id = id_config, .grupo = .gerenciar };
        n += 1;
    }
    if (euEm(ctx.store, gid).tem(bit.manage_channels)) {
        out[n] = .{ .label = "Criar canal…", .en = "Create Channel…", .id = id_criar_canal, .grupo = .gerenciar };
        out[n + 1] = .{ .label = "Criar categoria…", .en = "Create Category…", .id = id_criar_categoria, .grupo = .gerenciar };
        n += 2;
    }
    return n;
}

/// Menu de um canal do servidor ou de uma categoria: editar, excluir e, na
/// categoria, criar um canal dentro dela.
pub fn channelItems(ctx: *d.Ctx, ch: Id, out: []popup.Item) usize {
    const cs = ctx.store.channel(ch) orelse return 0;
    if (!canalEditavel(&cs.info) or out.len < 3) return 0;
    const e = euNoCanal(ctx.store, &cs.info);
    const cat = cs.info.kind == .category;
    var n: usize = 0;
    if (cat and e.tem(bit.manage_channels)) {
        out[n] = .{ .label = "Criar canal…", .en = "Create Channel…", .id = id_criar_canal, .grupo = .gerenciar };
        n += 1;
    }
    if (e.tem(bit.manage_channels) or e.tem(bit.manage_roles)) {
        out[n] = if (cat) .{ .label = "Editar categoria…", .en = "Edit Category…", .id = id_editar_canal, .sep = n == 0, .grupo = .gerenciar } else .{ .label = "Editar canal…", .en = "Edit Channel…", .id = id_editar_canal, .sep = true, .grupo = .gerenciar };
        n += 1;
    }
    if (n < out.len and @import("canais_mover.zig").podeMover(ctx, &cs.info)) {
        out[n] = .{ .label = "Mover para a categoria…", .en = "Move to Category…", .id = id_mover_categoria, .sep = n == 0, .grupo = .gerenciar };
        n += 1;
    }
    if (e.tem(bit.manage_channels) and n < out.len) {
        out[n] = if (cat) .{ .label = "Excluir categoria…", .en = "Delete Category…", .id = id_apagar_canal, .danger = true, .grupo = .gerenciar } else .{ .label = "Excluir canal…", .en = "Delete Channel…", .id = id_apagar_canal, .danger = true, .grupo = .gerenciar };
        n += 1;
    }
    return n;
}

/// Clicou numa entrada (`id`: o servidor, o canal ou a categoria do menu).
pub fn escolheu(ctx: *d.Ctx, id: Id, item: u8) void {
    switch (item) {
        id_config => abrirServidor(ctx, id),
        id_criar_canal => dialogos.abrir(ctx, .criar_canal, id),
        id_criar_categoria => dialogos.abrir(ctx, .criar_categoria, id),
        id_editar_canal => abrirCanal(ctx, id),
        id_apagar_canal => dialogos.abrir(ctx, .apagar_canal, id),
        else => {},
    }
}

/// As entradas de 235 a 247 (ui/popup.zig `choose`).
pub fn escolheuMais(ctx: *d.Ctx, id: Id, item: u8) void {
    switch (item) {
        id_mover_categoria => @import("canais_mover.zig").abrirMenu(ctx, id),
        id_explorar_canais => @import("explorar_canais.zig").abrir(ctx, id),
        id_membros_cargo => @import("membros_cargo.zig").abrir(ctx, id, 0),
        else => {},
    }
}

// --- Respostas ------------------------------------------------------------------------------

/// Uma resposta da rede. Devolve o servidor a abrir (um que acabamos de criar).
pub fn delivered(st: *State, store: *Store, e: sv.Event, now_ms: i64) ?Id {
    switch (e) {
        .feito => |f| {
            if (dialogos.feito(st, f)) |gid| return gid;
            if (f.req == canal_save_req) {
                canal_save_req = 0;
                if (f.ok) {
                    canal_falha = null;
                    canal_base = canal_edit;
                    st.showToast(now_ms, false, "canal salvo", "channel saved", .{});
                } else canal_falha = Falha.de(f);
                return null;
            }
            if (cargos.feito(st, store, f, now_ms)) return null;
            if (listas.feito(st, f, now_ms)) return null;
            if (automod_ui.feito(st, f, now_ms)) return null;
            if (webhooks_ui.feito(st, f, now_ms)) return null;
            if (geral_ui.feito(st, f, now_ms)) return null;
            if (membros_ui.feito(st, f, now_ms)) return null;
            if (comunidade_ui.feito(st, f, now_ms)) return null;
            if (widget_ui.feito(st, f, now_ms)) return null;
            if (sons_ui.feito(st, f, now_ms)) return null;
        },
        .poda => |x| membros_ui.podaChegou(st, x, now_ms),
        .config => {
            if (!geral_ui.deliver(e)) sv.freeEvent(ca, e);
        },
        .membros => {
            // A aba Membros e os membros de um cargo pedem pela mesma busca.
            if (!membros_ui.deliver(e) and !@import("membros_cargo.zig").deliver(e)) sv.freeEvent(ca, e);
        },
        .widget, .vanity, .modelos => {
            if (!widget_ui.deliver(e)) sv.freeEvent(ca, e);
        },
        .tela, .triagem, .onboarding => {
            // A tela de boas-vindas de quem entra pede pelo mesmo caminho (ui/boas_vindas.zig).
            if (!comunidade_ui.deliver(e) and !@import("boas_vindas.zig").deliver(e)) sv.freeEvent(ca, e);
        },
        .sons => {
            if (!sons_ui.deliver(e)) sv.freeEvent(ca, e);
        },
        .canal => |x| if (x.req == canal_info_req) {
            canal_info_req = 0;
            canal_info_ok = x.ok;
            if (x.ok) {
                canal_base.nsfw = x.info.nsfw;
                canal_base.bitrate = x.info.bitrate;
                canal_base.limite = x.info.limite;
                canal_base.tipo = x.info.tipo;
                canal_edit.nsfw = x.info.nsfw;
                canal_edit.bitrate = x.info.bitrate;
                canal_edit.limite = x.info.limite;
                canal_edit.tipo = x.info.tipo;
            }
        },
        .regras => {
            if (!automod_ui.deliver(e)) sv.freeEvent(ca, e);
        },
        .webhooks, .integracoes => {
            if (!webhooks_ui.deliver(e)) sv.freeEvent(ca, e);
        },
        else => listas.deliver(e),
    }
    return null;
}

/// O seletor de arquivos devolveu `path`: é para cá? (emoji, figurinha, ícone do servidor novo)
pub fn takePicked(st: *State, now_ms: i64, path: [:0]const u8) bool {
    if (dialogos.takePicked(st, now_ms, path)) return true;
    if (listas.takePicked(st, now_ms, path)) return true;
    if (cargos.takePicked(st, now_ms, path)) return true;
    if (webhooks_ui.takePicked(st, now_ms, path)) return true;
    if (sons_ui.takePicked(st, now_ms, path)) return true;
    return false;
}

pub fn fileSize(path: [:0]const u8) ?u64 {
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(path.ptr, &info)) return null;
    return info.size;
}

// --- Peças da tela ---------------------------------------------------------------------------

/// A página: um cursor que desce, como a das Configurações.
pub const Pg = struct {
    ctx: *d.Ctx,
    dl: *c.ImDrawList,
    x: f32,
    y: f32,
    w: f32,
    ids: usize = 0,
    /// O que está à vista (o resto não é desenhado).
    top: f32 = -1e9,
    bottom: f32 = 1e9,
    /// Fim do último botão e, depois de `lado`, onde vem o próximo.
    fim_botao: f32 = 0,
    lado_x: ?f32 = null,

    pub fn id(p: *Pg) usize {
        p.ids += 1;
        return p.ids;
    }

    pub fn font(p: *Pg, wt: d.Weight) *c.ImFont {
        return p.ctx.ui.get(wt);
    }

    pub fn visivel(p: *const Pg, h: f32) bool {
        return p.y + h >= p.top and p.y <= p.bottom;
    }

    pub fn titulo(p: *Pg, t: []const u8) void {
        _ = d.textClipped(p.dl, p.font(.bold), 20, p.x, p.y, p.ctx.col(.text), t, p.w);
        p.y += 40;
    }

    pub fn cabecalho(p: *Pg, t: []const u8) void {
        var buf: [128]u8 = undefined;
        const up = d.upper(&buf, t);
        _ = d.textClipped(p.dl, p.font(.bold), 12, p.x, p.y, p.ctx.col(.muted), up, p.w);
        p.y += 22;
    }

    pub fn nota(p: *Pg, t: []const u8) void {
        const h = inbox.wrapText(p.dl, p.font(.regular), 13.5, p.x, p.y, p.w, t, 8, p.ctx.col(.faint));
        p.y += @round(h + 8);
    }

    pub fn divisoria(p: *Pg) void {
        p.y += 10;
        d.line(p.dl, p.x, p.y, p.x + p.w, p.y, p.ctx.col(.border), 1);
        p.y += 18;
    }

    /// Interruptor com título e descrição. Devolve true se mudou.
    pub fn interruptor(p: *Pg, label: []const u8, desc: []const u8, value: *bool, on: bool) bool {
        const ctx = p.ctx;
        const desc_w = p.w - 70;
        const desc_h = if (desc.len > 0) inbox.wrapText(null, p.font(.regular), 13, 0, 0, desc_w, desc, 4, ctx.col(.muted)) else 0;
        const h: f32 = if (desc.len > 0) 32 + @round(desc_h) else 34;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
        const k_id = p.id();
        var mudou = false;
        if (p.visivel(h)) {
            const hb = d.hit(ctx, k_id, r);
            if (on) qa.mark(r, "toggle:{s}", .{label}) else qa.mark(r, "toggle-off:{s}", .{label});
            if (hb.clicked and on) {
                value.* = !value.*;
                mudou = true;
            }
            const fade: f32 = if (on) 1 else 0.45;
            if (d.width(p.font(.medium), 15, label) > desc_w) settings.noteOverflow(label);
            _ = d.textClipped(p.dl, p.font(.medium), 15, r.x, r.y + 3, ctx.col(.text).alpha(fade), label, desc_w);
            if (desc.len > 0) _ = inbox.wrapText(p.dl, p.font(.regular), 13, r.x, r.y + 26, desc_w, desc, 4, ctx.col(.muted).alpha(fade));
            chave(ctx, p.dl, .{ .x = r.right() - 44, .y = r.y + 2, .w = 40, .h = 24 }, value.*, fade, @intFromPtr(value) +% k_id);
        }
        p.y += h + 8;
        d.line(p.dl, p.x, p.y - 4, p.x + p.w, p.y - 4, ctx.col(.border).alpha(0.6), 1);
        p.y += 6;
        return mudou;
    }

    /// Botão que anda com o cursor (dois na mesma linha: `lado`).
    pub fn botao(p: *Pg, label: []const u8, tipo: Botao, on: bool) bool {
        const r = p.retBotao(label);
        return botaoEm(p.ctx, p.dl, p.id(), r, label, tipo, on);
    }

    fn retBotao(p: *Pg, label: []const u8) d.Rect {
        const r: d.Rect = .{ .x = p.lado_x orelse p.x, .y = p.y, .w = d.width(p.font(.semibold), 14, label) + 32, .h = 34 };
        if (r.right() > p.x + p.w + 0.5) settings.noteOverflow(label);
        p.lado_x = null;
        p.fim_botao = r.right();
        p.y += 44;
        return r;
    }

    pub fn lado(p: *Pg) void {
        p.y -= 44;
        p.lado_x = p.fim_botao + 8;
    }

    /// Rótulo e caixa de texto. Devolve true com Enter.
    pub fn campo(p: *Pg, label: []const u8, id_z: [*:0]const u8, hint: [*:0]const u8, buf: []u8, on: bool) bool {
        p.cabecalho(label);
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 38 };
        qa.mark(r, "field:{s}", .{label});
        var enter = false;
        if (p.visivel(r.h)) {
            if (!on) c.ImGui_BeginDisabled(true);
            enter = forum.textInput(p.ctx, p.dl, r, id_z, hint, buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
            if (!on) c.ImGui_EndDisabled();
        }
        p.y += r.h + 16;
        return enter;
    }
};

pub const Botao = enum { primario, suave, perigo };

pub fn botaoEm(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, tipo: Botao, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    qa.mark(r, "button:{s}", .{label});
    const radius = @max(ctx.th.radius, 3);
    const fade: f32 = if (on) 1 else 0.45;
    switch (tipo) {
        .primario, .perigo => {
            const base = if (tipo == .perigo) ctx.col(.danger) else ctx.col(.accent);
            d.rect(dl, r, (if (hb.hovered and on) base.mix(d.Rgba.black, 0.12) else base).alpha(fade), radius);
            d.text(dl, ctx.ui.get(.semibold), 14, r.x + (r.w - d.width(ctx.ui.get(.semibold), 14, label)) / 2, d.centerY(r, 14), (if (tipo == .perigo) d.Rgba.white else ctx.col(.accent_text)).alpha(fade), label);
        },
        .suave => {
            d.rect(dl, r, ctx.col(.elevated).mix(ctx.col(.text), if (hb.hovered and on) @as(f32, 0.08) else 0), radius);
            d.border(dl, r, ctx.col(.border).mix(ctx.col(.text), 0.08), radius, 1);
            d.text(dl, ctx.ui.get(.semibold), 14, r.x + (r.w - d.width(ctx.ui.get(.semibold), 14, label)) / 2, d.centerY(r, 14), ctx.col(.text).alpha(fade), label);
        },
    }
    return on and hb.clicked;
}

/// O desenho do interruptor (ligado com o visto, desligado com o x).
pub fn chave(ctx: *d.Ctx, dl: *c.ImDrawList, sw: d.Rect, value: bool, fade: f32, key: usize) void {
    const on = anim.to(anim.id("sv-sw", key), if (value) 1 else 0, 22);
    d.rect(dl, sw, ctx.col(.faint).mix(ctx.col(.accent), on).alpha(fade), sw.h / 2);
    const kx = sw.x + 12 + on * (sw.w - 24);
    const cy = sw.y + sw.h / 2;
    d.circle(dl, kx, cy, sw.h / 2 - 3, d.Rgba.white.alpha(fade));
    const ink = ctx.col(.faint).mix(ctx.col(.accent), on).alpha(fade);
    if (on > 0.5) {
        d.line(dl, kx - 4, cy, kx - 1, cy + 3, ink, 2);
        d.line(dl, kx - 1, cy + 3, kx + 4, cy - 3, ink, 2);
    } else {
        d.line(dl, kx - 3, cy - 3, kx + 3, cy + 3, ink, 2);
        d.line(dl, kx + 3, cy - 3, kx - 3, cy + 3, ink, 2);
    }
}

/// Linha vermelha com o porquê da recusa. Devolve a altura usada.
pub fn falhaLinha(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: f32, y: f32, wd: f32, f: Falha) f32 {
    const e = sv.erro(f.status, f.code);
    var b: [400]u8 = undefined;
    const t = if (f.motivo.len > 0)
        // O que o Discord escreveu (em inglês, como ele manda) diz mais que o código.
        std.fmt.bufPrint(&b, "{s} ({d}): {s}", .{ i18n.tr(e.pt, e.en), f.code, f.motivo.texto() }) catch i18n.tr(e.pt, e.en)
    else if (f.code != 0)
        std.fmt.bufPrint(&b, "{s} ({d})", .{ i18n.tr(e.pt, e.en), f.code }) catch i18n.tr(e.pt, e.en)
    else if (f.status != 0)
        std.fmt.bufPrint(&b, "{s} (HTTP {d})", .{ i18n.tr(e.pt, e.en), f.status }) catch i18n.tr(e.pt, e.en)
    else
        i18n.tr(e.pt, e.en);
    const h = inbox.wrapText(dl, ctx.ui.get(.medium), 13, x, y, wd, t, 3, ctx.col(.danger));
    if (dl != null) qa.mark(.{ .x = x, .y = y, .w = wd, .h = h }, "sv-erro", .{});
    return h;
}

pub const Barra = enum { nada, salvar, desfazer };

/// A barra "Cuidado — há mudanças não salvas!" no pé da página, como no Discord.
pub fn barraSalvar(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, ocupado: bool, falha: ?Falha, valido: bool) Barra {
    const radius = @max(ctx.th.radius + 2, 6);
    d.shadow(dl, r, radius, 14, ctx.col(.shadow));
    d.rect(dl, r, ctx.col(.overlay), radius);
    d.border(dl, r, ctx.col(.border), radius, 1);
    qa.mark(r, "sv-barra", .{});
    const salvar = if (ocupado) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar alterações", "Save Changes");
    const desf = i18n.tr("Redefinir", "Reset");
    const sw = d.width(ctx.ui.get(.semibold), 14, salvar) + 32;
    const sr: d.Rect = .{ .x = r.right() - 12 - sw, .y = r.y + (r.h - 34) / 2, .w = sw, .h = 34 };
    const dw = inbox.buttonWidth(ctx, desf);
    const dr: d.Rect = .{ .x = sr.x - dw - 10, .y = sr.y + 3, .w = dw, .h = 28 };
    const msg_w = dr.x - r.x - 28;
    if (falha) |f| {
        _ = falhaLinha(ctx, dl, r.x + 16, r.y + 8, msg_w, f);
    } else {
        _ = d.textClipped(dl, ctx.ui.get(.medium), 14, r.x + 16, d.centerY(r, 14), ctx.col(.text), if (valido) i18n.tr("Cuidado: há mudanças não salvas!", "Careful — you have unsaved changes!") else i18n.tr("Falta preencher um campo, ou um valor está fora do limite.", "A field is empty or a value is out of range."), msg_w);
    }
    if (inbox.button(ctx, dl, 0x5b01, dr, desf, false) and !ocupado) return .desfazer;
    qa.mark(sr, "sv-salvar", .{});
    if (botaoEm(ctx, dl, 0x5b02, sr, salvar, .primario, !ocupado and valido)) return .salvar;
    return .nada;
}

// --- A tela -------------------------------------------------------------------------------------

fn rotulo(a: Aba) struct { pt: []const u8, en: []const u8 } {
    return switch (a) {
        .visao, .canal_visao => .{ .pt = "Visão geral", .en = "Overview" },
        .cargos => .{ .pt = "Cargos", .en = "Roles" },
        .emojis => .{ .pt = "Emojis", .en = "Emoji" },
        .figurinhas => .{ .pt = "Figurinhas", .en = "Stickers" },
        .webhooks => .{ .pt = "Webhooks", .en = "Webhooks" },
        .sons => .{ .pt = "Mesa de som", .en = "Soundboard" },
        .widget => .{ .pt = "Widget", .en = "Widget" },
        .modelo => .{ .pt = "Modelo do servidor", .en = "Server Template" },
        .vanity => .{ .pt = "Link personalizado", .en = "Custom Invite Link" },
        .seguranca => .{ .pt = "Segurança", .en = "Safety Setup" },
        .comunidade => .{ .pt = "Comunidade", .en = "Community" },
        .boas_vindas => .{ .pt = "Boas-vindas e regras", .en = "Welcome Screen & Rules" },
        .onboarding => .{ .pt = "Perguntas de entrada", .en = "Onboarding" },
        .membros => .{ .pt = "Membros", .en = "Members" },
        .integracoes => .{ .pt = "Integrações", .en = "Integrations" },
        .automod => .{ .pt = "AutoMod", .en = "AutoMod" },
        .convites => .{ .pt = "Convites", .en = "Invites" },
        .auditoria => .{ .pt = "Registro de auditoria", .en = "Audit Log" },
        .banimentos => .{ .pt = "Banimentos", .en = "Bans" },
        .canal_permissoes => .{ .pt = "Permissões", .en = "Permissions" },
        .canal_apagar => .{ .pt = "Excluir canal", .en = "Delete Channel" },
    };
}

pub fn draw(ctx: *d.Ctx) void {
    const k = anim.to(anim.id("sv-tela", 0), if (aberto) 1 else 0, 18);
    defer popup_antes = ctx.st.popup != .none;
    if (!aberto or ctx.pip) return;
    // As Configurações por cima, ou o servidor (ou o canal) sumiu: fecha.
    const g = ctx.store.guild(guild);
    if (ctx.st.settings.open or g == null or (canal != 0 and ctx.store.channel(canal) == null)) return fechar();
    if (!pode(ctx.store, aba)) {
        // Perdeu a permissão desta aba (o cargo mudou): vai para outra, ou fecha.
        const lista: []const Aba = if (canal != 0) &abas_canal else &abas_servidor;
        aba = for (lista) |a| {
            if (a != .banimentos and a != .canal_apagar and pode(ctx.store, a)) break a;
        } else return fechar();
        abriuAba(ctx);
    }

    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    _ = c.ImGui_Begin("##servidor", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved_dl = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved_dl;
    // A caixa de texto da conversa, embaixo desta tela, não pega o teclado ao fechar um popup.
    defer ctx.st.focus_input = false;

    const bg = ctx.col(.surface);
    d.rect(dl, win, (d.Rgba{ .r = bg.r, .g = bg.g, .b = bg.b, .a = @max(bg.a, 0.97) }).alpha(k), 0);
    const side_w = @max(220, win.w * 0.3);
    const side: d.Rect = .{ .x = win.x, .y = win.y, .w = side_w, .h = win.h };
    const sb = ctx.col(.sidebar);
    d.rect(dl, side, (d.Rgba{ .r = sb.r, .g = sb.g, .b = sb.b, .a = @max(sb.a, 0.97) }).alpha(k), 0);
    qa.mark(win, "sv-tela", .{});

    // Menu.
    const fam = ctx.ui;
    const mx = side.right() - 210;
    var y = win.y + 60;
    var hb_buf: [128]u8 = undefined;
    const head: []const u8 = if (canal != 0) blk: {
        const cs = ctx.store.channel(canal).?;
        break :blk std.fmt.bufPrint(&hb_buf, "{s}{s}", .{ if (cs.info.kind == .text or cs.info.kind == .forum) "#" else "", cs.info.name }) catch cs.info.name;
    } else g.?.name;
    var up: [160]u8 = undefined;
    _ = d.textClipped(dl, fam.get(.bold), 11.5, mx + 10, y, ctx.col(.faint), d.upper(&up, d.utf8Prefix(head, 60)), 182);
    y += 24;
    // O menu rola sozinho quando não cabe.
    const menu_r: d.Rect = .{ .x = side.x, .y = y, .w = side.w, .h = win.bottom() - y };
    const mdl = d.beginRegion(ctx, "##sv-menu", menu_r, 0);
    y = c.ImGui_GetCursorScreenPos().y;
    // A aba escolhida: um fundo só, que desliza até a nova, ou cada linha com o dele
    // ("Seleção: Esmaece" em Configurações → Animações). O realce guarda o y da lista
    // (menos o começo dela), então rolar o menu não o faz andar.
    const y0 = y;
    const slide = ctx.st.settings.anim_selecao == 0;
    const sel_bg = ctx.col(.selected).mix(ctx.col(.text), 0.04);
    if (slide) {
        c.ImDrawList_ChannelsSplit(mdl, 2);
        c.ImDrawList_ChannelsSetCurrent(mdl, 1);
        realce_menu.quadro(if (canal != 0) canal else guild, @as(u64, @intFromEnum(aba)) + 1, @intCast(@max(c.ImGui_GetFrameCount(), 0)));
    }
    // A escolhida deste quadro é a de antes do clique (o clique troca a aba no meio da
    // lista; marcar a nova já agora levava o fundo direto até ela, sem deslizar).
    const aba_quadro = aba;
    const lista: []const Aba = if (canal != 0) &abas_canal else &abas_servidor;
    var grupo_antes: ?u8 = null;
    for (lista, 0..) |a, i| {
        if (!pode(ctx.store, a)) continue;
        // Cada grupo depois de uma linha.
        if (grupo_antes != null and grupo_antes.? != grupoDe(a)) {
            y += 6;
            d.line(mdl, mx + 10, y, mx + 192, y, ctx.col(.border), 1);
            y += 10;
        }
        grupo_antes = grupoDe(a);
        const r: d.Rect = .{ .x = mx, .y = y, .w = 192, .h = 32 };
        const hb = d.hit(ctx, 100 + i, r);
        const t = rotulo(a);
        const label = if (a == .canal_apagar and ctx.store.channel(canal).?.info.kind == .category) i18n.tr("Excluir categoria", "Delete Category") else i18n.tr(t.pt, t.en);
        qa.mark(r, "sv-aba:{s}", .{t.pt});
        if (hb.clicked) irPara(ctx, a);
        const sel = aba_quadro == a;
        if (sel and slide) realce_menu.marca(.{ .x = r.x, .y = r.y - y0, .w = r.w, .h = r.h });
        if (sel and !slide) d.rect(mdl, r, sel_bg, ctx.th.radius) else if (hb.hovered and !sel) d.rect(mdl, r, ctx.col(.hover), ctx.th.radius);
        const col = if (a == .canal_apagar) ctx.col(.danger) else if (sel) ctx.col(.text) else ctx.col(.muted);
        const fs = settings.fitSize(fam.get(.medium), 15, 11, label, r.w - 20);
        d.text(mdl, fam.get(if (sel) .semibold else .medium), fs, r.x + 10, d.centerY(r, fs), col, label);
        y += 34;
    }
    if (slide) {
        c.ImDrawList_ChannelsSetCurrent(mdl, 0);
        if (realce_menu.passo(anim.on(.navegacao))) |sr| d.rect(mdl, .{ .x = sr.x, .y = sr.y + y0, .w = sr.w, .h = sr.h }, sel_bg, ctx.th.radius);
        c.ImDrawList_ChannelsMerge(mdl);
    }
    d.endRegion(ctx, y + 20, menu_r.x);

    // Conteúdo.
    const content: d.Rect = .{ .x = side.right(), .y = win.y, .w = win.w - side_w, .h = win.h };
    const cw = @min(740, content.w - 120);
    const area: d.Rect = .{ .x = content.x + 40, .y = content.y + 60 + (1 - k) * 8, .w = @max(cw, 200), .h = content.h - 60 };
    switch (aba) {
        .cargos => cargos.pagina(ctx, dl, area),
        .canal_permissoes => cargos.paginaCanal(ctx, dl, area),
        .visao => geral_ui.pagina(ctx, dl, content, area, visaoGeral),
        .seguranca => geral_ui.pagina(ctx, dl, content, area, geral_ui.seguranca),
        .comunidade => geral_ui.pagina(ctx, dl, content, area, comunidade_ui.paginaComunidade),
        .boas_vindas => rolante(ctx, dl, content, area, comunidade_ui.paginaBoasVindas),
        .onboarding => rolante(ctx, dl, content, area, comunidade_ui.paginaOnboarding),
        .membros => rolante(ctx, dl, content, area, membros_ui.pagina),
        .widget => rolante(ctx, dl, content, area, widget_ui.paginaWidget),
        .vanity => rolante(ctx, dl, content, area, widget_ui.paginaVanity),
        .modelo => rolante(ctx, dl, content, area, widget_ui.paginaModelo),
        .sons => rolante(ctx, dl, content, area, sons_ui.pagina),
        .canal_visao => canalPagina(ctx, dl, content, area),
        .convites => rolante(ctx, dl, content, area, listas.convites),
        .auditoria => rolante(ctx, dl, content, area, listas.auditoria),
        .emojis => rolante(ctx, dl, content, area, listas.emojis),
        .figurinhas => rolante(ctx, dl, content, area, listas.figurinhas),
        .webhooks => rolante(ctx, dl, content, area, webhooks_ui.paginaWebhooks),
        .integracoes => rolante(ctx, dl, content, area, webhooks_ui.paginaIntegracoes),
        .automod => rolante(ctx, dl, content, area, automod_ui.pagina),
        .banimentos, .canal_apagar => {},
    }

    // Fechar (ESC), como nas Configurações.
    const cx = @min(content.x + 40 + cw + 60, win.right() - 40);
    const cr: d.Rect = .{ .x = cx - 18, .y = win.y + 60, .w = 36, .h = 36 };
    const hb = d.hitRaw(ctx, cr);
    qa.mark(cr, "sv-fechar", .{});
    c.ImDrawList_AddCircleEx(dl, d.v(cx, cr.y + 18), 17, (if (hb.hovered) ctx.col(.text) else ctx.col(.muted)).u(), 0, 2, 0);
    const xc = if (hb.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, cx - 6, cr.y + 12, cx + 6, cr.y + 24, xc, 2);
    d.line(dl, cx + 6, cr.y + 12, cx - 6, cr.y + 24, xc, 2);
    const ew = d.width(fam.get(.bold), 12, "ESC");
    d.text(dl, fam.get(.bold), 12, cx - ew / 2, cr.bottom() + 8, ctx.col(.muted), "ESC");
    // (Com "Explicar permissões…" aberta por cima, o Esc é dela.)
    const esc = c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and !dropdown.ownsEsc() and ctx.st.popup == .none and !popup_antes and !@import("permissoes_ver.zig").aberto and !@import("novidades.zig").isOpen();
    if (hb.clicked or esc) fechar();
}

/// Uma página com rolagem: `f` desenha com o cursor de `Pg`.
fn rolante(ctx: *d.Ctx, dl: *c.ImDrawList, content: d.Rect, area: d.Rect, f: *const fn (p: *Pg) void) void {
    c.ImGui_SetCursorScreenPos(d.v(content.x, area.y));
    _ = c.ImGui_BeginChild("##sv-pagina", d.v(content.w, area.h), 0, c.ImGuiWindowFlags_NoBackground);
    const cdl = c.ImGui_GetWindowDrawList();
    const o = c.ImGui_GetCursorScreenPos();
    ctx.dl = cdl;
    var p: Pg = .{ .ctx = ctx, .dl = cdl, .x = area.x, .y = o.y, .w = area.w, .top = area.y, .bottom = area.bottom() };
    f(&p);
    c.ImGui_SetCursorScreenPos(d.v(content.x, p.y + 60));
    c.ImGui_Dummy(d.v(1, 1));
    c.ImGui_EndChild();
    ctx.dl = dl;
}

// --- Visão geral do servidor -------------------------------------------------------------------

fn visaoGeral(p: *Pg) void {
    const ctx = p.ctx;
    const g = ctx.store.guild(guild) orelse return;
    p.titulo(i18n.tr("Visão geral do servidor", "Server Overview"));
    // O ícone, o nome e a descrição; editar abre o diálogo de sempre (ui/edit_place.zig).
    const ir: d.Rect = .{ .x = p.x, .y = p.y, .w = 80, .h = 80 };
    var ub: [192]u8 = undefined;
    var shown = false;
    if (g.icon) |h| switch (ctx.images.getStill(w.cdnUrl(&ub, .guild, g.id, h), 80 * ctx.io.*.DisplayFramebufferScale.x, 80 * ctx.io.*.DisplayFramebufferScale.y)) {
        .ready => |t| {
            @import("embeds.zig").imageCover(p.dl, t, ir, 1, 40, 0);
            shown = true;
        },
        else => {},
    };
    if (!shown) {
        d.circle(p.dl, ir.x + 40, ir.y + 40, 40, ctx.col(.rail).mix(ctx.col(.accent), 0.25));
        const aw = d.width(p.font(.bold), 24, g.acronym);
        d.text(p.dl, p.font(.bold), 24, ir.x + 40 - aw / 2, d.centerY(ir, 24), ctx.col(.text), g.acronym);
    }
    _ = d.textClipped(p.dl, p.font(.bold), 18, ir.right() + 18, ir.y + 10, ctx.col(.text), g.name, p.w - 100);
    const desc = if (g.description.len > 0) g.description else i18n.tr("Sem descrição.", "No description.");
    _ = inbox.wrapText(p.dl, p.font(.regular), 13.5, ir.right() + 18, ir.y + 38, p.w - 100, desc, 2, ctx.col(.muted));
    p.y += 100;
    if (p.botao(i18n.tr("Editar nome, descrição, ícone e banner…", "Edit Name, Description, Icon and Banner…"), .primario, true)) @import("edit_place.zig").open(ctx, guild, false);
    p.divisoria();
    // Atalhos para o que mais se faz por aqui.
    if (euEm(ctx.store, guild).tem(bit.manage_channels)) {
        p.cabecalho(i18n.tr("Canais", "Channels"));
        p.nota(i18n.tr("Crie canais e categorias aqui ou pelo menu de uma categoria. Para editar um canal, clique nele com o botão direito.", "Create channels and categories here or from a category's menu. To edit a channel, right-click it."));
        if (p.botao(i18n.tr("Criar canal…", "Create Channel…"), .suave, true)) dialogos.abrir(ctx, .criar_canal, guild);
        p.lado();
        if (p.botao(i18n.tr("Criar categoria…", "Create Category…"), .suave, true)) dialogos.abrir(ctx, .criar_categoria, guild);
    }
    // Notificações, mensagens do sistema, canal inativo e a barra do impulso.
    geral_ui.secaoVisao(p);
}

// --- Canal: visão geral --------------------------------------------------------------------------

const CanalForm = struct {
    nome: [101]u8 = @splat(0),
    topico: [1025]u8 = @splat(0),
    nsfw: bool = false,
    modo_lento: u32 = 0,
    bitrate: u32 = 64_000,
    limite: u16 = 0,
    tipo: u8 = 0,
};
var canal_base: CanalForm = .{};
var canal_edit: CanalForm = .{};
var canal_info_req: u32 = 0;
var canal_info_ok = false;
var canal_save_req: u32 = 0;
var canal_falha: ?Falha = null;
var canal_de: Id = 0;

fn copia(buf: []u8, s: []const u8) void {
    @memset(buf, 0);
    const head = d.utf8Prefix(s, buf.len - 1);
    @memcpy(buf[0..head.len], head);
}

/// Preenche o formulário com o que o Store sabe e pede o resto (NSFW, taxa de bits, limite).
fn canalCarregar(ctx: *d.Ctx) void {
    const cs = ctx.store.channel(canal) orelse return;
    canal_base = .{};
    copia(&canal_base.nome, cs.info.name);
    copia(&canal_base.topico, cs.info.topic);
    canal_base.modo_lento = cs.info.rate_limit_per_user;
    canal_edit = canal_base;
    canal_falha = null;
    canal_save_req = 0;
    canal_info_ok = false;
    canal_de = canal;
    canal_info_req = novoReq();
    ctx.act(.{ .servidor = .{ .canal = .{ .req = canal_info_req, .channel = canal } } });
}

fn tipoDe(cs: *const types.Channel) sv.TipoCanal {
    return switch (cs.kind) {
        .voice => .voz,
        .category => .categoria,
        .forum => .forum,
        .text => if (canal_edit.tipo == 5) .anuncios else .texto,
    };
}

fn txt(buf: []const u8) []const u8 {
    return std.mem.sliceTo(buf, 0);
}

fn canalPagina(ctx: *d.Ctx, dl: *c.ImDrawList, content: d.Rect, area: d.Rect) void {
    const cs = ctx.store.channel(canal) orelse return;
    if (canal_de != canal) canalCarregar(ctx);
    const info = &cs.info;
    const tipo = tipoDe(info);
    var nb: [256]u8 = undefined;
    const nome = sv.nomeCanal(&nb, tipo, txt(&canal_edit.nome));
    const mudou = !std.mem.eql(u8, nome, txt(&canal_base.nome)) or !std.mem.eql(u8, txt(&canal_edit.topico), txt(&canal_base.topico)) or
        canal_edit.nsfw != canal_base.nsfw or canal_edit.modo_lento != canal_base.modo_lento or canal_edit.bitrate != canal_base.bitrate or canal_edit.limite != canal_base.limite;
    const barra_h: f32 = if (mudou or canal_save_req != 0) 64 else 0;
    const page: d.Rect = .{ .x = area.x, .y = area.y, .w = area.w, .h = area.h - barra_h };

    c.ImGui_SetCursorScreenPos(d.v(content.x, page.y));
    _ = c.ImGui_BeginChild("##sv-canal", d.v(content.w, page.h), 0, c.ImGuiWindowFlags_NoBackground);
    const cdl = c.ImGui_GetWindowDrawList();
    const o = c.ImGui_GetCursorScreenPos();
    ctx.dl = cdl;
    var p: Pg = .{ .ctx = ctx, .dl = cdl, .x = page.x, .y = o.y, .w = page.w, .top = page.y, .bottom = page.bottom() };
    const pode_editar = pode(ctx.store, .canal_visao);
    p.titulo(if (info.kind == .category) i18n.tr("Visão geral da categoria", "Category Overview") else i18n.tr("Visão geral do canal", "Channel Overview"));
    if (!pode_editar) p.nota(i18n.tr("Você pode mexer nas permissões deste canal, mas não no resto.", "You can change this channel's permissions, but not the rest."));
    _ = p.campo(if (info.kind == .category) i18n.tr("Nome da categoria", "Category name") else i18n.tr("Nome do canal", "Channel name"), "##sv-canal-nome", i18n.trZ("Nome", "Name").ptr, &canal_edit.nome, pode_editar);
    if (tipo == .texto or tipo == .anuncios) {
        // Como o Discord guarda: o nome aparece já em minúsculas e com hífens.
        if (!std.mem.eql(u8, nome, std.mem.trim(u8, txt(&canal_edit.nome), " "))) {
            var sb: [300]u8 = undefined;
            p.y -= 10;
            p.nota(i18n.fmt(&sb, "Vai ficar: #{s}", "Will be saved as: #{s}", .{nome}));
        }
    }
    if (info.kind == .text or info.kind == .forum) {
        const lim: usize = if (info.kind == .forum) sv.max_topico_forum else sv.max_topico;
        _ = p.campo(if (info.kind == .forum) i18n.tr("Diretrizes do post", "Post guidelines") else i18n.tr("Tópico do canal", "Channel topic"), "##sv-canal-topico", i18n.trZ("Diga a todos como usar este canal", "Let everyone know how to use this channel").ptr, canal_edit.topico[0..@min(canal_edit.topico.len, lim + 1)], pode_editar);
    }
    if (info.kind != .category) {
        p.cabecalho(i18n.tr("Modo lento", "Slowmode"));
        modoLento(&p, pode_editar);
        p.nota(i18n.tr("Cada pessoa só manda outra mensagem depois desse tempo, a não ser quem pode gerenciar o canal ou as mensagens.", "Members can only send one message per this interval, unless they can manage the channel or messages."));
        p.divisoria();
    }
    if (!canal_info_ok) {
        if (canal_info_req != 0) {
            w.typingDots(p.dl, p.x + 20, p.y + 10, ctx.col(.muted), ctx.now_ms);
            p.y += 30;
        } else p.nota(i18n.tr("Não consegui ler o resto das configurações deste canal.", "Couldn't load the rest of this channel's settings."));
    } else {
        if (info.kind != .category) _ = p.interruptor(i18n.tr("Canal com restrição de idade", "Age-Restricted Channel"), i18n.tr("Quem entra precisa confirmar que tem idade para ver o conteúdo.", "Users will need to confirm they are of legal age to view the content in this channel."), &canal_edit.nsfw, pode_editar);
        if (info.kind == .voice) {
            p.cabecalho(i18n.tr("Taxa de bits", "Bitrate"));
            var bb: [32]u8 = undefined;
            const kbps: f32 = @floatFromInt(canal_edit.bitrate / 1000);
            var v = kbps;
            if (deslizar(&p, &v, 8, 384, std.fmt.bufPrint(&bb, "{d} kbps", .{canal_edit.bitrate / 1000}) catch "", pode_editar)) canal_edit.bitrate = @as(u32, @intFromFloat(@round(v))) * 1000;
            if (canal_edit.bitrate > sv.max_bitrate_sem_impulso) p.nota(i18n.tr("Acima de 96 kbps só com impulso no servidor (nível 1: 128, nível 2: 256, nível 3: 384).", "Above 96 kbps needs server boosts (level 1: 128, level 2: 256, level 3: 384)."));
            p.cabecalho(i18n.tr("Limite de pessoas", "User limit"));
            var lb: [48]u8 = undefined;
            var lv: f32 = @floatFromInt(canal_edit.limite);
            const ltxt = if (canal_edit.limite == 0) i18n.tr("Sem limite", "No limit") else std.fmt.bufPrint(&lb, "{d}", .{canal_edit.limite}) catch "";
            if (deslizar(&p, &lv, 0, 99, ltxt, pode_editar)) canal_edit.limite = @intFromFloat(@round(lv));
        }
    }
    c.ImGui_SetCursorScreenPos(d.v(content.x, p.y + 60));
    c.ImGui_Dummy(d.v(1, 1));
    c.ImGui_EndChild();
    ctx.dl = dl;

    if (barra_h == 0) return;
    const br: d.Rect = .{ .x = area.x - 10, .y = area.bottom() - barra_h + 6, .w = area.w + 20, .h = 52 };
    const valido = caracteresOk(nome, 1, sv.max_nome);
    switch (barraSalvar(ctx, dl, br, canal_save_req != 0, canal_falha, valido)) {
        .nada => {},
        .desfazer => {
            canal_edit = canal_base;
            canal_falha = null;
        },
        .salvar => {
            var e: sv.CanalEdicao = .{};
            if (!std.mem.eql(u8, nome, txt(&canal_base.nome))) e.nome = ca.dupe(u8, nome) catch null;
            if (!std.mem.eql(u8, txt(&canal_edit.topico), txt(&canal_base.topico))) e.topico = ca.dupe(u8, std.mem.trim(u8, txt(&canal_edit.topico), " \t\r\n")) catch null;
            if (canal_edit.nsfw != canal_base.nsfw) e.nsfw = canal_edit.nsfw;
            if (canal_edit.modo_lento != canal_base.modo_lento) e.modo_lento = canal_edit.modo_lento;
            if (canal_edit.bitrate != canal_base.bitrate) e.bitrate = canal_edit.bitrate;
            if (canal_edit.limite != canal_base.limite) e.limite = canal_edit.limite;
            if (e.vazia()) return;
            // O que o Discord vai guardar: o nome já normalizado.
            copia(&canal_edit.nome, nome);
            canal_falha = null;
            canal_save_req = novoReq();
            ctx.act(.{ .servidor = .{ .editar_canal = .{ .req = canal_save_req, .channel = canal, .e = e } } });
        },
    }
}

fn caracteresOk(s: []const u8, min: usize, max: usize) bool {
    const n = sv.caracteres(s);
    return n >= min and n <= max;
}

/// Os prazos do modo lento, em fichas.
fn modoLento(p: *Pg, on: bool) void {
    const ctx = p.ctx;
    var x = p.x;
    for (sv.modos_lentos, 0..) |s, i| {
        var b: [32]u8 = undefined;
        const t: []const u8 = if (s == 0) i18n.tr("Desligado", "Off") else if (s < 60) std.fmt.bufPrint(&b, "{d}s", .{s}) catch "" else if (s < 3600) std.fmt.bufPrint(&b, "{d}m", .{s / 60}) catch "" else std.fmt.bufPrint(&b, "{d}h", .{s / 3600}) catch "";
        const cw = d.width(ctx.ui.get(.medium), 12.5, t) + 20;
        if (x + cw > p.x + p.w) {
            x = p.x;
            p.y += 34;
        }
        const r: d.Rect = .{ .x = x, .y = p.y, .w = cw, .h = 28 };
        qa.mark(r, "sv-lento:{d}", .{s});
        if (p.visivel(r.h)) {
            if (!on) c.ImGui_BeginDisabled(true);
            if (invites.chip(ctx, p.dl, 0x5c00 + i, r, t, canal_edit.modo_lento == s) and on) canal_edit.modo_lento = s;
            if (!on) c.ImGui_EndDisabled();
        }
        x += cw + 6;
    }
    p.y += 40;
}

/// Controle deslizante; devolve true se o valor mudou.
pub fn deslizar(p: *Pg, value: *f32, min: f32, max: f32, label: []const u8, on: bool) bool {
    const ctx = p.ctx;
    const tr: d.Rect = .{ .x = p.x + 6, .y = p.y + 8, .w = p.w - 120, .h = 8 };
    const hr: d.Rect = .{ .x = tr.x - 8, .y = tr.y - 10, .w = tr.w + 16, .h = 28 };
    const hb = d.hit(ctx, p.id(), hr);
    qa.mark(hr, "sv-slider:{s}", .{label});
    const antes = value.*;
    if (hb.held and on) value.* = min + std.math.clamp((ctx.mouse.x - tr.x) / tr.w, 0, 1) * (max - min);
    const k = std.math.clamp((value.* - min) / (max - min), 0, 1);
    const fade: f32 = if (on) 1 else 0.45;
    d.rect(p.dl, tr, ctx.col(.elevated).mix(ctx.col(.text), 0.08).alpha(fade), 4);
    d.rect(p.dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, ctx.col(.accent).alpha(fade), 4);
    d.rect(p.dl, .{ .x = tr.x + tr.w * k - 6, .y = tr.y - 8, .w = 12, .h = 24 }, d.Rgba.white.alpha(fade), 3);
    _ = d.textClipped(p.dl, p.font(.semibold), 14, tr.right() + 22, tr.y - 5, ctx.col(.muted), label, 100);
    p.y += 40;
    return value.* != antes;
}
