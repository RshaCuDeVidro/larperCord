//! Submenus dos menus de contexto (Configurações → Recursos → Menus com submenus). Cada
//! item do menu diz em que grupo fica (`Grupo`, um campo do item em ui/popup.zig): ligado,
//! o menu de cima mostra os itens soltos, uma linha por grupo (com o ▸, que abre o
//! submenu) e os do fim; desligado, o menu é a lista de sempre, na mesma ordem. Aqui ficam
//! só as contas: a ordem das linhas, onde o submenu abre e quando ele abre e fecha com o
//! mouse (ui/popup.zig desenha).
const std = @import("std");
const Rect = @import("../theme/layout.zig").Rect;

/// Em que parte do menu o item fica com os submenus ligados. `nenhum`: no menu de cima,
/// antes dos grupos; `fim`: no menu de cima, depois deles (denunciar, excluir, sair). Os
/// outros são os grupos, nesta ordem no menu.
pub const Grupo = enum(u8) {
    nenhum,
    reagir,
    guardar,
    notificacoes,
    amizade,
    voz,
    threads,
    moderacao,
    gerenciar,
    copiar,
    mais,
    plugins,
    fim,

    pub fn ehGrupo(g: Grupo) bool {
        return g != .nenhum and g != .fim;
    }
};

pub const Nome = struct { pt: []const u8, en: []const u8 };

/// O nome de cada grupo, na ordem de `Grupo` (de `reagir` a `plugins`). Em campos
/// `.pt`/`.en`: assim o tools/i18n_strings.py os acha e eles entram nas traduções. O `pt`
/// também é a marca do QA.
const nomes = [_]Nome{
    .{ .pt = "Reagir", .en = "React" },
    .{ .pt = "Guardar", .en = "Save" },
    .{ .pt = "Notificações", .en = "Notifications" },
    .{ .pt = "Amizade", .en = "Friendship" },
    .{ .pt = "Voz", .en = "Voice" },
    .{ .pt = "Threads", .en = "Threads" },
    .{ .pt = "Moderação", .en = "Moderation" },
    .{ .pt = "Gerenciar", .en = "Manage" },
    .{ .pt = "Copiar", .en = "Copy" },
    .{ .pt = "Mais", .en = "More" },
    .{ .pt = "Plugins", .en = "Plugins" },
};

comptime {
    if (nomes.len != @intFromEnum(Grupo.fim) - 1) @compileError("um nome por grupo");
}

/// O nome de um grupo (`nenhum` e `fim` não são grupos: não têm linha nem nome).
pub fn nome(g: Grupo) Nome {
    std.debug.assert(g.ehGrupo());
    return nomes[@intFromEnum(g) - 1];
}

/// Uma linha do menu: o item `item` (o índice na lista do menu) ou, com `grupo`, a linha
/// que abre o submenu dele. `sep`: um separador antes.
pub const Linha = struct {
    item: u8 = 0,
    grupo: Grupo = .nenhum,
    sep: bool = false,

    pub fn ehGrupo(l: Linha) bool {
        return l.grupo.ehGrupo();
    }
};

fn pos(out: []Linha, n: *usize, l: Linha) void {
    if (n.* < out.len) {
        out[n.*] = l;
        n.* += 1;
    }
}

/// O menu de sempre, uma linha por item, com os separadores dele.
pub fn plano(itens: anytype, out: []Linha) usize {
    var n: usize = 0;
    for (itens, 0..) |it, i| pos(out, &n, .{ .item = @intCast(i), .sep = it.sep });
    return n;
}

/// O item vai para o bloco do fim: os do fim e o de perigo sozinho no grupo dele (um
/// grupo de um item só mostra o próprio item, e um "Desconectar da call", que age sem
/// confirmar, não pode ficar onde a linha do grupo costuma ficar).
fn noFim(itens: anytype, it: anytype) bool {
    return it.grupo == .fim or (it.grupo.ehGrupo() and it.danger and tamanho(itens, it.grupo) == 1);
}

