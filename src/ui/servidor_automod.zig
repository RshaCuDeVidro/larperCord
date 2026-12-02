//! A aba AutoMod das configurações do servidor: as regras (GET
//! /guilds/{id}/auto-moderation/rules), ligar e desligar cada uma num clique, criar uma
//! de cada tipo (até o limite do Discord) e o editor: o que dispara (palavras, expressões
//! regulares e exceções; spam; listas prontas; menções em excesso; perfil de quem entra),
//! as ações (bloquear com mensagem própria, alerta num canal, castigo com prazo,
//! quarentena) e quem fica de fora (cargos e canais). Os limites e o corpo do pedido são
//! de core/automod.zig; o que o Discord recusar aparece com o porquê dele. Só com
//! "Gerenciar servidor" (a aba nem aparece sem).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const invites = @import("invites.zig");
const dropdown = @import("dropdown.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const am = sv.automod;
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

// --- A lista ----------------------------------------------------------------------------------

var lista: []am.Regra = &.{};
var lista_guild: Id = 0;
var lista_req: u32 = 0;
var carregou = false;
var falhou = false;
/// Pedidos de ligar/desligar em andamento (um por vez) e o de apagar.
var ligar_req: u32 = 0;
var ligar_id: Id = 0;

pub fn limpar() void {
    am.freeRegras(ca, lista);
    lista = &.{};
    lista_guild = 0;
    lista_req = 0;
    carregou = false;
    falhou = false;
    ligar_req = 0;
    fecharEditor();
}

pub fn carregar(ctx: *d.Ctx) void {
    lista_req = ui.novoReq();
    lista_guild = ui.guild;
    falhou = false;
    ctx.act(.{ .servidor = .{ .regras = .{ .req = lista_req, .guild = ui.guild } } });
}

/// A lista chegou (true = era nossa; a lista passa para cá).
pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .regras => |x| {
            if (x.req != lista_req) return false;
            lista_req = 0;
            am.freeRegras(ca, lista);
            lista = x.list;
            carregou = x.ok;
            falhou = !x.ok;
            return true;
        },
        else => return false,
    }
}

pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0) return false;
    if (f.req == ligar_req) {
        ligar_req = 0;
        if (f.ok) {
            for (lista) |*r| if (r.id == ligar_id) {
                r.ligada = !r.ligada;
            };
        } else erroToast(st, f, now_ms);
        return true;
    }
    if (f.req == salvar_req) {
        salvar_req = 0;
        if (f.ok) {
            st.showToast(now_ms, false, "regra salva", "rule saved", .{});
            fecharEditor();
            recarregar = true;
        } else falha = ui.Falha.de(f);
        return true;
    }
    if (f.req == apagar_req) {
        apagar_req = 0;
        if (f.ok) {
            st.showToast(now_ms, false, "regra excluída", "rule deleted", .{});
            fecharEditor();
            recarregar = true;
        } else falha = ui.Falha.de(f);
        return true;
    }
    return false;
}

fn erroToast(st: *State, f: sv.Feito, now_ms: i64) void {
    const e = sv.erro(f.status, f.code);
    st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
}

/// Depois de salvar ou apagar, a lista vem de novo do Discord.
var recarregar = false;

fn nomeGatilho(g: am.Gatilho) struct { pt: []const u8, en: []const u8 } {
    return switch (g) {
        .palavras => .{ .pt = "Palavras personalizadas", .en = "Custom Keywords" },
        .spam => .{ .pt = "Conteúdo de spam", .en = "Spam Content" },
        .predefinidas => .{ .pt = "Listas prontas de palavras", .en = "Commonly Flagged Words" },
        .mencoes => .{ .pt = "Menções em excesso", .en = "Mention Spam" },
        .perfil => .{ .pt = "Nomes e perfis de membros", .en = "Member Profile Names" },
    };
}

fn descGatilho(g: am.Gatilho) struct { pt: []const u8, en: []const u8 } {
    return switch (g) {
        .palavras => .{ .pt = "Bloqueia mensagens com as palavras ou expressões que você escolher (até 6 regras).", .en = "Blocks messages with the words or expressions you choose (up to 6 rules)." },
        .spam => .{ .pt = "Bloqueia mensagens que o Discord acha que são spam.", .en = "Blocks messages Discord thinks are spam." },
        .predefinidas => .{ .pt = "Palavrões, conteúdo sexual e ofensas, nas listas do Discord.", .en = "Profanity, sexual content and slurs, from Discord's lists." },
        .mencoes => .{ .pt = "Mensagens com menções demais, e a proteção contra raid de menções.", .en = "Messages with too many mentions, and mention raid protection." },
        .perfil => .{ .pt = "Nome, apelido e \"sobre mim\" de quem entra ou muda o perfil.", .en = "Names, nicknames and bios of members who join or update their profile." },
    };
}

