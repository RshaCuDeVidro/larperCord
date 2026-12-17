//! "Membros por cargo" (ui/membros_cargo.zig), a parte que não sabe de janela: quem tem
//! cada cargo entre os membros que o app já conhece (o cache do Store: a lista de membros,
//! as respostas do op 8, os membros do READY e dos autores das mensagens), a ordem pelo
//! nome, a busca da caixa e, para quem tem "Gerenciar servidor", a página da busca de
//! membros do Discord (POST /guilds/{id}/members-search, core/membros_admin.zig) filtrada
//! pelo cargo, uma página de cada vez.
//!
//! O que o app sabe pode não ser tudo: o Discord não manda a lista inteira de um servidor
//! grande para contas comuns, e o Store guarda só os `MemberInfo.roles.len` cargos mais
//! altos de cada pessoa (`talvezCortado`). `completude` diz quando o aviso aparece.
const std = @import("std");
const types = @import("types.zig");
const ma = @import("membros_admin.zig");
const dobrar = @import("busca_opcoes.zig").dobrar;
const Id = types.Id;

/// O que o Store tem: (servidor, pessoa) -> cargos e cor.
pub const Membros = std.AutoHashMapUnmanaged([2]Id, types.MemberInfo);
pub const Cargos = std.AutoHashMapUnmanaged(Id, types.Role);

/// Quantos cargos de cada pessoa o Store guarda (os mais altos).
pub const guardados = @typeInfo(@FieldType(types.MemberInfo, "roles")).array.len;

/// A nossa conta: os nossos cargos vêm inteiros (`my_roles`), e valem no lugar do que o
/// Store guardou de nós.
pub const Eu = struct { id: Id, cargos: []const Id };

/// Quem tem o cargo `role` no servidor `guild`, na ordem do mapa (`out` é limpo antes).
pub fn doCargo(gpa: std.mem.Allocator, members: *const Membros, guild: Id, role: Id, eu: ?Eu, out: *std.ArrayList(Id)) !void {
    out.clearRetainingCapacity();
    var it = members.iterator();
    while (it.next()) |kv| {
        if (kv.key_ptr[0] != guild) continue;
        const uid = kv.key_ptr[1];
        if (eu) |e| if (e.id == uid) continue;
        if (std.mem.indexOfScalar(Id, kv.value_ptr.roleSlice(), role) != null) try out.append(gpa, uid);
    }
    if (eu) |e| if (std.mem.indexOfScalar(Id, e.cargos, role) != null) try out.append(gpa, e.id);
}

/// Quantos membros conhecidos têm cada cargo (`out` é limpo antes). Devolve quantos
/// membros do servidor o app conhece.
pub fn contar(gpa: std.mem.Allocator, members: *const Membros, guild: Id, eu: ?Eu, out: *std.AutoHashMapUnmanaged(Id, u32)) !u32 {
    out.clearRetainingCapacity();
    var conhecidos: u32 = 0;
    var it = members.iterator();
    while (it.next()) |kv| {
        if (kv.key_ptr[0] != guild) continue;
        if (eu) |e| if (e.id == kv.key_ptr[1]) continue;
        conhecidos += 1;
        for (kv.value_ptr.roleSlice()) |rid| {
            const gop = try out.getOrPut(gpa, rid);
            gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
        }
    }
    // Nós somos membros do servidor (o Store às vezes nem tem a nossa linha).
    if (eu) |e| {
        conhecidos += 1;
        for (e.cargos) |rid| {
            const gop = try out.getOrPut(gpa, rid);
            gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
        }
    }
    return conhecidos;
}