/// O menu de cima com os submenus: os itens soltos (com os separadores deles), um
/// separador, uma linha por grupo na ordem de `Grupo` e, depois de outro separador, os do
/// fim. O grupo de um item só mostra o próprio item, no lugar do grupo (o de perigo vai
/// para o fim); o vazio some. `itens`: qualquer lista com `grupo`, `sep` e `danger`.
pub fn montar(itens: anytype, out: []Linha) usize {
    var n: usize = 0;
    for (itens, 0..) |it, i| if (it.grupo == .nenhum) pos(out, &n, .{ .item = @intCast(i), .sep = it.sep and n > 0 });
    var primeiro = true;
    inline for (@typeInfo(Grupo).@"enum".field_names) |nm| {
        const g = @field(Grupo, nm);
        if (comptime g.ehGrupo()) {
            var conta: usize = 0;
            var so: usize = 0;
            for (itens, 0..) |it, i| if (it.grupo == g) {
                conta += 1;
                so = i;
            };
            if (conta > 0 and !(conta == 1 and itens[so].danger)) {
                const sep = primeiro and n > 0;
                primeiro = false;
                pos(out, &n, if (conta == 1) .{ .item = @intCast(so), .sep = sep } else .{ .grupo = g, .sep = sep });
            }
        }
    }
    var fim_primeiro = true;
    for (itens, 0..) |it, i| if (noFim(itens, it)) {
        pos(out, &n, .{ .item = @intCast(i), .sep = fim_primeiro and n > 0 });
        fim_primeiro = false;
    };
    return n;
}

/// O submenu de `g`: os itens dele na ordem do menu, os de perigo por último, depois de um
/// separador (os separadores do menu de sempre não valem aqui: os vizinhos são outros).
pub fn doGrupo(itens: anytype, g: Grupo, out: []Linha) usize {
    var n: usize = 0;
    for (itens, 0..) |it, i| if (it.grupo == g and !it.danger) pos(out, &n, .{ .item = @intCast(i) });
    var primeiro = true;
    for (itens, 0..) |it, i| if (it.grupo == g and it.danger) {
        pos(out, &n, .{ .item = @intCast(i), .sep = primeiro and n > 0 });
        primeiro = false;
    };
    return n;
}

/// Quantos itens o grupo tem (0: some; 1: aparece como o próprio item).
pub fn tamanho(itens: anytype, g: Grupo) usize {
    var n: usize = 0;
    for (itens) |it| n += @intFromBool(it.grupo == g);
    return n;
}

// --- Onde abre -------------------------------------------------------------------------

/// Entre o menu e o submenu.
pub const vao: f32 = 4;
/// Entre o submenu e a beirada da janela (a mesma do menu, ui/popup.zig `fit`).
pub const margem: f32 = 8;
/// O submenu sobe isto da linha do grupo: o primeiro item fica na altura dela.
pub const recuo: f32 = 6;

/// De que lado da linha do grupo o submenu abriu.
pub const Lado = enum {
    direita,
    esquerda,
    /// Sem espaço dos dois lados (janela estreita, escala alta): embaixo da linha do
    /// grupo, ou em cima dela quando lá cabe mais.
    embaixo,
    emcima,
};

pub const Lugar = struct { r: Rect, lado: Lado };