const gatilhos = [_]am.Gatilho{ .palavras, .spam, .predefinidas, .mencoes, .perfil };

pub fn pagina(p: *ui.Pg) void {
    const ctx = p.ctx;
    if (lista_guild != ui.guild) limpar();
    if (recarregar and lista_req == 0) {
        recarregar = false;
        carregar(ctx);
    }
    if (editando) return editor(p);
    p.titulo(i18n.tr("AutoMod", "AutoMod"));
    p.nota(i18n.tr("Regras que o Discord aplica sozinho: bloqueiam mensagens, avisam a moderação num canal ou castigam quem passa do limite, mesmo com ninguém online.", "Rules Discord enforces on its own: they block messages, alert moderators in a channel or time out members, even with nobody online."));
    if (!carregou) {
        if (falhou) {
            p.nota(i18n.tr("Não consegui ler as regras.", "Couldn't load the rules."));
            if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, lista_req == 0)) carregar(ctx);
        } else {
            w.typingDots(p.dl, p.x + 20, p.y + 10, ctx.col(.muted), ctx.now_ms);
            p.y += 30;
        }
        return;
    }
    // Criar: um botão por tipo, apagado quando o servidor já tem o máximo daquele.
    p.cabecalho(i18n.tr("Criar regra", "Create Rule"));
    for (gatilhos) |g| {
        const cheio = am.contar(lista, g, 0) >= g.maximo();
        const t = nomeGatilho(g);
        const dsc = descGatilho(g);
        const h: f32 = 56;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
        p.y += h + 6;
        if (!p.visivel(h)) continue;
        const hb = d.hit(ctx, 0x6c00 + @as(usize, @intFromEnum(g)), r);
        qa.mark(r, "sv-automod-criar:{s}", .{@tagName(g)});
        d.rect(p.dl, r, if (hb.hovered and !cheio) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), ctx.th.radius);
        const fade: f32 = if (cheio) 0.5 else 1;
        _ = d.textClipped(p.dl, p.font(.semibold), 15, r.x + 14, r.y + 8, ctx.col(.text).alpha(fade), i18n.tr(t.pt, t.en), r.w - 120);
        _ = d.textClipped(p.dl, p.font(.regular), 12.5, r.x + 14, r.y + 31, ctx.col(.muted).alpha(fade), if (cheio) i18n.tr("O servidor já tem o máximo de regras deste tipo.", "The server already has the most rules of this kind.") else i18n.tr(dsc.pt, dsc.en), r.w - 120);
        const bl = i18n.tr("Criar", "Create");
        const bw = d.width(p.font(.semibold), 14, bl) + 28;
        const br: d.Rect = .{ .x = r.right() - bw - 10, .y = r.y + 11, .w = bw, .h = 34 };
        if (ui.botaoEm(ctx, p.dl, 0x6c08 + @as(usize, @intFromEnum(g)), br, bl, .suave, !cheio) or (hb.clicked and !cheio)) abrirNova(g);
    }
    p.divisoria();
    p.cabecalho(i18n.tr("Regras", "Rules"));
    if (lista.len == 0) p.nota(i18n.tr("Nenhuma regra ainda.", "No rules yet."));
    for (lista, 0..) |*r, i| linhaRegra(p, r, i);
}

fn resumo(buf: []u8, r: *const am.Regra) []const u8 {
    var wr = std.Io.Writer.fixed(buf);
    const t = nomeGatilho(r.gatilho);
    wr.print("{s}", .{i18n.tr(t.pt, t.en)}) catch {};
    if (r.gatilho.temPalavras()) wr.print(" · {d} {s}", .{ r.palavras.len + r.regex.len, i18n.tr("termos", "terms") }) catch {};
    if (r.gatilho == .mencoes) wr.print(" · {d}+ {s}", .{ r.limite_mencoes, i18n.tr("menções", "mentions") }) catch {};
    for (r.acoes) |a| {
        const lbl = switch (a.tipo) {
            .bloquear => i18n.tr("bloqueia", "blocks"),
            .alerta => i18n.tr("avisa", "alerts"),
            .castigo => i18n.tr("castiga", "times out"),
            .quarentena => i18n.tr("quarentena", "quarantines"),
        };
        wr.print(" · {s}", .{lbl}) catch {};
    }
    return wr.buffered();
}