/// Alguém conhecido pode ter o cargo sem o Store saber: guardou o máximo de cargos dessa
/// pessoa, nenhum é este, e o mais baixo que ficou está acima dele (os de baixo ficaram
/// de fora).
pub fn talvezCortado(members: *const Membros, roles: *const Cargos, guild: Id, role: Id) bool {
    const alvo = roles.get(role) orelse return false;
    var it = members.iterator();
    while (it.next()) |kv| {
        if (kv.key_ptr[0] != guild) continue;
        const mi = kv.value_ptr;
        if (mi.n_roles < guardados) continue;
        const rs = mi.roleSlice();
        if (std.mem.indexOfScalar(Id, rs, role) != null) continue;
        const baixo = roles.get(rs[rs.len - 1]) orelse return true;
        if (baixo.position > alvo.position or (baixo.position == alvo.position and baixo.id < alvo.id)) return true;
    }
    return false;
}

/// O `list_id` (Wyhash do `id`) da lista de membros de um canal que todo mundo vê: o
/// `member_count` dela é o do servidor inteiro. A de um canal fechado conta só quem vê.
pub const lista_todos: u64 = std.hash.Wyhash.hash(0, "everyone");

/// Quantos membros o servidor tem (0 = não sabe). A lista de membros de um canal aberto a
/// todos é a conta mais nova; sem ela, o maior entre o `member_count` que veio com o
/// servidor e o da lista que houver (a de um canal fechado conta menos gente).
pub fn totalServidor(member_count: u32, lista_total: ?u32, lista_id: u64) u32 {
    const lt = lista_total orelse return member_count;
    if (lista_id == lista_todos and lt > 0) return lt;
    return @max(member_count, lt);
}

/// O aviso da lista: `parcial` quando o app não viu todos os membros do servidor (ou não
/// sabe quantos são), `cortado` quando viu todos mas alguém pode ter o cargo sem o Store
/// saber, `completo` sem aviso.
pub const Completude = enum { completo, parcial, cortado };

pub fn completude(conhecidos: u32, total: u32, cortado: bool) Completude {
    if (total == 0 or conhecidos < total) return .parcial;
    return if (cortado) .cortado else .completo;
}

// --- A ordem e a busca -------------------------------------------------------------------

/// Quantos bytes do nome dobrado entram na ordem.
pub const max_chave = 48;

/// Uma linha da lista: a pessoa e o começo do nome dela dobrado (minúsculas, sem acento).
pub const Linha = struct {
    id: Id,
    chave: [max_chave]u8 = undefined,
    n: u8 = 0,

    pub fn de(id: Id, nome: []const u8) Linha {
        var l: Linha = .{ .id = id };
        l.n = @intCast(dobrar(&l.chave, null, nome).len);
        return l;
    }

    pub fn texto(l: *const Linha) []const u8 {
        return l.chave[0..l.n];
    }
};

fn menor(_: void, a: Linha, b: Linha) bool {
    return switch (std.mem.order(u8, a.texto(), b.texto())) {
        .lt => true,
        .gt => false,
        .eq => a.id < b.id,
    };
}

/// Pelo nome, sem diferenciar maiúsculas nem acentos; nomes iguais, pelo ID.
pub fn ordenar(ls: []Linha) void {
    std.mem.sort(Linha, ls, {}, menor);
}

pub const max_consulta = 64;

/// O texto da caixa de busca, dobrado e sem os espaços das pontas.
pub const Consulta = struct {
    buf: [max_consulta]u8 = undefined,
    n: u8 = 0,

    pub fn de(s: []const u8) Consulta {
        var q: Consulta = .{};
        q.n = @intCast(dobrar(&q.buf, null, std.mem.trim(u8, s, " \t\r\n")).len);
        return q;
    }

    pub fn texto(q: *const Consulta) []const u8 {
        return q.buf[0..q.n];
    }

    pub fn vazia(q: *const Consulta) bool {
        return q.n == 0;
    }
};