/// O submenu à direita do menu, com o primeiro item na altura da linha do grupo; sem
/// espaço à direita, à esquerda; sem espaço dos dois lados, embaixo da linha do grupo (ou
/// em cima, se embaixo não cabe e em cima cabe mais), sem cobrir ela. Mais alto que o
/// espaço: fica do tamanho dele (os itens rolam por dentro).
pub fn lugar(menu: Rect, linha: Rect, w: f32, h: f32, win: Rect) Lugar {
    const cabe_dir = menu.right() + vao + w <= win.right() - margem;
    const cabe_esq = menu.x - vao - w >= win.x + margem;
    if (!cabe_dir and !cabe_esq) {
        const x = @max(win.x + margem, @min(linha.x, win.right() - margem - w));
        const livre_baixo = win.bottom() - margem - linha.bottom();
        const livre_cima = linha.y - (win.y + margem);
        if (h <= livre_baixo or livre_baixo >= livre_cima) {
            const hh = @max(@min(h, livre_baixo), 1);
            return .{ .r = .{ .x = x, .y = linha.bottom(), .w = w, .h = hh }, .lado = .embaixo };
        }
        const hh = @max(@min(h, livre_cima), 1);
        return .{ .r = .{ .x = x, .y = linha.y - hh, .w = w, .h = hh }, .lado = .emcima };
    }
    const x = if (cabe_dir) menu.right() + vao else menu.x - vao - w;
    const hh = @max(@min(h, win.h - 2 * margem), 1);
    const y = @max(win.y + margem, @min(linha.y - recuo, win.bottom() - margem - hh));
    return .{ .r = .{ .x = x, .y = y, .w = w, .h = hh }, .lado = if (cabe_dir) .direita else .esquerda };
}

/// A seta que fecha o submenu aberto: a que aponta de volta para o menu (← com ele à
/// direita, → com ele à esquerda; embaixo ou em cima da linha, ←).
pub fn setaQueFecha(onde: Lado) enum { esquerda, direita } {
    return if (onde == .esquerda) .direita else .esquerda;
}

/// O mouse foi de `de` para `para` em direção ao submenu: o passo aponta para a beirada do
/// submenu virada para o menu, dentro do triângulo entre `de` e as duas pontas dela (com
/// uma folga nas pontas). Assim, cruzar outra linha na diagonal a caminho do submenu não
/// fecha ele.
pub fn rumo(de: [2]f32, para: [2]f32, sub: Rect, onde: Lado) bool {
    if (de[0] == para[0] and de[1] == para[1]) return false;
    const folga: f32 = 6;
    const a: [2]f32, const b: [2]f32 = switch (onde) {
        .direita, .esquerda => blk: {
            const bx = if (onde == .direita) sub.x else sub.right();
            break :blk .{ .{ bx, sub.y - folga }, .{ bx, sub.bottom() + folga } };
        },
        .embaixo, .emcima => blk: {
            const by = if (onde == .embaixo) sub.y else sub.bottom();
            break :blk .{ .{ sub.x - folga, by }, .{ sub.right() + folga, by } };
        },
    };
    return dentro(para, de, a, b);
}

fn lado(p: [2]f32, a: [2]f32, b: [2]f32) f32 {
    return (p[0] - b[0]) * (a[1] - b[1]) - (a[0] - b[0]) * (p[1] - b[1]);
}

/// `p` dentro do triângulo `a`, `b`, `c` (na borda conta).
fn dentro(p: [2]f32, a: [2]f32, b: [2]f32, c_: [2]f32) bool {
    const d1 = lado(p, a, b);
    const d2 = lado(p, b, c_);
    const d3 = lado(p, c_, a);
    const neg = d1 < 0 or d2 < 0 or d3 < 0;
    const posi = d1 > 0 or d2 > 0 or d3 > 0;
    return !(neg and posi);
}

// --- Quando abre e fecha ---------------------------------------------------------------

/// O mouse parado numa linha de grupo abre o submenu depois disto.
pub const atraso_ms: i64 = 200;
/// Depois do último passo em direção ao submenu, as outras linhas esperam isto antes de
/// tomar o lugar dele (quem parou no caminho quer a linha onde parou).
pub const mira_ms: i64 = 350;

/// O que está sob o mouse no menu de cima.
pub const Sobre = union(enum) {
    /// Nenhuma linha (o submenu, o vão, fora do menu).
    nada,
    /// Um item solto.
    item,
    /// A linha de um grupo.
    grupo: Grupo,
};

