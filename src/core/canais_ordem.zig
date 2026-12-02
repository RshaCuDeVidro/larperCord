//! A ordem dos canais de um servidor, como o Discord mostra, e o que muda quando um
//! canal ou uma categoria é arrastado (ou mandado para outra categoria pelo menu).
//!
//! A regra do Discord: primeiro os canais sem categoria, depois cada categoria (pela
//! posição dela, empate pelo ID) com os seus canais embaixo. Dentro de um mesmo lugar,
//! os de texto (texto, anúncios, fórum) vêm sempre antes dos de voz (voz, palco), cada
//! faixa pela posição e, empatados, pelo ID. Por isso a posição de um canal só vale
//! entre os da mesma categoria e da mesma faixa: um canal de texto nunca fica embaixo
//! de um de voz, por maior que seja o número.
//!
//! Mover renumera só a faixa de destino (0, 1, 2…) e manda ao Discord só o que mudou,
//! o corpo do PATCH /guilds/{id}/channels. Tudo puro e testado aqui.
const std = @import("std");
const types = @import("types.zig");
const sort = @import("sort.zig");
const Id = types.Id;

/// O que a ordem precisa saber de um canal.
pub const Canal = struct {
    id: Id,
    /// A categoria (0 = nenhuma).
    parent: Id = 0,
    kind: types.ChannelKind = .text,
    pos: i32 = 0,
};

/// Texto (texto, anúncios, fórum) = 0, voz (voz e palco) = 1. A categoria fica à parte.
pub fn faixa(kind: types.ChannelKind) u1 {
    return if (kind == .voice) 1 else 0;
}

const Chave = struct {
    i: u32,
    id: Id,
    grupo_pos: i64,
    grupo_id: Id,
    cabeca: bool,
    faixa: u1,
    pos: i32,
};

fn antes(_: void, a: Chave, b: Chave) bool {
    if (a.grupo_pos != b.grupo_pos) return a.grupo_pos < b.grupo_pos;
    if (a.grupo_id != b.grupo_id) return a.grupo_id < b.grupo_id;
    if (a.cabeca != b.cabeca) return a.cabeca;
    if (a.faixa != b.faixa) return a.faixa < b.faixa;
    if (a.pos != b.pos) return a.pos < b.pos;
    return a.id < b.id;
}

/// Põe `lista` (os canais de um servidor, sem threads) na ordem da tela. Canal cuja
/// categoria não está na lista (sem acesso a ela) fica entre os sem categoria.
pub fn ordenar(gpa: std.mem.Allocator, lista: []Canal) !void {
    if (lista.len < 2) return;
    const chaves = try gpa.alloc(Chave, lista.len);
    defer gpa.free(chaves);
    const copia = try gpa.dupe(Canal, lista);
    defer gpa.free(copia);
    var cats: std.ArrayList(Canal) = .empty;
    defer cats.deinit(gpa);
    for (lista) |ch| if (ch.kind == .category) try cats.append(gpa, ch);
    for (lista, chaves, 0..) |ch, *k, i| {
        k.* = .{ .i = @intCast(i), .id = ch.id, .grupo_pos = std.math.minInt(i64), .grupo_id = 0, .cabeca = false, .faixa = faixa(ch.kind), .pos = ch.pos };
        if (ch.kind == .category) {
            k.grupo_pos = ch.pos;
            k.grupo_id = ch.id;
            k.cabeca = true;
            k.faixa = 0;
        } else if (ch.parent != 0) for (cats.items) |p| if (p.id == ch.parent) {
            k.grupo_pos = p.pos;
            k.grupo_id = p.id;
            break;
        };
    }
    sort.stable(Chave, chaves, {}, antes);
    for (chaves, 0..) |k, i| lista[i] = copia[k.i];
}

/// Onde o canal arrastado cai.
pub const Alvo = union(enum) {
    /// Logo acima deste canal (ou categoria), no mesmo lugar dele.
    antes: Id,
    /// Logo abaixo.
    depois: Id,
    /// No começo de uma categoria (0 = entre os sem categoria).
    inicio: Id,
    /// No fim de uma categoria (0 = entre os sem categoria).
    fim: Id,
};