/// A busca acha a pessoa por um pedaço do nome que aparece ou de um dos outros (o nome de
/// usuário, o nome global embaixo do apelido).
pub fn combina(q: *const Consulta, nomes: []const []const u8) bool {
    if (q.vazia()) return true;
    var buf: [256]u8 = undefined;
    for (nomes) |nome| {
        if (nome.len == 0) continue;
        if (std.mem.indexOf(u8, dobrar(&buf, null, nome), q.texto()) != null) return true;
    }
    return false;
}

// --- Filtros e ordenação -----------------------------------------------------------------

/// Ordem da lista de cargos: a hierarquia do servidor, quem tem mais membros primeiro ou
/// ordem alfabética (sem acento nem maiúsculas).
pub const OrdemCargos = enum { hierarquia, membros, nome };

pub const FiltroCargos = struct {
    esconder_vazios: bool = false,
    esconder_bots: bool = false,
    ordem: OrdemCargos = .hierarquia,

    pub fn ativo(f: FiltroCargos) bool {
        return f.esconder_vazios or f.esconder_bots;
    }

    pub fn passa(f: FiltroCargos, role: types.Role, count: u32) bool {
        if (f.esconder_vazios and count == 0) return false;
        if (f.esconder_bots and role.managed) return false;
        return true;
    }
};

/// Um cargo pronto para ordenar em qualquer um dos critérios.
pub const CargoLinha = struct {
    id: Id,
    position: i32,
    count: u32,
    chave: [max_chave]u8 = undefined,
    n: u8 = 0,

    pub fn de(r: types.Role, count: u32) CargoLinha {
        var l: CargoLinha = .{ .id = r.id, .position = r.position, .count = count };
        l.n = @intCast(dobrar(&l.chave, null, r.name).len);
        return l;
    }

    pub fn texto(l: *const CargoLinha) []const u8 {
        return l.chave[0..l.n];
    }
};

fn menorHierarquia(a: CargoLinha, b: CargoLinha) bool {
    if (a.position != b.position) return a.position > b.position;
    return a.id < b.id;
}

fn menorCargo(ord: OrdemCargos, a: CargoLinha, b: CargoLinha) bool {
    return switch (ord) {
        .hierarquia => menorHierarquia(a, b),
        .membros => if (a.count != b.count) a.count > b.count else menorHierarquia(a, b),
        .nome => switch (std.mem.order(u8, a.texto(), b.texto())) {
            .lt => true,
            .gt => false,
            .eq => menorHierarquia(a, b),
        },
    };
}

pub fn ordenarCargos(ls: []CargoLinha, ord: OrdemCargos) void {
    std.mem.sort(CargoLinha, ls, ord, menorCargo);
}

pub const PresencaFiltro = enum { todos, online, offline };
pub const TipoMembroFiltro = enum { todos, humanos, bots };

pub const FiltroMembros = struct {
    presenca: PresencaFiltro = .todos,
    tipo: TipoMembroFiltro = .todos,

    pub fn ativo(f: FiltroMembros) bool {
        return f.presenca != .todos or f.tipo != .todos;
    }

    pub fn passa(f: FiltroMembros, status: types.Status, bot: bool) bool {
        switch (f.presenca) {
            .todos => {},
            .online => if (status == .offline) return false,
            .offline => if (status != .offline) return false,
        }
        switch (f.tipo) {
            .todos => {},
            .humanos => if (bot) return false,
            .bots => if (!bot) return false,
        }
        return true;
    }
};

// --- A busca do Discord (com "Gerenciar servidor") ---------------------------------------

/// Quantos por página: menos pedidos que as 50 da aba Membros, e uma resposta que ainda
/// chega rápido.
pub const pagina_cargo: u16 = 250;
/// Até quantos membros as páginas seguem sozinhas; daí em diante, só com "Carregar mais".
pub const max_sozinho: usize = 2000;
/// A pausa entre uma página e a próxima que sai sozinha (o rate limit da rota também vale:
/// a fila da rede espera o balde, net/discord.zig).
pub const pausa_ms: i64 = 600;