pub const Entrada = struct {
    agora: i64,
    mouse: [2]f32,
    sobre: Sobre = .nada,
    /// Clicou na linha de um grupo neste quadro.
    clicou: Grupo = .nenhum,
    /// O botão do mouse apertado (arrastando o volume no submenu): nada muda.
    segurando: bool = false,
    /// O submenu aberto no quadro anterior (null: fechado) e de que lado ele ficou.
    sub: ?Rect = null,
    lado: Lado = .direita,
};

pub const Estado = struct {
    aberto: Grupo = .nenhum,
    /// A linha de grupo com o mouse em cima, esperando o atraso, e desde quando.
    esperando: Grupo = .nenhum,
    desde: i64 = 0,
    /// A última vez que o mouse andou em direção ao submenu.
    mira: i64 = std.math.minInt(i64) / 2,
    ultimo: [2]f32 = .{ -1e9, -1e9 },
    /// Fechado pelo teclado (Esc, ←) com o mouse na linha dele: não reabre sozinho até o
    /// mouse sair dela (o clique, → e Enter abrem).
    bloqueado: Grupo = .nenhum,

    pub fn abrir(e: *Estado, g: Grupo) void {
        e.aberto = g;
        e.esperando = .nenhum;
    }

    pub fn fechar(e: *Estado) void {
        e.aberto = .nenhum;
        e.esperando = .nenhum;
    }

    /// Esc ou ←: fecha, e o mouse parado na linha do grupo não reabre.
    pub fn fecharTecla(e: *Estado) void {
        e.bloqueado = e.aberto;
        e.fechar();
    }

    /// Indo para o submenu há pouco: as outras linhas não fecham ele.
    pub fn mirando(e: *const Estado, agora: i64) bool {
        return e.aberto != .nenhum and agora - e.mira < mira_ms;
    }

    /// Um quadro do menu: o mouse, a linha embaixo dele e o clique.
    pub fn passo(e: *Estado, in: Entrada) void {
        if (e.aberto != .nenhum) if (in.sub) |sr| {
            if (rumo(e.ultimo, in.mouse, sr, in.lado)) e.mira = in.agora;
        };
        e.ultimo = in.mouse;
        if (in.clicou.ehGrupo()) return e.abrir(in.clicou);
        if (in.segurando) return;
        const mira = e.mirando(in.agora);
        switch (in.sobre) {
            .nada => {
                e.esperando = .nenhum;
                e.bloqueado = .nenhum;
            },
            .item => {
                e.bloqueado = .nenhum;
                if (!mira) e.fechar();
            },
            .grupo => |g| {
                if (g != e.bloqueado) e.bloqueado = .nenhum;
                if (g == e.aberto) {
                    e.esperando = .nenhum;
                    return;
                }
                if (mira) return;
                // Outra linha: o submenu aberto fecha já; o desta abre depois do atraso.
                e.aberto = .nenhum;
                if (g == e.bloqueado) return;
                if (e.esperando != g) {
                    e.esperando = g;
                    e.desde = in.agora;
                }
                if (in.agora - e.desde >= atraso_ms) e.abrir(g);
            },
        }
    }

    /// Quando redesenhar sem o mouse mexer: o fim do atraso ou o fim da mira.
    pub fn acordar(e: *const Estado, agora: i64) ?i64 {
        var t: ?i64 = null;
        if (e.esperando != .nenhum) t = e.desde + atraso_ms;
        if (e.mirando(agora)) {
            const m = e.mira + mira_ms;
            t = if (t) |x| @min(x, m) else m;
        }
        return t;
    }
};

// --- Testes ----------------------------------------------------------------------------

const tt = std.testing;
const It = struct { grupo: Grupo = .nenhum, sep: bool = false, danger: bool = false };

fn itensDe(l: []const Linha) [16]i16 {
    var o: [16]i16 = @splat(-99);
    for (l, 0..) |x, i| o[i] = if (x.ehGrupo()) -@as(i16, @intFromEnum(x.grupo)) else x.item;
    return o;
}