fn linhaRegra(p: *ui.Pg, r: *const am.Regra, i: usize) void {
    const ctx = p.ctx;
    const h: f32 = 60;
    const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
    p.y += h + 6;
    if (!p.visivel(h)) return;
    qa.mark(row, "sv-regra:{s}", .{r.nome});
    d.rect(p.dl, row, ctx.col(.rail).alpha(0.5), ctx.th.radius);
    d.border(p.dl, row, ctx.col(.border), ctx.th.radius, 1);
    _ = d.textClipped(p.dl, p.font(.semibold), 15, row.x + 14, row.y + 9, ctx.col(.text), r.nome, row.w - 200);
    var rb: [200]u8 = undefined;
    _ = d.textClipped(p.dl, p.font(.regular), 12.5, row.x + 14, row.y + 33, ctx.col(.muted), resumo(&rb, r), row.w - 200);
    // Ligar e desligar na hora, como no Discord.
    const sw: d.Rect = .{ .x = row.right() - 54, .y = row.y + (h - 24) / 2, .w = 40, .h = 24 };
    const shb = d.hit(ctx, 0x6c40 + i, sw);
    if (r.ligada) qa.mark(sw, "toggle:{s}", .{r.nome}) else qa.mark(sw, "toggle-off:{s}", .{r.nome});
    const ocupado = ligar_req != 0;
    if (shb.clicked and !ocupado) {
        ligar_req = ui.novoReq();
        ligar_id = r.id;
        ctx.act(.{ .servidor = .{ .ligar_regra = .{ .req = ligar_req, .guild = ui.guild, .rule = r.id, .on = !r.ligada } } });
    }
    ui.chave(ctx, p.dl, sw, r.ligada, if (ocupado and ligar_id == r.id) 0.5 else 1, 0x6c40 + i);
    const el = i18n.tr("Editar", "Edit");
    const ew = d.width(p.font(.semibold), 14, el) + 28;
    const er: d.Rect = .{ .x = sw.x - ew - 14, .y = row.y + (h - 34) / 2, .w = ew, .h = 34 };
    if (ui.botaoEm(ctx, p.dl, 0x6c80 + i, er, el, .suave, true)) abrirEditar(r);
}

// --- O editor --------------------------------------------------------------------------------

var editando = false;
var base: am.Regra = .{};
var nome_buf: [am.max_nome * 4 + 1]u8 = @splat(0);
var palavras_buf: [16 * 1024]u8 = @splat(0);
var regex_buf: [am.max_regex * (am.max_regex_len + 1) + 1]u8 = @splat(0);
var permitidas_buf: [16 * 1024]u8 = @splat(0);
var msg_buf: [am.max_mensagem * 4 + 1]u8 = @splat(0);
var gatilho: am.Gatilho = .palavras;
var ligada = true;
var listas: u8 = 0;
var limite_mencoes: f32 = 20;
var anti_raid = false;
var com_bloquear = false;
var com_alerta = false;
var canal_alerta: Id = 0;
var com_castigo = false;
var castigo_s: u32 = 60;
var com_quarentena = false;
var cargos: std.ArrayList(Id) = .empty;
var canais: std.ArrayList(Id) = .empty;
var salvar_req: u32 = 0;
var apagar_req: u32 = 0;
/// "Excluir" pede um segundo clique.
var apagar_confirma = false;
var falha: ?ui.Falha = null;
var canal_key: u8 = 0;
var cargo_key: u8 = 0;
var isento_key: u8 = 0;

fn fecharEditor() void {
    editando = false;
    base.deinit(ca);
    base = .{};
    cargos.clearRetainingCapacity();
    canais.clearRetainingCapacity();
    salvar_req = 0;
    apagar_req = 0;
    apagar_confirma = false;
    falha = null;
    dropdown.close();
}

fn copia(buf: []u8, s: []const u8) void {
    @memset(buf, 0);
    const head = d.utf8Prefix(s, buf.len - 1);
    @memcpy(buf[0..head.len], head);
}