/// A busca de quem tem o cargo: quem entrou primeiro antes, para a página seguinte
/// continuar do último (`depois`).
pub fn busca(role: Id, depois: ?ma.Cursor) ma.Busca {
    return .{ .cargo = role, .ordem = .antigos, .depois = depois, .limite = pagina_cargo };
}

/// A próxima página sai sozinha (sem o clique em "Carregar mais")?
pub fn continuaSozinho(carregados: usize, tem_proxima: bool) bool {
    return tem_proxima and carregados < max_sozinho;
}

// --- Testes ---------------------------------------------------------------------------------

const t = std.testing;

fn info(roles: []const Id) types.MemberInfo {
    var mi: types.MemberInfo = .{};
    for (roles) |r| {
        mi.roles[mi.n_roles] = r;
        mi.n_roles += 1;
    }
    return mi;
}

test "membros por cargo: a lista e a contagem pelo que o Store conhece" {
    const a = t.allocator;
    var m: Membros = .empty;
    defer m.deinit(a);
    try m.put(a, .{ 5, 1 }, info(&.{ 50, 52 }));
    try m.put(a, .{ 5, 2 }, info(&.{52}));
    try m.put(a, .{ 5, 3 }, info(&.{}));
    // Outro servidor não entra.
    try m.put(a, .{ 6, 4 }, info(&.{50}));
    // A nossa linha no Store diz um cargo só; o `my_roles` tem os dois.
    try m.put(a, .{ 5, 9 }, info(&.{52}));
    var l: std.ArrayList(Id) = .empty;
    defer l.deinit(a);
    try doCargo(a, &m, 5, 50, null, &l);
    try t.expectEqualSlices(Id, &.{1}, l.items);
    try doCargo(a, &m, 5, 52, null, &l);
    std.mem.sort(Id, l.items, {}, std.sort.asc(Id));
    try t.expectEqualSlices(Id, &.{ 1, 2, 9 }, l.items);
    const eu: Eu = .{ .id = 9, .cargos = &.{ 50, 52 } };
    try doCargo(a, &m, 5, 50, eu, &l);
    std.mem.sort(Id, l.items, {}, std.sort.asc(Id));
    try t.expectEqualSlices(Id, &.{ 1, 9 }, l.items);
    try doCargo(a, &m, 5, 77, eu, &l);
    try t.expectEqual(@as(usize, 0), l.items.len);

    var cont: std.AutoHashMapUnmanaged(Id, u32) = .empty;
    defer cont.deinit(a);
    try t.expectEqual(@as(u32, 4), try contar(a, &m, 5, null, &cont));
    try t.expectEqual(@as(?u32, 1), cont.get(50));
    try t.expectEqual(@as(?u32, 3), cont.get(52));
    try t.expectEqual(@as(?u32, 4), try contar(a, &m, 5, eu, &cont));
    try t.expectEqual(@as(?u32, 2), cont.get(50));
    try t.expectEqual(@as(?u32, 3), cont.get(52));
    // Sem a nossa linha no Store: contamos nós mesmos assim mesmo.
    _ = m.remove(.{ 5, 9 });
    try t.expectEqual(@as(u32, 4), try contar(a, &m, 5, eu, &cont));
    try t.expectEqual(@as(u32, 1), try contar(a, &m, 6, null, &cont));
    try t.expect(cont.get(52) == null);
}