/// Uma linha do pedido.
pub const Mudanca = struct {
    id: Id,
    pos: i32,
    /// O canal troca de categoria: `pai` (0 = nenhuma) vai no pedido.
    muda_pai: bool = false,
    pai: Id = 0,
    /// Copiar as permissões da categoria nova (`lock_permissions`). Quem escolhe é a tela.
    sincronizar: bool = false,
};

fn acha(lista: []const Canal, id: Id) ?Canal {
    for (lista) |c| if (c.id == id) return c;
    return null;
}

/// Uma categoria que existe na lista (ou 0, os sem categoria).
fn lugarValido(lista: []const Canal, pai: Id) bool {
    if (pai == 0) return true;
    const p = acha(lista, pai) orelse return false;
    return p.kind == .category;
}

/// O que muda ao mover `id` para `alvo`. `lista`: os canais do servidor na ordem da tela
/// (`ordenar`). O canal movido vem primeiro, com a posição nova e, se trocou de
/// categoria, a categoria; depois os vizinhos cuja posição mudou. null: não muda nada,
/// ou o movimento não existe (categoria dentro de categoria, canal entre categorias,
/// `out` pequeno demais).
pub fn mover(lista: []const Canal, id: Id, alvo: Alvo, out: []Mudanca) ?[]Mudanca {
    const src = acha(lista, id) orelse return null;
    if (src.kind == .category) return moverCategoria(lista, src, alvo, out);
    var pai: Id = undefined;
    switch (alvo) {
        .antes, .depois => |t_id| {
            if (t_id == id) return null;
            const t = acha(lista, t_id) orelse return null;
            if (t.kind == .category) return null;
            pai = t.parent;
        },
        .inicio, .fim => |p| pai = p,
    }
    if (!lugarValido(lista, pai)) return null;
    const lane = faixa(src.kind);
    // Os vizinhos na ordem de hoje: mesmo lugar e mesma faixa, sem o próprio.
    var viz: [512]Canal = undefined;
    var n: usize = 0;
    for (lista) |c| {
        if (c.kind == .category or c.id == id or c.parent != pai or faixa(c.kind) != lane) continue;
        if (n == viz.len) return null;
        viz[n] = c;
        n += 1;
    }
    const idx: usize = switch (alvo) {
        .inicio => 0,
        .fim => n,
        .antes, .depois => |t_id| blk: {
            const t = acha(lista, t_id).?;
            // Faixa diferente: texto não passa para baixo da voz, nem a voz para cima do texto.
            if (faixa(t.kind) != lane) break :blk if (faixa(t.kind) > lane) n else 0;
            const at = for (viz[0..n], 0..) |c, i| {
                if (c.id == t_id) break i;
            } else return null;
            break :blk if (alvo == .depois) at + 1 else at;
        },
    };
    const muda_pai = pai != src.parent;
    if (!muda_pai) {
        // Mesmo lugar: só muda se o índice for outro.
        var antigo: usize = 0;
        for (lista) |c| {
            if (c.id == id) break;
            if (c.kind != .category and c.parent == pai and faixa(c.kind) == lane) antigo += 1;
        }
        if (antigo == idx) return null;
    }
    if (out.len == 0) return null;
    out[0] = .{ .id = id, .pos = @intCast(idx), .muda_pai = muda_pai, .pai = if (muda_pai) pai else 0 };
    var k: usize = 1;
    for (viz[0..n], 0..) |c, i| {
        const nova: i32 = @intCast(if (i < idx) i else i + 1);
        if (c.pos == nova) continue;
        if (k == out.len) return null;
        out[k] = .{ .id = c.id, .pos = nova };
        k += 1;
    }
    return out[0..k];
}

