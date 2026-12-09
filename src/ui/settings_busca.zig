//! Configurações → a busca no alto do menu (Ctrl+F com elas abertas, ou o atalho que a
//! busca de mensagens tiver): as opções de todas as páginas, achadas pelo nome, pela
//! descrição, pelo nome das opções de um seletor e pelos cartões de Recursos, no idioma
//! da interface e em inglês. Os resultados vêm agrupados por página, o melhor primeiro,
//! com o pedaço achado aceso; o clique (ou Enter, andando com ↑ e ↓) abre a página, rola
//! até a opção e ela pulsa um instante (parada, com "Reduzir movimento"). Esc limpa.
//!
//! Não há lista de opções aqui para envelhecer: o índice vem das próprias páginas.
//! settings.zig roda cada página do menu com `coleta.ativa` numa janela fora da tela, e
//! os ajudantes da página (Page.toggle, heading, note, segmented, button…, o cartão de
//! Recursos, a linha de atalho) chamam `registra` com o que desenhariam, sem desenhar nem
//! agir. Uma opção nova numa página, ou um cartão novo em Recursos, entra na busca sozinho.
//! Uma segunda passada lê as mesmas páginas com os textos em inglês (i18n.textoEmIngles),
//! e cada linha ganha o inglês da linha na mesma posição.
//!
//! Só existe com a busca em uso: o índice é montado quando ela começa e de novo quando
//! muda o que decide quais linhas existem (um interruptor que mostra outras opções, o
//! idioma, o tema), e é solto quando ela fica vazia ou as Configurações fecham. Com a busca
//! vazia, nada daqui roda além do campo.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const coleta = @import("coleta.zig");
const S = @import("settings_state.zig");
const bo = @import("../core/busca_opcoes.zig");

/// O que cada linha registrada é (a nota da busca e a rolagem até ela usam).
pub const Tipo = enum(u8) {
    /// O nome de uma página do menu.
    pagina,
    /// Um título de seção (`Page.heading`).
    titulo,
    /// Um interruptor (`Page.toggle`).
    opcao,
    /// Uma opção de um seletor (`Page.segmented`, `select`, `radio`).
    escolha,
    deslizante,
    botao,
    /// Texto de apoio (`Page.note`, `line`).
    nota,
    /// Um cartão de Configurações → Recursos.
    cartao,
    /// Uma linha de Atalhos de teclado.
    atalho,
    /// Outra linha da página (um tema, um idioma, uma fonte…).
    item,
};

fn bonus(t: Tipo) i32 {
    return switch (t) {
        .pagina => 30,
        .opcao => 12,
        .titulo, .cartao => 10,
        .deslizante => 8,
        .escolha, .atalho, .item => 6,
        .botao => 4,
        .nota => -6,
    };
}

const Item = struct {
    page: S.Page,
    tipo: Tipo,
    rotulo: []const u8,
    desc: []const u8,
    rotulo_en: []const u8 = "",
    desc_en: []const u8 = "",
    f_rotulo: []const u8,
    f_desc: []const u8,
    f_rotulo_en: []const u8 = "",
    f_desc_en: []const u8 = "",
    /// O nome da página (o item dela) e o título da seção onde a linha mora.
    pagina: u32,
    secao: ?u32,
    /// Quantas antes, na mesma página, têm o mesmo tipo e rótulo: a rolagem acha esta.
    ocorrencia: u16,
    hash: u64,
};

// --- O índice ----------------------------------------------------------------------------

var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
var itens: std.ArrayList(Item) = .empty;
/// Um teto (uma página com uma lista enorme não leva a memória junto).
const max_itens = 6000;
var pronto = false;
/// O resumo do que decide quais linhas existem, quando o índice foi montado.
var resumo_visto: u64 = 0;
var montado_ms: i64 = 0;

const n_paginas = @typeInfo(S.Page).@"enum".field_names.len;
/// Onde cada página começa e acaba em `itens` (o item do nome dela é o primeiro).
var faixa: [n_paginas]struct { ini: u32 = 0, fim: u32 = 0 } = @splat(.{});