test "membros por cargo: cargos cortados e o aviso" {
    const a = t.allocator;
    var roles: Cargos = .empty;
    defer roles.deinit(a);
    for (0..9) |i| try roles.put(a, 60 + i, .{ .id = 60 + i, .guild = 5, .name = "r", .position = @intCast(20 - i) });
    var m: Membros = .empty;
    defer m.deinit(a);
    // Seis cargos guardados, do 60 (o mais alto) ao 65.
    try m.put(a, .{ 5, 1 }, info(&.{ 60, 61, 62, 63, 64, 65 }));
    try m.put(a, .{ 5, 2 }, info(&.{68}));
    try t.expectEqual(@as(usize, 6), guardados);
    // Abaixo do 65: a pessoa 1 pode ter sem o Store saber.
    try t.expect(talvezCortado(&m, &roles, 5, 67));
    // Acima ou entre os guardados: o Store saberia.
    try t.expect(!talvezCortado(&m, &roles, 5, 62));
    try t.expect(!talvezCortado(&m, &roles, 5, 61));
    // Sem ninguém com a lista cheia, nada fica de fora; outro servidor não conta.
    _ = m.remove(.{ 5, 1 });
    try t.expect(!talvezCortado(&m, &roles, 5, 67));
    try m.put(a, .{ 6, 1 }, info(&.{ 60, 61, 62, 63, 64, 65 }));
    try t.expect(!talvezCortado(&m, &roles, 5, 67));

    // A lista de quem vê tudo vale mais que o número do servidor (que pode ter ficado velho);
    // a de um canal fechado, não.
    try t.expectEqual(@as(u32, 12), totalServidor(326, 12, lista_todos));
    try t.expectEqual(@as(u32, 326), totalServidor(326, 12, 77));
    try t.expectEqual(@as(u32, 326), totalServidor(326, null, lista_todos));
    try t.expectEqual(@as(u32, 326), totalServidor(326, 0, lista_todos));
    try t.expectEqual(@as(u32, 40), totalServidor(0, 40, 77));

    try t.expectEqual(Completude.parcial, completude(10, 0, false));
    try t.expectEqual(Completude.parcial, completude(10, 326, false));
    try t.expectEqual(Completude.completo, completude(12, 12, false));
    try t.expectEqual(Completude.completo, completude(13, 12, false));
    try t.expectEqual(Completude.cortado, completude(12, 12, true));
}

test "membros por cargo: ordem pelo nome e a busca" {
    var ls = [_]Linha{
        Linha.de(4, "Zé"),
        Linha.de(3, "ana.exe"),
        Linha.de(2, "Álvaro"),
        Linha.de(9, "brunão"),
        Linha.de(1, "ANA.EXE"),
    };
    ordenar(&ls);
    var ids: [ls.len]Id = undefined;
    for (ls, 0..) |l, i| ids[i] = l.id;
    // "Álvaro" dobra para "alvaro"; nomes iguais vão pelo ID.
    try t.expectEqualSlices(Id, &.{ 2, 1, 3, 9, 4 }, &ids);
    // Nome comprido: só o começo entra na chave, sem partir um caractere.
    const longo = Linha.de(7, "aддддддддддддддддддддддддддддддд");
    try t.expect(longo.n <= max_chave and std.unicode.utf8ValidateSlice(longo.texto()));

    const q = Consulta.de("  JOÃO ");
    try t.expectEqualStrings("joao", q.texto());
    try t.expect(combina(&q, &.{ "joão vitor", "" }));
    try t.expect(combina(&q, &.{ "Vitinho", "joao_11" }));
    try t.expect(!combina(&q, &.{ "ana.exe", "ana_1" }));
    try t.expect(combina(&Consulta.de(""), &.{"qualquer"}));
    try t.expect(combina(&Consulta.de("ДУДА"), &.{"дуда"}));
}