fn moverCategoria(lista: []const Canal, src: Canal, alvo: Alvo, out: []Mudanca) ?[]Mudanca {
    const t_id = switch (alvo) {
        .antes, .depois => |t| t,
        else => return null,
    };
    if (t_id == src.id) return null;
    const t = acha(lista, t_id) orelse return null;
    if (t.kind != .category) return null;
    var cats: [256]Canal = undefined;
    var n: usize = 0;
    var antigo: usize = 0;
    for (lista) |c| {
        if (c.kind != .category) continue;
        if (c.id == src.id) {
            antigo = n;
            continue;
        }
        if (n == cats.len) return null;
        cats[n] = c;
        n += 1;
    }
    const at = for (cats[0..n], 0..) |c, i| {
        if (c.id == t_id) break i;
    } else return null;
    const idx = if (alvo == .depois) at + 1 else at;
    if (idx == antigo) return null;
    if (out.len == 0) return null;
    out[0] = .{ .id = src.id, .pos = @intCast(idx) };
    var k: usize = 1;
    for (cats[0..n], 0..) |c, i| {
        const nova: i32 = @intCast(if (i < idx) i else i + 1);
        if (c.pos == nova) continue;
        if (k == out.len) return null;
        out[k] = .{ .id = c.id, .pos = nova };
        k += 1;
    }
    return out[0..k];
}

/// Corpo do PATCH /guilds/{id}/channels: [{"id":"…","position":N,"parent_id":…,"lock_permissions":…},…].
pub fn corpo(gpa: std.mem.Allocator, lista: []const Mudanca) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '[');
    for (lista, 0..) |m, i| {
        try out.print(gpa, "{s}{{\"id\":\"{d}\",\"position\":{d}", .{ if (i > 0) "," else "", m.id, m.pos });
        if (m.muda_pai) {
            if (m.pai == 0) try out.appendSlice(gpa, ",\"parent_id\":null") else try out.print(gpa, ",\"parent_id\":\"{d}\",\"lock_permissions\":{}", .{ m.pai, m.sincronizar });
        }
        try out.append(gpa, '}');
    }
    try out.append(gpa, ']');
    return out.toOwnedSlice(gpa);
}

/// As permissões do canal são as da categoria? (A ordem não importa.)
pub fn sincronizado(canal: []const types.Overwrite, categoria: []const types.Overwrite) bool {
    if (canal.len != categoria.len) return false;
    outer: for (canal) |a| {
        for (categoria) |b| if (a.id == b.id and a.member == b.member and a.allow == b.allow and a.deny == b.deny) continue :outer;
        return false;
    }
    return true;
}

/// Corpo do PATCH /channels/{id} que copia as permissões da categoria ("Sincronizar agora").
pub fn corpoExcecoes(gpa: std.mem.Allocator, excecoes: []const types.Overwrite) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"permission_overwrites\":[");
    for (excecoes, 0..) |o, i| try out.print(gpa, "{s}{{\"id\":\"{d}\",\"type\":{d},\"allow\":\"{d}\",\"deny\":\"{d}\"}}", .{ if (i > 0) "," else "", o.id, @intFromBool(o.member), o.allow, o.deny });
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

// --- Testes -----------------------------------------------------------------------------

const testing = std.testing;

fn ids(lista: []const Canal, buf: []Id) []Id {
    for (lista, 0..) |c, i| buf[i] = c.id;
    return buf[0..lista.len];
}

test "canais: a ordem do Discord" {
    const a = testing.allocator;
    // Embaralhado: categorias 10 (pos 1) e 20 (pos 0); voz com posição menor que texto.
    var l = [_]Canal{
        .{ .id = 11, .parent = 10, .kind = .text, .pos = 5 },
        .{ .id = 12, .parent = 10, .kind = .voice, .pos = 0 },
        .{ .id = 10, .kind = .category, .pos = 1 },
        .{ .id = 20, .kind = .category, .pos = 0 },
        .{ .id = 21, .parent = 20, .kind = .forum, .pos = 3 },
        .{ .id = 22, .parent = 20, .kind = .text, .pos = 3 },
        .{ .id = 1, .kind = .voice, .pos = 0 },
        .{ .id = 2, .kind = .text, .pos = 9 },
        // A categoria dele não está na lista: vai para os sem categoria.
        .{ .id = 3, .parent = 999, .kind = .text, .pos = 1 },
    };
    try ordenar(a, &l);
    var b: [16]Id = undefined;
    // Sem categoria primeiro (texto antes de voz), depois 20 e 10 com os seus;
    // empate de posição pelo ID, e a voz embaixo do texto mesmo com posição menor.
    try testing.expectEqualSlices(Id, &.{ 3, 2, 1, 20, 21, 22, 10, 11, 12 }, ids(&l, &b));
}