// A passada em andamento.
var em_ingles = false;
var pag: S.Page = .aparencia;
var pag_ini: u32 = 0;
var pag_n: u32 = 0;
var secao_atual: ?u32 = null;

fn hashDe(rotulo: []const u8) u64 {
    return std.hash.Wyhash.hash(0, std.mem.trim(u8, rotulo, " \t\r\n"));
}

fn dobrado(a: std.mem.Allocator, s: []const u8) []const u8 {
    const buf = a.alloc(u8, s.len) catch return "";
    return bo.dobrar(buf, null, s);
}

/// Começa uma leitura das páginas (settings.zig `coletar`).
pub fn comecarColeta() void {
    soltar();
    em_ingles = false;
}

/// A segunda passada, com os textos em inglês.
pub fn passadaIngles() void {
    em_ingles = true;
}

pub fn terminarColeta(now_ms: i64, resumo: u64) void {
    em_ingles = false;
    pronto = true;
    resumo_visto = resumo;
    montado_ms = now_ms;
    sujo = true;
}

/// Uma página do menu: `nome` no idioma da interface, `nome_en` em inglês.
pub fn comecarPagina(pg: S.Page, nome: []const u8, nome_en: []const u8) void {
    pag = pg;
    secao_atual = null;
    pag_n = 0;
    if (em_ingles) {
        pag_ini = faixa[@intFromEnum(pg)].ini;
        return;
    }
    pag_ini = @intCast(itens.items.len);
    faixa[@intFromEnum(pg)] = .{ .ini = pag_ini, .fim = pag_ini };
    const a = arena.allocator();
    const rot = a.dupe(u8, nome) catch return;
    const en = a.dupe(u8, nome_en) catch "";
    itens.append(std.heap.c_allocator, .{
        .page = pg,
        .tipo = .pagina,
        .rotulo = rot,
        .desc = "",
        .rotulo_en = en,
        .f_rotulo = dobrado(a, rot),
        .f_desc = "",
        .f_rotulo_en = dobrado(a, en),
        .pagina = pag_ini,
        .secao = null,
        .ocorrencia = 0,
        .hash = hashDe(rot),
    }) catch {};
}

pub fn terminarPagina() void {
    const f = &faixa[@intFromEnum(pag)];
    if (!em_ingles) {
        f.fim = @intCast(itens.items.len);
        return;
    }
    // O inglês saiu com outras linhas (uma condição que depende do texto): sem par seguro,
    // a página fica só no idioma da interface.
    if (pag_n != f.fim -| f.ini -| 1) {
        for (itens.items[@min(f.ini + 1, f.fim)..f.fim]) |*it| {
            it.rotulo_en = "";
            it.desc_en = "";
            it.f_rotulo_en = "";
            it.f_desc_en = "";
        }
    }
}

/// O que a página desenharia nesta linha (só durante a leitura; fora dela não faz nada).
pub fn registra(tipo: Tipo, rotulo: []const u8, desc: []const u8) void {
    if (!coleta.ativa) return;
    const rot = std.mem.trim(u8, rotulo, " \t\r\n");
    if (rot.len == 0) return;
    const a = arena.allocator();
    if (em_ingles) {
        const k = pag_ini + 1 + pag_n;
        pag_n += 1;
        const f = faixa[@intFromEnum(pag)];
        if (k >= f.fim) return;
        const it = &itens.items[k];
        if (it.tipo != tipo) return;
        // O mesmo texto nos dois idiomas (um nome próprio, um número): nada a somar.
        if (!std.mem.eql(u8, rot, it.rotulo)) {
            it.rotulo_en = a.dupe(u8, rot) catch "";
            it.f_rotulo_en = dobrado(a, it.rotulo_en);
        }
        if (desc.len > 0 and !std.mem.eql(u8, desc, it.desc)) {
            it.desc_en = a.dupe(u8, desc) catch "";
            it.f_desc_en = dobrado(a, it.desc_en);
        }
        return;
    }
    if (itens.items.len >= max_itens) return;
    const own = a.dupe(u8, rot) catch return;
    const own_desc = a.dupe(u8, std.mem.trim(u8, desc, " \t\r\n")) catch "";
    const h = hashDe(own);
    var oc: u16 = 0;
    for (itens.items[pag_ini..]) |o| {
        if (o.tipo == tipo and o.hash == h) oc +|= 1;
    }
    const idx: u32 = @intCast(itens.items.len);
    itens.append(std.heap.c_allocator, .{
        .page = pag,
        .tipo = tipo,
        .rotulo = own,
        .desc = own_desc,
        .f_rotulo = dobrado(a, own),
        .f_desc = dobrado(a, own_desc),
        .pagina = pag_ini,
        .secao = secao_atual,
        .ocorrencia = oc,
        .hash = h,
    }) catch return;
    if (tipo == .titulo) secao_atual = idx;
}