fn abrirNova(g: am.Gatilho) void {
    fecharEditor();
    editando = true;
    gatilho = g;
    const t = nomeGatilho(g);
    copia(&nome_buf, i18n.tr(t.pt, t.en));
    @memset(&palavras_buf, 0);
    @memset(&regex_buf, 0);
    @memset(&permitidas_buf, 0);
    @memset(&msg_buf, 0);
    ligada = true;
    listas = if (g == .predefinidas) am.bitLista(.palavroes) | am.bitLista(.sexual) | am.bitLista(.ofensas) else 0;
    limite_mencoes = 20;
    anti_raid = g == .mencoes;
    com_bloquear = g != .perfil;
    com_quarentena = g == .perfil;
    com_alerta = false;
    canal_alerta = 0;
    com_castigo = false;
    castigo_s = 60;
}

fn abrirEditar(r: *const am.Regra) void {
    fecharEditor();
    base = am.copiar(ca, r) catch return;
    editando = true;
    gatilho = r.gatilho;
    copia(&nome_buf, r.nome);
    var b: [16 * 1024]u8 = undefined;
    copia(&palavras_buf, am.juntar(&b, r.palavras, false));
    copia(&regex_buf, am.juntar(&b, r.regex, true));
    copia(&permitidas_buf, am.juntar(&b, r.permitidas, false));
    ligada = r.ligada;
    listas = r.listas;
    limite_mencoes = @floatFromInt(@max(r.limite_mencoes, 1));
    anti_raid = r.anti_raid;
    com_bloquear = r.acao(.bloquear) != null;
    copia(&msg_buf, if (r.acao(.bloquear)) |a| a.texto else "");
    com_alerta = r.acao(.alerta) != null;
    canal_alerta = if (r.acao(.alerta)) |a| a.canal else 0;
    com_castigo = r.acao(.castigo) != null;
    castigo_s = if (r.acao(.castigo)) |a| a.segundos else 60;
    com_quarentena = r.acao(.quarentena) != null;
    cargos.appendSlice(ca, r.cargos_isentos) catch {};
    canais.appendSlice(ca, r.canais_isentos) catch {};
}

fn txt(buf: []const u8) []const u8 {
    return std.mem.sliceTo(buf, 0);
}

/// A regra do formulário, com o alocador dado (uma arena por quadro, ou o c_allocator
/// para o pedido).
fn montar(gpa: std.mem.Allocator) !am.Regra {
    var r: am.Regra = .{ .id = base.id, .criador = base.criador, .gatilho = gatilho, .ligada = ligada };
    errdefer r.deinit(gpa);
    r.nome = try gpa.dupe(u8, std.mem.trim(u8, txt(&nome_buf), " \t\r\n"));
    if (gatilho.temPalavras()) {
        r.palavras = try am.separar(gpa, txt(&palavras_buf), false);
        r.regex = try am.separar(gpa, txt(&regex_buf), true);
    }
    if (gatilho.temPermitidas()) r.permitidas = try am.separar(gpa, txt(&permitidas_buf), false);
    if (gatilho == .predefinidas) r.listas = listas;
    if (gatilho == .mencoes) {
        r.limite_mencoes = @intFromFloat(std.math.clamp(@round(limite_mencoes), 1, am.max_mencoes));
        r.anti_raid = anti_raid;
    }
    var acoes: std.ArrayList(am.Acao) = .empty;
    errdefer acoes.deinit(gpa);
    if (com_bloquear and gatilho.aceita(.bloquear)) {
        const m = std.mem.trim(u8, txt(&msg_buf), " \t\r\n");
        try acoes.append(gpa, .{ .tipo = .bloquear, .texto = if (m.len > 0) try gpa.dupe(u8, m) else "" });
    }
    if (com_alerta) try acoes.append(gpa, .{ .tipo = .alerta, .canal = canal_alerta });
    if (com_castigo and gatilho.aceita(.castigo)) try acoes.append(gpa, .{ .tipo = .castigo, .segundos = castigo_s });
    if (com_quarentena and gatilho.aceita(.quarentena)) try acoes.append(gpa, .{ .tipo = .quarentena });
    r.acoes = try acoes.toOwnedSlice(gpa);
    if (cargos.items.len > 0) r.cargos_isentos = try gpa.dupe(Id, cargos.items);
    if (canais.items.len > 0) r.canais_isentos = try gpa.dupe(Id, canais.items);
    return r;
}