test "membros por cargo: a busca do Discord filtrada pelo cargo" {
    const a = t.allocator;
    var b = busca(77, null);
    const c1 = try ma.corpoBusca(a, &b);
    defer a.free(c1);
    try t.expectEqualStrings("{\"limit\":250,\"sort\":2,\"and_query\":{\"role_ids\":{\"and_query\":[\"77\"]}}}", c1);
    // A página seguinte continua do último membro da anterior.
    b = busca(77, .{ .user = 9, .entrou_ms = 1_700_000_000_000 });
    const c2 = try ma.corpoBusca(a, &b);
    defer a.free(c2);
    try t.expectEqualStrings("{\"limit\":250,\"sort\":2,\"and_query\":{\"role_ids\":{\"and_query\":[\"77\"]}},\"after\":{\"guild_joined_at\":1700000000000,\"user_id\":\"9\"}}", c2);
    // A aba Membros continua com as 50 de sempre.
    var adm = ma.Busca.com("", 77, .antigos);
    const c3 = try ma.corpoBusca(a, &adm);
    defer a.free(c3);
    try t.expect(std.mem.startsWith(u8, c3, "{\"limit\":50,"));

    // Página cheia: tem a próxima; incompleta, não.
    var list: [pagina_cargo]ma.Membro = undefined;
    for (&list, 0..) |*m, i| m.* = .{ .id = i + 1, .entrou_ms = @intCast(1000 + i) };
    try t.expect(ma.proximaDe(&list, pagina_cargo, pagina_cargo) != null);
    try t.expect(ma.proximaDe(list[0..60], 60, pagina_cargo) == null);
    try t.expect(continuaSozinho(250, true));
    try t.expect(!continuaSozinho(max_sozinho, true));
    try t.expect(!continuaSozinho(10, false));
}

test "membros por cargo: filtros e ordenação de cargos e membros" {
    const r_owner: types.Role = .{ .id = 1, .guild = 5, .name = "Owner", .position = 10 };
    const r_bot: types.Role = .{ .id = 2, .guild = 5, .name = "carl-bot", .position = 8, .managed = true };
    const r_admin: types.Role = .{ .id = 3, .guild = 5, .name = "Admin", .position = 5 };
    const r_vazio: types.Role = .{ .id = 4, .guild = 5, .name = "Ágil", .position = 2 };

    const fc: FiltroCargos = .{ .esconder_vazios = true, .esconder_bots = true };
    try t.expect(fc.ativo());
    try t.expect(fc.passa(r_owner, 1));
    try t.expect(!fc.passa(r_bot, 1));
    try t.expect(!fc.passa(r_vazio, 0));
    try t.expect(!(FiltroCargos{}).ativo());

    var ls = [_]CargoLinha{
        CargoLinha.de(r_vazio, 0),
        CargoLinha.de(r_admin, 8),
        CargoLinha.de(r_owner, 1),
        CargoLinha.de(r_bot, 1),
    };
    ordenarCargos(&ls, .hierarquia);
    try t.expectEqualSlices(Id, &.{ 1, 2, 3, 4 }, &.{ ls[0].id, ls[1].id, ls[2].id, ls[3].id });

    ordenarCargos(&ls, .membros);
    // Admin (8) primeiro, depois Owner (1, pos 10), carl-bot (1, pos 8), Ágil (0).
    try t.expectEqualSlices(Id, &.{ 3, 1, 2, 4 }, &.{ ls[0].id, ls[1].id, ls[2].id, ls[3].id });

    ordenarCargos(&ls, .nome);
    // Admin, Ágil (dobra para agil), carl-bot, Owner.
    try t.expectEqualSlices(Id, &.{ 3, 4, 2, 1 }, &.{ ls[0].id, ls[1].id, ls[2].id, ls[3].id });

    const fm_on: FiltroMembros = .{ .presenca = .online, .tipo = .humanos };
    try t.expect(fm_on.ativo());
    try t.expect(fm_on.passa(.online, false));
    try t.expect(fm_on.passa(.idle, false));
    try t.expect(fm_on.passa(.dnd, false));
    try t.expect(!fm_on.passa(.offline, false));
    try t.expect(!fm_on.passa(.online, true));

    const fm_off_bot: FiltroMembros = .{ .presenca = .offline, .tipo = .bots };
    try t.expect(fm_off_bot.passa(.offline, true));
    try t.expect(!fm_off_bot.passa(.online, true));
    try t.expect(!fm_off_bot.passa(.offline, false));
}