/// Solta o índice e os resultados (a busca ficou vazia, as Configurações fecharam).
fn soltar() void {
    itens.clearAndFree(std.heap.c_allocator);
    achados.clearAndFree(std.heap.c_allocator);
    _ = arena.reset(.free_all);
    pronto = false;
    faixa = @splat(.{});
}

/// O que decide quais linhas existem: os interruptores e as escolhas (um deles mostra ou
/// esconde as opções de baixo), se cada texto está vazio, o idioma, o tema e a largura da
/// página. Os números (volume, tamanho) ficam de fora: arrastar um não refaz nada.
fn resumoAgora(ctx: *d.Ctx, largura: f32) u64 {
    var h = std.hash.Wyhash.init(0);
    const s = &ctx.st.settings;
    const base: [*]const u8 = @ptrCast(s);
    for (S.fields()) |f| switch (f.kind) {
        .boolean, .byte => h.update(base[f.offset..][0..1]),
        .text => h.update(&.{@intFromBool(@as(*const S.Text, @ptrCast(@alignCast(base + f.offset))).len == 0)}),
        .float, .int => {},
    };
    const lang = i18n.stamp();
    h.update(std.mem.asBytes(&lang));
    h.update(std.mem.asBytes(&ctx.theme_index));
    h.update(&.{@intFromEnum(ctx.th.mode)});
    const faixa_w: u32 = @intFromFloat(@max(largura, 0) / 40);
    h.update(std.mem.asBytes(&faixa_w));
    if (@import("../plugins/engine.zig").current) |e| {
        const n = e.list.items.len;
        h.update(std.mem.asBytes(&n));
    }
    return h.final();
}

/// Precisa ler as páginas de novo? (A busca em uso, e o índice faltando ou velho.) Uma
/// mudança logo depois de outra espera um pouco: arrastar a janela não lê tudo a cada
/// quadro.
pub fn precisaIndice(ctx: *d.Ctx, largura: f32) ?u64 {
    if (!ativa()) return null;
    const r = resumoAgora(ctx, largura);
    if (pronto and r == resumo_visto) return null;
    if (pronto and ctx.now_ms - montado_ms < 400) {
        anim.at(montado_ms + 400);
        return null;
    }
    return r;
}

// --- A busca -----------------------------------------------------------------------------

var q: [128:0]u8 = @splat(0);
var q_visto: [128]u8 = undefined;
var q_visto_len: usize = 0;
var consulta: bo.Consulta = .{};
/// Os resultados precisam ser refeitos (outra busca, outro índice).
var sujo = true;

const max_faixas = 4;

const Achado = struct {
    item: u32,
    pontos: i32,
    linha: bo.Linha,
    /// O rótulo mostrado (o de uma nota achada só em inglês é o inglês) e de onde (um
    /// texto longo começa perto do trecho achado).
    rot: []const u8 = "",
    rot_ini: u32 = 0,
    r_rot: [max_faixas]bo.Faixa = undefined,
    n_rot: u8 = 0,
    /// A linha de baixo: o texto (já cortado no começo, se `sub_corte`) e o que acende nele.
    sub: []const u8 = "",
    sub_corte: bool = false,
    r_sub: [max_faixas]bo.Faixa = undefined,
    n_sub: u8 = 0,
};