test "submenu: soltos, grupos na ordem, o de um item só solto e os do fim" {
    const itens = [_]It{
        .{}, // 0 Responder
        .{ .grupo = .reagir }, // 1
        .{ .grupo = .reagir }, // 2
        .{ .grupo = .copiar }, // 3 (sozinho no grupo)
        .{ .grupo = .fim, .sep = true, .danger = true }, // 4 Excluir
        .{ .sep = true }, // 5 solto com separador
        .{ .grupo = .guardar }, // 6
        .{ .grupo = .guardar, .danger = true }, // 7
        .{ .grupo = .fim, .sep = true, .danger = true }, // 8 Denunciar
        .{ .grupo = .plugins, .sep = true }, // 9
        .{ .grupo = .plugins }, // 10
    };
    var out: [16]Linha = undefined;
    const n = montar(&itens, &out);
    const l = out[0..n];
    // 0, 5, [reagir], [guardar], 3, [plugins], 4, 8
    try tt.expectEqual(@as(usize, 8), n);
    try tt.expectEqual(@as(u8, 0), l[0].item);
    try tt.expect(!l[0].sep and !l[0].ehGrupo());
    try tt.expectEqual(@as(u8, 5), l[1].item);
    try tt.expect(l[1].sep);
    try tt.expectEqual(Grupo.reagir, l[2].grupo);
    try tt.expect(l[2].sep);
    try tt.expectEqual(Grupo.guardar, l[3].grupo);
    try tt.expect(!l[3].sep);
    try tt.expect(!l[4].ehGrupo() and l[4].item == 3 and !l[4].sep);
    try tt.expectEqual(Grupo.plugins, l[5].grupo);
    try tt.expect(!l[5].sep);
    try tt.expect(l[6].item == 4 and l[6].sep);
    try tt.expect(l[7].item == 8 and !l[7].sep);
    // O submenu: na ordem, o de perigo por último com um separador.
    var sub: [8]Linha = undefined;
    const ns = doGrupo(&itens, .guardar, &sub);
    try tt.expectEqual(@as(usize, 2), ns);
    try tt.expect(sub[0].item == 6 and !sub[0].sep);
    try tt.expect(sub[1].item == 7 and sub[1].sep);
    try tt.expectEqual(@as(usize, 2), tamanho(&itens, .plugins));
    try tt.expectEqual(@as(usize, 0), tamanho(&itens, .voz));
}

test "submenu: desligado é a lista de sempre e menu sem grupos fica igual" {
    const itens = [_]It{ .{}, .{ .sep = true }, .{} };
    var out: [8]Linha = undefined;
    const n = plano(&itens, &out);
    try tt.expectEqual(@as(usize, 3), n);
    try tt.expect(!out[0].sep and out[1].sep and !out[2].sep);
    var g: [8]Linha = undefined;
    const ng = montar(&itens, &g);
    try tt.expectEqualSlices(i16, &itensDe(out[0..n]), &itensDe(g[0..ng]));
    // Só grupos: o primeiro não ganha separador (nada antes dele).
    const so = [_]It{ .{ .grupo = .mais }, .{ .grupo = .mais }, .{ .grupo = .voz } };
    const k = montar(&so, &g);
    try tt.expectEqual(@as(usize, 2), k);
    try tt.expect(g[0].item == 2 and !g[0].sep);
    try tt.expect(g[1].grupo == .mais and !g[1].sep);
}