test "canais: mover dentro da categoria" {
    const l = [_]Canal{
        .{ .id = 10, .kind = .category, .pos = 0 },
        .{ .id = 11, .parent = 10, .kind = .text, .pos = 0 },
        .{ .id = 12, .parent = 10, .kind = .text, .pos = 1 },
        .{ .id = 13, .parent = 10, .kind = .text, .pos = 2 },
        .{ .id = 14, .parent = 10, .kind = .voice, .pos = 0 },
    };
    var out: [16]Mudanca = undefined;
    // O último texto vai para cima do primeiro: ele fica com 0 e os outros descem.
    const m = mover(&l, 13, .{ .antes = 11 }, &out).?;
    try testing.expectEqual(@as(usize, 3), m.len);
    try testing.expectEqual(Mudanca{ .id = 13, .pos = 0 }, m[0]);
    try testing.expectEqual(Mudanca{ .id = 11, .pos = 1 }, m[1]);
    try testing.expectEqual(Mudanca{ .id = 12, .pos = 2 }, m[2]);
    // Soltar onde já está: nada.
    try testing.expect(mover(&l, 12, .{ .depois = 11 }, &out) == null);
    try testing.expect(mover(&l, 12, .{ .antes = 13 }, &out) == null);
    try testing.expect(mover(&l, 12, .{ .antes = 12 }, &out) == null);
    // Texto solto em cima da voz: no fim do texto, nunca embaixo da voz.
    const m2 = mover(&l, 11, .{ .antes = 14 }, &out).?;
    try testing.expectEqual(Mudanca{ .id = 11, .pos = 2 }, m2[0]);
    try testing.expectEqual(Mudanca{ .id = 12, .pos = 0 }, m2[1]);
    try testing.expectEqual(Mudanca{ .id = 13, .pos = 1 }, m2[2]);
    // Voz solta em cima do texto: no começo da voz (já é: nada muda).
    try testing.expect(mover(&l, 14, .{ .antes = 11 }, &out) == null);
}

test "canais: trocar de categoria" {
    const l = [_]Canal{
        .{ .id = 1, .kind = .text, .pos = 0 },
        .{ .id = 10, .kind = .category, .pos = 0 },
        .{ .id = 11, .parent = 10, .kind = .text, .pos = 4 },
        .{ .id = 12, .parent = 10, .kind = .voice, .pos = 7 },
        .{ .id = 20, .kind = .category, .pos = 1 },
        .{ .id = 21, .parent = 20, .kind = .text, .pos = 0 },
        .{ .id = 22, .parent = 20, .kind = .text, .pos = 1 },
    };
    var out: [16]Mudanca = undefined;
    // Para o meio da outra categoria: a categoria vai no pedido e o de baixo desce.
    const m = mover(&l, 11, .{ .depois = 21 }, &out).?;
    try testing.expectEqual(@as(usize, 2), m.len);
    try testing.expectEqual(Mudanca{ .id = 11, .pos = 1, .muda_pai = true, .pai = 20 }, m[0]);
    try testing.expectEqual(Mudanca{ .id = 22, .pos = 2 }, m[1]);
    // No título da categoria: no começo dela.
    const m2 = mover(&l, 1, .{ .inicio = 20 }, &out).?;
    try testing.expectEqual(Mudanca{ .id = 1, .pos = 0, .muda_pai = true, .pai = 20 }, m2[0]);
    try testing.expectEqual(@as(usize, 3), m2.len);
    // Pelo menu ("Mover para a categoria…"): no fim; a voz vai para a faixa dela.
    const m3 = mover(&l, 12, .{ .fim = 20 }, &out).?;
    try testing.expectEqual(@as(usize, 1), m3.len);
    try testing.expectEqual(Mudanca{ .id = 12, .pos = 0, .muda_pai = true, .pai = 20 }, m3[0]);
    // Para fora de categoria.
    const m4 = mover(&l, 21, .{ .fim = 0 }, &out).?;
    try testing.expectEqual(Mudanca{ .id = 21, .pos = 1, .muda_pai = true, .pai = 0 }, m4[0]);
    // Para dentro de um canal, ou de uma categoria que não existe: não.
    try testing.expect(mover(&l, 21, .{ .inicio = 11 }, &out) == null);
    try testing.expect(mover(&l, 21, .{ .fim = 77 }, &out) == null);
    // Um canal não vai para o meio das categorias.
    try testing.expect(mover(&l, 21, .{ .antes = 10 }, &out) == null);
    // `out` pequeno demais: não arrisca mandar pela metade.
    var pouco: [1]Mudanca = undefined;
    try testing.expect(mover(&l, 11, .{ .antes = 21 }, &pouco) == null);
}