var achados: std.ArrayList(Achado) = .empty;
const max_achados = 80;
var sel: usize = 0;
/// A seleção andou pelo teclado: a lista rola até ela.
var sel_teclado = false;

var focar_pedido = false;
var campo_ativo = false;
var esc_quadro: c_int = -10;
var enter_pedido = false;

pub fn ativa() bool {
    return q[0] != 0;
}

/// Quantas linhas o índice tem (o registro da leitura das páginas).
pub fn total() usize {
    return itens.items.len;
}

/// Ctrl+F com as Configurações abertas (ui/root.zig).
pub fn focar() void {
    focar_pedido = true;
}

fn limpar() void {
    q[0] = 0;
    q_visto_len = 0;
    sel = 0;
    soltar();
}

/// As Configurações fecharam: a busca e o índice vão embora.
pub fn fechou() void {
    if (q[0] != 0 or pronto) limpar();
    alvo = null;
}

/// O Esc que chegou com as Configurações abertas é da busca? (O campo usou para apagar o
/// que tinha, ou havia uma busca na lista: ela é limpa.) Senão, as Configurações fecham.
pub fn tomaEsc() bool {
    if (esc_quadro == c.ImGui_GetFrameCount()) return true;
    if (ativa() and !campo_ativo) {
        limpar();
        return true;
    }
    return false;
}

fn atualizar() void {
    const agora = std.mem.sliceTo(&q, 0);
    if (!std.mem.eql(u8, agora, q_visto[0..q_visto_len])) {
        @memcpy(q_visto[0..agora.len], agora);
        q_visto_len = agora.len;
        consulta.ler(agora);
        sel = 0;
        sujo = true;
    }
    if (!sujo or !pronto) return;
    sujo = false;
    achados.clearRetainingCapacity();
    if (consulta.vazia()) return;
    var melhor: [n_paginas]i32 = @splat(std.math.minInt(i32));
    var ctx_buf: [512]u8 = undefined;
    var ctx_en_buf: [512]u8 = undefined;
    for (itens.items, 0..) |it, i| {
        const pg = itens.items[it.pagina];
        const sec: ?Item = if (it.secao) |si| itens.items[si] else null;
        // Uma nota é um parágrafo: vale como descrição (uma palavra curta só inteira).
        const paragrafo = it.tipo == .nota;
        const nota = bo.pontuar(&consulta, .{
            .rotulo = if (paragrafo) "" else it.f_rotulo,
            .desc = if (paragrafo) it.f_rotulo else it.f_desc,
            .rotulo_en = if (paragrafo) "" else it.f_rotulo_en,
            .desc_en = if (paragrafo) it.f_rotulo_en else it.f_desc_en,
            .contexto = if (it.tipo == .pagina) "" else juntar(&ctx_buf, pg.f_rotulo, if (sec) |x| x.f_rotulo else ""),
            .contexto_en = if (it.tipo == .pagina) "" else juntar(&ctx_en_buf, pg.f_rotulo_en, if (sec) |x| x.f_rotulo_en else ""),
        }) orelse continue;
        const pontos = nota.pontos + bonus(it.tipo);
        achados.append(std.heap.c_allocator, .{ .item = @intCast(i), .pontos = pontos, .linha = nota.linha }) catch break;
        const m = &melhor[@intFromEnum(it.page)];
        m.* = @max(m.*, pontos);
    }
    // Por página (a do melhor resultado primeiro; empate, a ordem do menu) e, dentro dela,
    // o melhor primeiro (empate, a ordem da página).
    const Ord = struct {
        melhor: *const [n_paginas]i32,
        fn lt(o: @This(), a: Achado, b: Achado) bool {
            const ia = itens.items[a.item];
            const ib = itens.items[b.item];
            if (ia.page != ib.page) {
                const ma = o.melhor[@intFromEnum(ia.page)];
                const mb = o.melhor[@intFromEnum(ib.page)];
                if (ma != mb) return ma > mb;
                return ia.pagina < ib.pagina;
            }
            if (a.pontos != b.pontos) return a.pontos > b.pontos;
            return a.item < b.item;
        }
    };
    std.sort.pdq(Achado, achados.items, Ord{ .melhor = &melhor }, Ord.lt);
    if (achados.items.len > max_achados) achados.shrinkRetainingCapacity(max_achados);
    for (achados.items) |*a| prepara(a);
    if (sel >= achados.items.len) sel = 0;
}