test "submenu: abre à direita, vira para a esquerda e fica dentro da janela" {
    const win: Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 600 };
    const menu: Rect = .{ .x = 100, .y = 100, .w = 220, .h = 400 };
    const linha: Rect = .{ .x = 106, .y = 200, .w = 208, .h = 30 };
    const a = lugar(menu, linha, 200, 150, win);
    try tt.expect(a.lado == .direita);
    try tt.expectEqual(@as(f32, 324), a.r.x);
    try tt.expectEqual(@as(f32, 194), a.r.y);
    // Sem espaço à direita: à esquerda.
    const m2: Rect = .{ .x = 700, .y = 100, .w = 220, .h = 400 };
    const b = lugar(m2, .{ .x = 706, .y = 200, .w = 208, .h = 30 }, 200, 150, win);
    try tt.expect(b.lado == .esquerda);
    try tt.expectEqual(@as(f32, 496), b.r.x);
    // Perto do fim da janela: sobe para caber.
    const c_ = lugar(menu, .{ .x = 106, .y = 560, .w = 208, .h = 30 }, 200, 150, win);
    try tt.expectEqual(@as(f32, 600 - 8 - 150), c_.r.y);
    // Mais alto que a janela: do tamanho dela.
    const d_ = lugar(menu, linha, 200, 2000, win);
    try tt.expectEqual(@as(f32, 584), d_.r.h);
    try tt.expectEqual(@as(f32, 8), d_.r.y);
}

test "submenu: sem espaço dos dois lados, abre embaixo (ou em cima) da linha do grupo, sem cobrir ela" {
    const estreita: Rect = .{ .x = 0, .y = 0, .w = 300, .h = 600 };
    const menu: Rect = .{ .x = 10, .y = 10, .w = 220, .h = 560 };
    const linha: Rect = .{ .x = 16, .y = 200, .w = 208, .h = 30 };
    const a = lugar(menu, linha, 200, 100, estreita);
    try tt.expectEqual(Lado.embaixo, a.lado);
    try tt.expectEqual(@as(f32, 230), a.r.y);
    try tt.expectEqual(@as(f32, 100), a.r.h);
    try tt.expectEqual(@as(f32, 16), a.r.x);
    // Mais largo que o que sobra à direita da linha: preso na janela.
    const larga = lugar(menu, .{ .x = 106, .y = 200, .w = 118, .h = 30 }, 200, 100, estreita);
    try tt.expectEqual(@as(f32, 300 - 8 - 200), larga.r.x);
    // Perto do fim da janela: em cima da linha, terminando nela.
    const perto_fim: Rect = .{ .x = 16, .y = 520, .w = 208, .h = 30 };
    const b = lugar(menu, perto_fim, 200, 100, estreita);
    try tt.expectEqual(Lado.emcima, b.lado);
    try tt.expectEqual(@as(f32, 420), b.r.y);
    try tt.expectEqual(@as(f32, 520), b.r.bottom());
    // Alto demais para os dois: no lado com mais espaço, do tamanho dele (rola por dentro).
    const c_ = lugar(menu, linha, 200, 2000, estreita);
    try tt.expectEqual(Lado.embaixo, c_.lado);
    try tt.expectEqual(@as(f32, 600 - 8 - 230), c_.r.h);
    // Em nenhum caso o submenu cobre a linha do grupo.
    for ([_]Lugar{ a, b, c_ }, [_]Rect{ linha, perto_fim, linha }) |l, ln|
        try tt.expect(l.r.y >= ln.bottom() or l.r.bottom() <= ln.y);
    // A diagonal para baixo até ele conta; para o lado, não.
    try tt.expect(rumo(.{ 120, 215 }, .{ 130, 225 }, a.r, .embaixo));
    try tt.expect(!rumo(.{ 120, 215 }, .{ 130, 214 }, a.r, .embaixo));
}

test "submenu: a seta de volta para o menu fecha" {
    try tt.expect(setaQueFecha(.direita) == .esquerda);
    try tt.expect(setaQueFecha(.esquerda) == .direita);
    try tt.expect(setaQueFecha(.embaixo) == .esquerda);
    try tt.expect(setaQueFecha(.emcima) == .esquerda);
}