fn nomeCanal(ctx: *d.Ctx, buf: []u8, id: Id) []const u8 {
    const cs = ctx.store.channel(id) orelse return std.fmt.bufPrint(buf, "#{d}", .{id}) catch "?";
    const pre: []const u8 = if (cs.info.kind == .text or cs.info.kind == .forum) "#" else "";
    return std.fmt.bufPrint(buf, "{s}{s}", .{ pre, d.utf8Prefix(cs.info.name, 60) }) catch cs.info.name;
}

fn editor(p: *ui.Pg) void {
    const ctx = p.ctx;
    if (p.botao(i18n.tr("← Regras", "← Rules"), .suave, salvar_req == 0 and apagar_req == 0)) return fecharEditor();
    const t = nomeGatilho(gatilho);
    var tb: [200]u8 = undefined;
    p.titulo(if (base.id == 0) i18n.fmt(&tb, "Nova regra: {s}", "New Rule: {s}", .{i18n.tr(t.pt, t.en)}) else i18n.fmt(&tb, "Editar regra: {s}", "Edit Rule: {s}", .{i18n.tr(t.pt, t.en)}));
    _ = p.campo(i18n.tr("Nome da regra", "Rule name"), "##sv-am-nome", i18n.trZ("Nome", "Name").ptr, &nome_buf, true);
    _ = p.interruptor(i18n.tr("Regra ligada", "Rule enabled"), "", &ligada, true);

    // O que dispara.
    p.cabecalho(i18n.tr("Quando", "Trigger"));
    switch (gatilho) {
        .palavras, .perfil => {
            _ = p.campo(i18n.tr("Palavras (separadas por vírgula)", "Keywords (comma-separated)"), "##sv-am-palavras", i18n.trZ("pix grátis, *golpe*, nitro de graça", "free nitro, *scam*, steam gift").ptr, &palavras_buf, true);
            p.y -= 10;
            p.nota(i18n.tr("Até 1000, cada uma com até 60 caracteres. Use * para pegar o começo ou o fim de outras palavras (*golpe*).", "Up to 1000, each up to 60 characters. Use * to match parts of other words (*scam*)."));
            p.cabecalho(i18n.tr("Expressões regulares (uma por linha)", "Regular expressions (one per line)"));
            const rr: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 84 };
            qa.mark(rr, "field:Expressões regulares", .{});
            if (p.visivel(rr.h)) {
                d.rect(p.dl, rr, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2));
                c.ImGui_PushFontFloat(ctx.mono.get(.regular), 13);
                c.ImGui_SetCursorScreenPos(d.v(rr.x + 6, rr.y + 6));
                _ = c.ImGui_InputTextMultilineEx("##sv-am-regex", &regex_buf, regex_buf.len, d.v(rr.w - 12, rr.h - 12), 0, null, null);
                c.ImGui_PopFont();
            }
            p.y += rr.h + 6;
            p.nota(i18n.tr("Até 10, cada uma com até 260 caracteres (no formato do Rust, que o Discord usa).", "Up to 10, each up to 260 characters (Rust syntax, which Discord uses)."));
        },
        .predefinidas => {
            var on = listas & am.bitLista(.palavroes) != 0;
            if (p.interruptor(i18n.tr("Palavrões", "Profanity"), "", &on, true)) listas ^= am.bitLista(.palavroes);
            on = listas & am.bitLista(.sexual) != 0;
            if (p.interruptor(i18n.tr("Conteúdo sexual", "Sexual Content"), "", &on, true)) listas ^= am.bitLista(.sexual);
            on = listas & am.bitLista(.ofensas) != 0;
            if (p.interruptor(i18n.tr("Ofensas", "Slurs"), "", &on, true)) listas ^= am.bitLista(.ofensas);
        },
        .mencoes => {
            var lb: [48]u8 = undefined;
            _ = ui.deslizar(p, &limite_mencoes, 1, am.max_mencoes, i18n.fmt(&lb, "{d} menções", "{d} mentions", .{@as(u32, @intFromFloat(@round(limite_mencoes)))}), true);
            p.nota(i18n.tr("Uma mensagem com esse tanto de menções diferentes (pessoas e cargos), ou mais, dispara a regra.", "A message with this many unique mentions (members and roles), or more, triggers the rule."));
            _ = p.interruptor(i18n.tr("Proteção contra raid de menções", "Mention raid protection"), i18n.tr("Pega quando muita gente começa a mencionar de repente.", "Catches sudden waves of mention spam."), &anti_raid, true);
        },
        .spam => p.nota(i18n.tr("O Discord decide o que é spam: não há o que configurar aqui.", "Discord decides what is spam: there's nothing to set here.")),
    }
    if (gatilho.temPermitidas()) {
        _ = p.campo(i18n.tr("Exceções (palavras permitidas, por vírgula)", "Allowed words (comma-separated)"), "##sv-am-permitidas", i18n.trZ("pixel, steam deck", "pixel, steam deck").ptr, &permitidas_buf, true);
        p.y -= 10;
        p.nota(if (gatilho == .predefinidas) i18n.tr("Até 1000.", "Up to 1000.") else i18n.tr("Até 100.", "Up to 100."));
    }
    p.divisoria();

    // As ações.
    p.cabecalho(i18n.tr("Então", "Actions"));
    if (gatilho.aceita(.bloquear)) {
        _ = p.interruptor(i18n.tr("Bloquear a mensagem", "Block message"), i18n.tr("A mensagem não é enviada; quem escreveu vê o aviso abaixo (ou o padrão do Discord).", "The message isn't sent; the author sees the notice below (or Discord's default)."), &com_bloquear, true);
        if (com_bloquear) {
            _ = p.campo(i18n.tr("Mensagem de bloqueio (opcional)", "Custom block message (optional)"), "##sv-am-msg", i18n.trZ("Até 150 caracteres", "Up to 150 characters").ptr, &msg_buf, true);
        }
    }
    if (gatilho.aceita(.quarentena)) {
        _ = p.interruptor(i18n.tr("Bloquear a pessoa de interagir", "Block member from interacting"), i18n.tr("Ela não manda mensagens, não entra em calls nem reage até mudar o perfil.", "They can't message, join voice or react until they change their profile."), &com_quarentena, true);
    }
    _ = p.interruptor(i18n.tr("Mandar um alerta", "Send an alert"), i18n.tr("Um aviso com a mensagem e quem mandou, num canal da moderação.", "A notice with the message and its author, in a moderators' channel."), &com_alerta, true);
    if (com_alerta) canalAlerta(p);
    if (gatilho.aceita(.castigo)) {
        _ = p.interruptor(i18n.tr("Castigar quem mandou", "Time out member"), i18n.tr("Precisa de \"Castigar membros\" (e o Discord só aceita nas regras de palavras e de menções).", "Needs \"Timeout Members\" (and Discord only allows it on keyword and mention rules)."), &com_castigo, true);
        if (com_castigo) prazos(p);
    }
    p.divisoria();

    // Quem fica de fora.
    p.cabecalho(i18n.tr("Isentos", "Exemptions"));
    isentos(p);
    p.divisoria();

    // Validar antes de mandar, salvar e excluir.
    var arena = std.heap.ArenaAllocator.init(ca);
    defer arena.deinit();
    const atual = montar(arena.allocator()) catch return;
    const problema = am.validar(&atual, am.contar(lista, gatilho, base.id));
    if (problema) |pr| {
        const tx = pr.texto();
        const h = inbox.wrapText(p.dl, p.font(.medium), 13.5, p.x, p.y, p.w, i18n.tr(tx.pt, tx.en), 3, ctx.col(.danger));
        qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = h }, "sv-automod-problema", .{});
        p.y += h + 10;
    }
    if (falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 10;
    const ocupado = salvar_req != 0 or apagar_req != 0;
    const sl = if (salvar_req != 0) i18n.tr("Salvando…", "Saving…") else if (base.id == 0) i18n.tr("Criar regra", "Create Rule") else i18n.tr("Salvar alterações", "Save Changes");
    if (p.botao(sl, .primario, !ocupado and problema == null)) {
        if (montar(ca)) |r| {
            falha = null;
            salvar_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .salvar_regra = .{ .req = salvar_req, .guild = ui.guild, .regra = r } } });
        } else |_| {}
    }
    if (base.id != 0) {
        p.lado();
        const al = if (apagar_req != 0) i18n.tr("Excluindo…", "Deleting…") else if (apagar_confirma) i18n.tr("Clique de novo para excluir", "Click again to delete") else i18n.tr("Excluir regra", "Delete Rule");
        if (p.botao(al, .perigo, !ocupado)) {
            if (!apagar_confirma) apagar_confirma = true else {
                apagar_req = ui.novoReq();
                falha = null;
                ctx.act(.{ .servidor = .{ .apagar_regra = .{ .req = apagar_req, .guild = ui.guild, .rule = base.id } } });
            }
        }
    }
}