fn juntar(buf: []u8, a: []const u8, b: []const u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.print("{s} {s}", .{ a, b }) catch {};
    return w.buffered();
}

/// O que a linha mostra e o que acende nela.
fn prepara(a: *Achado) void {
    const it = itens.items[a.item];
    const paragrafo = it.tipo == .nota;
    // Uma nota achada só no inglês mostra o texto em inglês, e a seção embaixo.
    a.rot = if (paragrafo and a.linha == .desc_en and it.rotulo_en.len > 0) it.rotulo_en else it.rotulo;
    // Um texto longo (uma nota) começa perto do primeiro trecho achado.
    var f: [max_faixas]bo.Faixa = undefined;
    // Uma nota é um parágrafo: estrita como uma descrição (ver core/busca_opcoes.zig).
    const rot_estrito = paragrafo;
    var n = bo.realcesEm(a.rot, &consulta, &f, rot_estrito);
    if (n > 0 and f[0].ini > 48) {
        a.rot_ini = @intCast(bo.inicioTrecho(a.rot, f[0].ini, 28));
        n = bo.realcesEm(a.rot[a.rot_ini..], &consulta, &f, rot_estrito);
    }
    a.r_rot = f;
    a.n_rot = @intCast(n);
    const sec: []const u8 = if (it.secao) |si| itens.items[si].rotulo else "";
    if (paragrafo) a.linha = .nenhuma;
    const sub: []const u8 = switch (a.linha) {
        .desc => it.desc,
        .rotulo_en => it.rotulo_en,
        .desc_en => it.desc_en,
        .contexto => sec,
        .nenhuma => if (it.tipo == .pagina or it.tipo == .titulo) "" else if (it.desc.len > 0) it.desc else sec,
    };
    a.sub = sub;
    a.sub_corte = false;
    var g: [max_faixas]bo.Faixa = undefined;
    // A descrição e o inglês são estritos; a seção, como um nome.
    const sub_estrito = a.linha != .contexto;
    var m = if (a.linha == .nenhuma) 0 else bo.realcesEm(sub, &consulta, &g, sub_estrito);
    if (m > 0 and g[0].ini > 48) {
        const ini = bo.inicioTrecho(sub, g[0].ini, 28);
        a.sub = sub[ini..];
        a.sub_corte = ini > 0;
        m = bo.realcesEm(a.sub, &consulta, &g, sub_estrito);
    }
    a.r_sub = g;
    a.n_sub = @intCast(m);
}

// --- Abrir o resultado e achar a opção na página -----------------------------------------

const Alvo = struct {
    page: S.Page,
    tipo: Tipo,
    hash: u64,
    ocorrencia: u16,
    desde: i64,
    /// Quando a página desenhou a opção (a rolagem foi pedida e o pulso começou).
    visto: ?i64 = null,
};

var alvo: ?Alvo = null;
var alvo_contados: u16 = 0;

fn abrir(ctx: *d.Ctx, a: Achado) void {
    const it = itens.items[a.item];
    @import("settings.zig").abrirPagina(ctx, it.page);
    alvo = if (it.tipo == .pagina) null else .{ .page = it.page, .tipo = it.tipo, .hash = it.hash, .ocorrencia = it.ocorrencia, .desde = ctx.now_ms };
}