test "canais: reordenar categorias" {
    const l = [_]Canal{
        .{ .id = 10, .kind = .category, .pos = 0 },
        .{ .id = 11, .parent = 10, .kind = .text, .pos = 0 },
        .{ .id = 20, .kind = .category, .pos = 1 },
        .{ .id = 30, .kind = .category, .pos = 5 },
    };
    var out: [8]Mudanca = undefined;
    const m = mover(&l, 30, .{ .antes = 10 }, &out).?;
    try testing.expectEqual(@as(usize, 3), m.len);
    try testing.expectEqual(Mudanca{ .id = 30, .pos = 0 }, m[0]);
    try testing.expectEqual(Mudanca{ .id = 10, .pos = 1 }, m[1]);
    try testing.expectEqual(Mudanca{ .id = 20, .pos = 2 }, m[2]);
    try testing.expect(mover(&l, 10, .{ .antes = 20 }, &out) == null);
    // Categoria não entra em canal nem em categoria.
    try testing.expect(mover(&l, 10, .{ .depois = 11 }, &out) == null);
    try testing.expect(mover(&l, 10, .{ .inicio = 20 }, &out) == null);
    const m2 = mover(&l, 10, .{ .depois = 30 }, &out).?;
    try testing.expectEqual(Mudanca{ .id = 10, .pos = 2 }, m2[0]);
}

test "canais: o corpo do pedido e a sincronia" {
    const a = testing.allocator;
    const b = try corpo(a, &.{
        .{ .id = 11, .pos = 1, .muda_pai = true, .pai = 20, .sincronizar = true },
        .{ .id = 22, .pos = 2 },
        .{ .id = 21, .pos = 0, .muda_pai = true, .pai = 0 },
    });
    defer a.free(b);
    try testing.expectEqualStrings("[{\"id\":\"11\",\"position\":1,\"parent_id\":\"20\",\"lock_permissions\":true},{\"id\":\"22\",\"position\":2},{\"id\":\"21\",\"position\":0,\"parent_id\":null}]", b);
    const x = [_]types.Overwrite{ .{ .id = 5, .deny = 1024 }, .{ .id = 7, .member = true, .allow = 2048 } };
    const y = [_]types.Overwrite{ .{ .id = 7, .member = true, .allow = 2048 }, .{ .id = 5, .deny = 1024 } };
    const z = [_]types.Overwrite{ .{ .id = 5, .deny = 1024 }, .{ .id = 7, .member = true, .allow = 0 } };
    try testing.expect(sincronizado(&x, &y));
    try testing.expect(!sincronizado(&x, &z));
    try testing.expect(!sincronizado(&x, y[0..1]));
    try testing.expect(sincronizado(&.{}, &.{}));
    const e = try corpoExcecoes(a, &x);
    defer a.free(e);
    try testing.expectEqualStrings("{\"permission_overwrites\":[{\"id\":\"5\",\"type\":0,\"allow\":\"0\",\"deny\":\"1024\"},{\"id\":\"7\",\"type\":1,\"allow\":\"2048\",\"deny\":\"0\"}]}", e);
}