test "submenu: o de perigo sozinho no grupo vai para o fim, depois do separador" {
    const itens = [_]It{
        .{}, // 0 Perfil
        .{ .grupo = .voz, .danger = true, .sep = true }, // 1 Desconectar da call (sozinho)
        .{ .grupo = .copiar }, // 2
        .{ .grupo = .copiar }, // 3
        .{ .grupo = .mais }, // 4 (sozinho, sem perigo: no lugar do grupo)
        .{ .grupo = .fim, .danger = true, .sep = true }, // 5 Denunciar
    };
    var out: [16]Linha = undefined;
    const n = montar(&itens, &out);
    const l = out[0..n];
    // 0, [copiar], 4, 1, 5: o "Desconectar" sai de onde a linha de Voz ficaria.
    try tt.expectEqual(@as(usize, 5), n);
    try tt.expect(l[0].item == 0 and !l[0].ehGrupo());
    try tt.expect(l[1].grupo == .copiar and l[1].sep);
    try tt.expect(l[2].item == 4 and !l[2].ehGrupo() and !l[2].sep);
    try tt.expect(l[3].item == 1 and !l[3].ehGrupo() and l[3].sep);
    try tt.expect(l[4].item == 5 and !l[4].sep);
    // Sem nada no fim, ele mesmo abre o bloco, com o separador.
    const so = [_]It{ .{}, .{ .grupo = .voz, .danger = true }, .{ .grupo = .copiar } };
    const k = montar(&so, &out);
    try tt.expectEqual(@as(usize, 3), k);
    try tt.expect(out[1].item == 2 and out[1].sep);
    try tt.expect(out[2].item == 1 and out[2].sep);
    // No grupo com mais de um, o de perigo continua no submenu (por último).
    const dois = [_]It{ .{}, .{ .grupo = .voz }, .{ .grupo = .voz, .danger = true } };
    const m = montar(&dois, &out);
    try tt.expectEqual(@as(usize, 2), m);
    try tt.expect(out[1].grupo == .voz);
}

test "submenu: o passo na diagonal em direção ao submenu conta, o reto para baixo não" {
    const sub: Rect = .{ .x = 324, .y = 194, .w = 200, .h = 150 };
    // Da linha do grupo (y 215) descendo na diagonal para a direita.
    try tt.expect(rumo(.{ 250, 215 }, .{ 262, 222 }, sub, .direita));
    // Reto para baixo: para a próxima linha, não para o submenu.
    try tt.expect(!rumo(.{ 250, 215 }, .{ 250, 240 }, sub, .direita));
    // Para a esquerda: voltando.
    try tt.expect(!rumo(.{ 250, 215 }, .{ 240, 220 }, sub, .direita));
    // Parado não é rumo.
    try tt.expect(!rumo(.{ 250, 215 }, .{ 250, 215 }, sub, .direita));
    // Submenu à esquerda: a diagonal para a esquerda.
    const esq: Rect = .{ .x = 0, .y = 194, .w = 96, .h = 150 };
    try tt.expect(rumo(.{ 150, 215 }, .{ 140, 222 }, esq, .esquerda));
    try tt.expect(!rumo(.{ 150, 215 }, .{ 160, 222 }, esq, .esquerda));
}