/// Antes de desenhar a página de verdade (a cada quadro): a contagem para achar a opção
/// recomeça, e o destaque que acabou (ou não achou a opção) sai.
pub fn inicioPagina(ctx: *d.Ctx) void {
    alvo_contados = 0;
    const a = alvo orelse return;
    if (a.page != ctx.st.settings.page) {
        alvo = null;
    } else if (a.visto) |t0| {
        if (ctx.now_ms - t0 >= bo.pulso_ms) alvo = null;
    } else if (ctx.now_ms - a.desde > 1500) alvo = null;
}

/// Uma linha da página desenhada em `r`: se é a opção aberta pela busca, a página rola até
/// ela (uma vez) e a moldura pulsa. Os ajudantes da página chamam com o mesmo tipo e o
/// mesmo rótulo de `registra`.
pub fn aqui(ctx: *d.Ctx, dl: *c.ImDrawList, tipo: Tipo, rotulo: []const u8, r: d.Rect) void {
    if (coleta.ativa) return;
    const a = &(alvo orelse return);
    if (a.tipo != tipo or hashDe(rotulo) != a.hash) return;
    const n = alvo_contados;
    alvo_contados +|= 1;
    if (n != a.ocorrencia) return;
    if (a.visto == null) {
        a.visto = ctx.now_ms;
        c.ImGui_SetScrollFromPosY(r.y - c.ImGui_GetWindowPos().y, 0.3);
    }
    const t = ctx.now_ms - a.visto.?;
    const parado = anim.instant;
    const k = bo.pulso(t, parado);
    if (k <= 0) return;
    // Pulsando, um quadro atrás do outro; parada, só o que apaga no fim.
    if (parado) anim.at(a.visto.? + bo.pulso_ms) else anim.active = true;
    const box = r.inset(-8, -6);
    d.rect(dl, box, ctx.col(.accent).alpha(0.12 * k), ctx.th.radius + 2);
    d.border(dl, box, ctx.col(.accent).alpha(k), ctx.th.radius + 2, 2);
    qa.mark(box, "settings-search-target", .{});
}

// --- O campo e a lista -------------------------------------------------------------------

const id_base: usize = 0xC5_7000;

/// O campo de busca no alto do menu.
pub fn campo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const frame = c.ImGui_GetFrameCount();
    const tinha = ativa();
    qa.mark(r, "settings-search", .{});
    // Como a caixa de busca do topo da conversa: mais escura que a barra, sem borda (só com
    // o foco), e a lupa na direita, que vira o "×" com algo escrito.
    const rad = ctx.th.radius;
    const sobre = c.ImGui_IsMouseHoveringRect(d.v(r.x, r.y), d.v(r.right(), r.bottom()), false);
    const k = anim.to(anim.id("settings-search", 0), if (sobre or campo_ativo) 1 else 0, 20);
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.sidebar), 0.3 + 0.3 * k), rad);
    if (campo_ativo) d.border(dl, r, ctx.col(.accent).alpha(0.7), rad, 1);
    const xw: f32 = 26;
    if (ativa()) {
        const xr: d.Rect = .{ .x = r.right() - 26, .y = r.y + (r.h - 22) / 2, .w = 22, .h = 22 };
        const hb = d.hit(ctx, id_base, xr);
        qa.mark(xr, "settings-search-clear", .{});
        const col = if (hb.hovered) ctx.col(.text) else ctx.col(.faint);
        const cx = xr.x + 11;
        const cy = xr.y + 11;
        d.line(dl, cx - 4, cy - 4, cx + 4, cy + 4, col, 1.6);
        d.line(dl, cx + 4, cy - 4, cx - 4, cy + 4, col, 1.6);
        d.tip(ctx, xr, i18n.tr("Limpar a busca", "Clear search"), hb.hovered);
        if (hb.clicked) {
            limpar();
            focar_pedido = true;
        }
    } else icons.search(dl, r.right() - 15, r.y + r.h / 2, ctx.col(.faint).mix(ctx.col(.muted), k).u());
    const fs: f32 = 14;
    c.ImGui_PushFontFloat(ctx.ui.get(.regular), fs * d.text_scale);
    c.ImGui_PushStyleColorImVec4(c.ImGuiCol_FrameBg, .{ .x = 0, .y = 0, .z = 0, .w = 0 });
    // O texto começa onde começam os nomes das páginas do menu (10 pontos para dentro).
    const pad = c.ImGui_GetStyle().*.FramePadding.x;
    c.ImGui_SetCursorScreenPos(d.v(r.x + 10 - pad, r.y + (r.h - fs * 1.2) / 2 - 3));
    c.ImGui_SetNextItemWidth(r.w - 10 + pad - xw);
    if (focar_pedido) {
        focar_pedido = false;
        c.ImGui_SetKeyboardFocusHere();
    }
    _ = c.ImGui_InputTextWithHint("##settings-q", i18n.trZ("Buscar", "Search").ptr, &q, q.len, c.ImGuiInputTextFlags_EscapeClearsAll);
    const ativo = c.ImGui_IsItemActive();
    const saiu = c.ImGui_IsItemDeactivated();
    c.ImGui_PopStyleColor();
    c.ImGui_PopFont();
    // O Esc no campo com algo escrito apaga (e as Configurações ficam); vazio, ele fecha
    // as Configurações como sempre.
    if ((ativo or saiu) and tinha and c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) esc_quadro = frame;
    if ((ativo or saiu) and ativa() and (c.ImGui_IsKeyPressed(c.ImGuiKey_Enter) or c.ImGui_IsKeyPressed(c.ImGuiKey_KeypadEnter))) enter_pedido = true;
    if (ativo and achados.items.len > 0) {
        const n = achados.items.len;
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_DownArrow)) {
            sel = (sel + 1) % n;
            sel_teclado = true;
        }
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_UpArrow)) {
            sel = (sel + n - 1) % n;
            sel_teclado = true;
        }
    }
    campo_ativo = ativo;
}