/// O canal do alerta: um seletor com os canais de texto do servidor.
fn canalAlerta(p: *ui.Pg) void {
    const ctx = p.ctx;
    var nb: [80]u8 = undefined;
    const lbl = if (canal_alerta != 0) nomeCanal(ctx, &nb, canal_alerta) else i18n.tr("Escolher canal…", "Pick a channel…");
    const ar: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(320, p.w), .h = 34 };
    p.y += 44;
    qa.mark(ar, "sv-automod-canal", .{});
    if (ui.botaoEm(ctx, p.dl, 0x6cc0, ar, lbl, .suave, true)) dropdown.toggle(@intFromPtr(&canal_key));
    var ids: [256]Id = undefined;
    var n: usize = 0;
    for (ctx.store.channelsOf(ui.guild)) |id| if (ctx.store.channel(id)) |cs| if (cs.info.kind == .text and n < ids.len) {
        ids[n] = id;
        n += 1;
    };
    if (dropdown.begin(ctx, @intFromPtr(&canal_key), ar, @max(ar.w, 240), @as(f32, @floatFromInt(@max(n, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (ids[0..n]) |id| {
            const row = dd.row(30, id == canal_alerta);
            qa.mark(row.rect, "sv-automod-canal:{d}", .{id});
            var cb: [80]u8 = undefined;
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), nomeCanal(ctx, &cb, id), row.rect.w - 16);
            if (row.hit.clicked) {
                canal_alerta = id;
                dropdown.close();
            }
        }
    }
}

/// Os prazos do castigo, em fichas.
fn prazos(p: *ui.Pg) void {
    const ctx = p.ctx;
    var x = p.x;
    for (am.castigos, 0..) |s, i| {
        var b: [32]u8 = undefined;
        const t: []const u8 = if (s < 3600) std.fmt.bufPrint(&b, "{d} min", .{s / 60}) catch "" else if (s < 86_400) std.fmt.bufPrint(&b, "{d} h", .{s / 3600}) catch "" else if (s < 604_800) i18n.fmt(&b, "{d} dia", "{d} day", .{s / 86_400}) else i18n.fmt(&b, "{d} semana", "{d} week", .{s / 604_800});
        const cw = d.width(ctx.ui.get(.medium), 12.5, t) + 20;
        if (x + cw > p.x + p.w) {
            x = p.x;
            p.y += 34;
        }
        const r: d.Rect = .{ .x = x, .y = p.y, .w = cw, .h = 28 };
        qa.mark(r, "sv-automod-castigo:{d}", .{s});
        if (p.visivel(r.h) and invites.chip(ctx, p.dl, 0x6cd0 + i, r, t, castigo_s == s)) castigo_s = s;
        x += cw + 6;
    }
    p.y += 40;
}

/// Cargos e canais isentos: fichas com × e um seletor para pôr mais.
fn isentos(p: *ui.Pg) void {
    const ctx = p.ctx;
    // Fichas.
    var x = p.x;
    var remover_cargo: ?usize = null;
    var remover_canal: ?usize = null;
    const total = cargos.items.len + canais.items.len;
    if (total == 0) p.nota(i18n.tr("Ninguém isento: a regra vale para todos os cargos e canais.", "Nobody exempt: the rule applies to every role and channel."));
    for (0..total) |k| {
        const cargo = k < cargos.items.len;
        const id = if (cargo) cargos.items[k] else canais.items[k - cargos.items.len];
        var nb: [80]u8 = undefined;
        const t: []const u8 = if (cargo) (if (ctx.store.roles.get(id)) |r| r.name else "?") else nomeCanal(ctx, &nb, id);
        const cw = @min(d.width(ctx.ui.get(.medium), 13, t), 180) + 40;
        if (x + cw > p.x + p.w) {
            x = p.x;
            p.y += 34;
        }
        const r: d.Rect = .{ .x = x, .y = p.y, .w = cw, .h = 28 };
        x += cw + 6;
        const hb = d.hit(ctx, 0x6ce0 + k, r);
        qa.mark(r, "sv-automod-isento:{d}", .{id});
        d.rect(p.dl, r, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.6), r.h / 2);
        if (cargo) if (ctx.store.roles.get(id)) |ro| d.circle(p.dl, r.x + 12, r.y + 14, 4, if (ro.color != 0) d.Rgba.hex(ro.color) else ctx.col(.muted));
        _ = d.textClipped(p.dl, ctx.ui.get(.medium), 13, r.x + 22, d.centerY(r, 13), ctx.col(.text), t, cw - 40);
        const xc = r.right() - 12;
        const xy = r.y + r.h / 2;
        const ink = if (hb.hovered) ctx.col(.text) else ctx.col(.muted);
        d.line(p.dl, xc - 3.5, xy - 3.5, xc + 3.5, xy + 3.5, ink, 1.5);
        d.line(p.dl, xc + 3.5, xy - 3.5, xc - 3.5, xy + 3.5, ink, 1.5);
        if (hb.clicked) {
            if (cargo) remover_cargo = k else remover_canal = k - cargos.items.len;
        }
    }
    if (total > 0) p.y += 40;
    if (remover_cargo) |k| _ = cargos.orderedRemove(k);
    if (remover_canal) |k| _ = canais.orderedRemove(k);
    // Pôr mais: cargos (sem o @everyone) e canais de texto ou categorias.
    const ar: d.Rect = .{ .x = p.x, .y = p.y, .w = d.width(p.font(.semibold), 14, i18n.tr("Isentar cargo…", "Exempt Role…")) + 32, .h = 34 };
    const cr: d.Rect = .{ .x = ar.right() + 8, .y = p.y, .w = d.width(p.font(.semibold), 14, i18n.tr("Isentar canal…", "Exempt Channel…")) + 32, .h = 34 };
    p.y += 44;
    if (ui.botaoEm(ctx, p.dl, 0x6cc1, ar, i18n.tr("Isentar cargo…", "Exempt Role…"), .suave, cargos.items.len < am.max_cargos_isentos)) dropdown.toggle(@intFromPtr(&cargo_key));
    if (ui.botaoEm(ctx, p.dl, 0x6cc2, cr, i18n.tr("Isentar canal…", "Exempt Channel…"), .suave, canais.items.len < am.max_canais_isentos)) dropdown.toggle(@intFromPtr(&isento_key));
    var rids: [256]Id = undefined;
    var nr: usize = 0;
    var it = ctx.store.roles.valueIterator();
    while (it.next()) |r| {
        if (r.guild != ui.guild or r.id == ui.guild or nr == rids.len) continue;
        if (std.mem.indexOfScalar(Id, cargos.items, r.id) != null) continue;
        rids[nr] = r.id;
        nr += 1;
    }
    if (dropdown.begin(ctx, @intFromPtr(&cargo_key), ar, 240, @as(f32, @floatFromInt(@max(nr, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (rids[0..nr]) |rid| {
            const r = ctx.store.roles.get(rid) orelse continue;
            const row = dd.row(30, false);
            qa.mark(row.rect, "sv-automod-add-cargo:{d}", .{rid});
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), r.name, row.rect.w - 16);
            if (row.hit.clicked) {
                cargos.append(ca, rid) catch {};
                dropdown.close();
            }
        }
    }
    var cids: [256]Id = undefined;
    var nc: usize = 0;
    for (ctx.store.channelsOf(ui.guild)) |id| if (ctx.store.channel(id)) |cs| {
        if (nc == cids.len or std.mem.indexOfScalar(Id, canais.items, id) != null) continue;
        if (cs.info.kind == .text or cs.info.kind == .category or cs.info.kind == .forum or cs.info.kind == .voice) {
            cids[nc] = id;
            nc += 1;
        }
    };
    if (dropdown.begin(ctx, @intFromPtr(&isento_key), cr, 240, @as(f32, @floatFromInt(@max(nc, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (cids[0..nc]) |id| {
            const row = dd.row(30, false);
            qa.mark(row.rect, "sv-automod-add-canal:{d}", .{id});
            var cb: [80]u8 = undefined;
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), nomeCanal(ctx, &cb, id), row.rect.w - 16);
            if (row.hit.clicked) {
                canais.append(ca, id) catch {};
                dropdown.close();
            }
        }
    }
}