test "submenu: abre com o atraso, a diagonal não fecha, outra linha fecha e o clique abre na hora" {
    var e: Estado = .{};
    const sub: Rect = .{ .x = 324, .y = 194, .w = 200, .h = 150 };
    // Mouse na linha do grupo: espera o atraso.
    e.passo(.{ .agora = 1000, .mouse = .{ 250, 215 }, .sobre = .{ .grupo = .mais } });
    try tt.expectEqual(Grupo.nenhum, e.aberto);
    try tt.expectEqual(@as(?i64, 1000 + atraso_ms), e.acordar(1000));
    e.passo(.{ .agora = 1000 + atraso_ms, .mouse = .{ 250, 215 }, .sobre = .{ .grupo = .mais } });
    try tt.expectEqual(Grupo.mais, e.aberto);
    // Na diagonal, passando por cima de outro item: continua aberto.
    e.passo(.{ .agora = 1300, .mouse = .{ 270, 226 }, .sobre = .{ .grupo = .mais }, .sub = sub });
    e.passo(.{ .agora = 1310, .mouse = .{ 290, 238 }, .sobre = .item, .sub = sub });
    try tt.expectEqual(Grupo.mais, e.aberto);
    // Uma linha de grupo no caminho também não toma o lugar.
    e.passo(.{ .agora = 1320, .mouse = .{ 310, 250 }, .sobre = .{ .grupo = .copiar }, .sub = sub });
    try tt.expectEqual(Grupo.mais, e.aberto);
    // Parou em cima de outro item: depois da mira, fecha.
    e.passo(.{ .agora = 1320 + mira_ms, .mouse = .{ 310, 250 }, .sobre = .item, .sub = sub });
    try tt.expectEqual(Grupo.nenhum, e.aberto);
    // Reto para baixo, de uma vez: fecha na hora.
    e.abrir(.mais);
    e.passo(.{ .agora = 5000, .mouse = .{ 250, 215 }, .sobre = .{ .grupo = .mais }, .sub = sub });
    e.passo(.{ .agora = 5010, .mouse = .{ 250, 247 }, .sobre = .item, .sub = sub });
    try tt.expectEqual(Grupo.nenhum, e.aberto);
    // Clique abre sem esperar.
    e.passo(.{ .agora = 6000, .mouse = .{ 250, 215 }, .sobre = .{ .grupo = .voz }, .clicou = .voz });
    try tt.expectEqual(Grupo.voz, e.aberto);
    // Arrastando o volume por cima do menu de cima: nada muda.
    e.passo(.{ .agora = 9000, .mouse = .{ 200, 400 }, .sobre = .item, .segurando = true, .sub = sub });
    try tt.expectEqual(Grupo.voz, e.aberto);
    // No submenu (nenhuma linha de cima): continua.
    e.passo(.{ .agora = 9500, .mouse = .{ 400, 250 }, .sobre = .nada, .sub = sub });
    try tt.expectEqual(Grupo.voz, e.aberto);
    // Outra linha de grupo, sem mirar: fecha este e abre aquele depois do atraso.
    e.passo(.{ .agora = 10000, .mouse = .{ 250, 280 }, .sobre = .{ .grupo = .copiar }, .sub = sub });
    try tt.expectEqual(Grupo.nenhum, e.aberto);
    e.passo(.{ .agora = 10000 + atraso_ms, .mouse = .{ 250, 280 }, .sobre = .{ .grupo = .copiar } });
    try tt.expectEqual(Grupo.copiar, e.aberto);
    // Esc com o mouse parado na linha: fecha e não reabre sozinho; o clique reabre.
    e.fecharTecla();
    e.passo(.{ .agora = 20000, .mouse = .{ 250, 280 }, .sobre = .{ .grupo = .copiar } });
    e.passo(.{ .agora = 20000 + 3 * atraso_ms, .mouse = .{ 250, 280 }, .sobre = .{ .grupo = .copiar } });
    try tt.expectEqual(Grupo.nenhum, e.aberto);
    try tt.expectEqual(@as(?i64, null), e.acordar(20000 + 3 * atraso_ms));
    e.passo(.{ .agora = 21000, .mouse = .{ 250, 280 }, .sobre = .{ .grupo = .copiar }, .clicou = .copiar });
    try tt.expectEqual(Grupo.copiar, e.aberto);
    // Saiu da linha e voltou: o atraso abre de novo.
    e.fecharTecla();
    e.passo(.{ .agora = 22000, .mouse = .{ 250, 310 }, .sobre = .item });
    e.passo(.{ .agora = 22100, .mouse = .{ 250, 280 }, .sobre = .{ .grupo = .copiar } });
    e.passo(.{ .agora = 22100 + atraso_ms, .mouse = .{ 250, 280 }, .sobre = .{ .grupo = .copiar } });
    try tt.expectEqual(Grupo.copiar, e.aberto);
}