/// A lista de resultados no lugar do menu (só com a busca em uso).
pub fn lista(ctx: *d.Ctx, r: d.Rect) void {
    atualizar();
    if (enter_pedido) {
        enter_pedido = false;
        if (sel < achados.items.len) {
            abrir(ctx, achados.items[sel]);
            // O foco volta ao campo: ↓ e Enter de novo vão para o próximo.
            focar_pedido = true;
        }
    }
    const fam = ctx.ui;
    if (achados.items.len == 0) {
        if (!pronto) return;
        var nb: [200]u8 = undefined;
        const t1 = i18n.fmt(&nb, "Nada nas Configurações com \"{s}\".", "Nothing in Settings matches \"{s}\".", .{std.mem.sliceTo(&q, 0)});
        const h1 = inbox.wrapText(ctx.dl, fam.get(.medium), 14, r.x + 10, r.y + 8, r.w - 20, t1, 3, ctx.col(.muted));
        const t2 = i18n.tr("Tente outra palavra. A busca olha o nome e a descrição de cada opção, também em inglês.", "Try another word. The search looks at each option's name and description, in English too.");
        const h2 = inbox.wrapText(ctx.dl, fam.get(.regular), 12.5, r.x + 10, r.y + 14 + h1, r.w - 20, t2, 4, ctx.col(.faint));
        qa.mark(.{ .x = r.x, .y = r.y, .w = r.w, .h = h1 + h2 + 14 }, "settings-search-empty", .{});
        return;
    }
    const dl = d.beginRegion(ctx, "##settings-busca", r, 0);
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y + 2;
    const scroll = c.ImGui_GetScrollY();
    var pagina_antes: ?S.Page = null;
    for (achados.items, 0..) |a, i| {
        const it = itens.items[a.item];
        if (pagina_antes != it.page) {
            pagina_antes = it.page;
            if (i > 0) y += 6;
            var ub: [96]u8 = undefined;
            const nome = d.upper(&ub, itens.items[it.pagina].rotulo);
            _ = d.textClipped(dl, fam.get(.bold), 11.5, r.x + 10, y + 6, ctx.col(.faint), nome, r.w - 20);
            y += 26;
        }
        const tem_sub = a.sub.len > 0;
        const row: d.Rect = .{ .x = r.x, .y = y, .w = r.w - 4, .h = if (tem_sub) @as(f32, 46) else 32 };
        const hb = d.hit(ctx, id_base + 1 + i, row);
        qa.mark(row, "settings-search-result:{d}", .{i});
        if (hb.clicked) {
            sel = i;
            abrir(ctx, a);
        }
        if (i == sel) d.rect(dl, row, ctx.col(.selected), ctx.th.radius) else if (hb.hovered) d.rect(dl, row, ctx.col(.hover), ctx.th.radius);
        const tx = row.x + 10;
        const tw = row.w - 20;
        aceso(ctx, dl, fam.get(.medium), 14.5, tx, row.y + (if (tem_sub) @as(f32, 6) else 7), tw, ctx.col(.text), a.rot[a.rot_ini..], a.r_rot[0..a.n_rot], a.rot_ini > 0);
        if (tem_sub) aceso(ctx, dl, fam.get(.regular), 12.5, tx, row.y + 26, tw, ctx.col(.muted), a.sub, a.r_sub[0..a.n_sub], a.sub_corte);
        // ↑ e ↓: a lista rola para a escolhida aparecer.
        if (i == sel and sel_teclado) {
            sel_teclado = false;
            const vis_top = r.y;
            const vis_bot = r.bottom();
            if (row.y < vis_top) c.ImGui_SetScrollY(scroll - (vis_top - row.y) - 30) else if (row.bottom() > vis_bot) c.ImGui_SetScrollY(scroll + (row.bottom() - vis_bot) + 4);
        }
        y += row.h + 2;
    }
    d.endRegion(ctx, y + 8, r.x);
}

/// Uma linha de texto com os trechos achados acesos por trás (um fundo da cor de
/// destaque), cortada com "…" no fim (e no começo, com `corte`).
fn aceso(ctx: *d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, size: f32, x: f32, y: f32, max_w: f32, col: d.Rgba, texto_in: []const u8, faixas_in: []const bo.Faixa, corte_in: bool) void {
    const ell = "…";
    const ell_w = d.width(font, size, ell);
    const lim = x + max_w;
    var texto = texto_in;
    var corte = corte_in;
    // O primeiro trecho achado passaria do fim da linha: ela começa um pouco antes dele.
    var desloca: u32 = 0;
    if (faixas_in.len > 0 and faixas_in[0].fim <= texto.len) {
        const f0 = faixas_in[0];
        const x_fim = x + (if (corte) ell_w else 0) + d.width(font, size, texto[0..f0.fim]);
        if (x_fim > lim - ell_w) {
            const ini = bo.inicioTrecho(texto, f0.ini, 16);
            if (ini > 0) {
                desloca = @intCast(ini);
                texto = texto[ini..];
                corte = true;
            }
        }
    }
    var x0 = x;
    if (corte) {
        d.text(dl, font, size, x0, y, col, ell);
        x0 += ell_w;
    }
    const fundo = ctx.col(.accent).alpha(0.34);
    // Onde o texto acaba na linha: no fim dela, ou antes do "…" quando não cabe.
    const lim_h = if (d.width(font, size, texto) <= lim - x0) lim else lim - ell_w;
    for (faixas_in) |f0| {
        if (f0.ini < desloca) continue;
        const f: bo.Faixa = .{ .ini = f0.ini - desloca, .fim = f0.fim - desloca };
        if (f.fim > texto.len or f.ini >= f.fim) continue;
        const a = x0 + d.width(font, size, texto[0..f.ini]);
        // Só o que aparece antes do "…" do fim acende.
        if (a >= lim_h) break;
        const b = @min(lim_h, a + d.width(font, size, texto[f.ini..f.fim]));
        d.rect(dl, .{ .x = a - 1, .y = y - 1, .w = b - a + 2, .h = size * 1.25 + 2 }, fundo, 3);
    }
    _ = d.textClipped(dl, font, size, x0, y, col, texto, @max(lim - x0, 1));
}
