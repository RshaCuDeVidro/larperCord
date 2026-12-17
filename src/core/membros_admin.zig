//! A aba Membros das configurações do servidor: a busca do Discord pelos membros
//! (POST /guilds/{id}/members-search, com "Gerenciar servidor"), por página, nunca a
//! lista inteira. Uma página tem `pagina` membros; a próxima sai só no clique em
//! "Carregar mais", a partir do último (`after`, com a data de entrada e o ID). O
//! filtro por cargo vai no `and_query`, o nome (ou o ID) no `or_query`.
//!
//! Conferido em docs.discord.food (Guild → Search Guild Members). Sem rede, para testar.
const std = @import("std");
const types = @import("types.zig");
const conta = @import("conta.zig");
const Id = types.Id;

/// Quantos por página (a doc aceita de 1 a 1000; 50 enche a tela e é barato).
pub const pagina: u16 = 50;
/// O texto da busca: de 1 a 100 caracteres (a doc), aqui em bytes.
pub const max_busca = 100;
/// Quanto esperar depois da última tecla.
pub const espera_ms: i64 = 400;

/// 1: quem entrou por último primeiro; 2: quem entrou primeiro.
pub const Ordem = enum(u8) { recentes = 1, antigos = 2 };

/// De onde continua a próxima página: o último membro da anterior.
pub const Cursor = struct { user: Id, entrou_ms: i64 };

pub const Busca = struct {
    buf: [max_busca]u8 = @splat(0),
    len: u8 = 0,
    cargo: Id = 0,
    ordem: Ordem = .recentes,
    depois: ?Cursor = null,
    /// Quantos por página (de 1 a 1000): a aba Membros pede `pagina`; os membros de um
    /// cargo (core/membros_cargo.zig), mais de uma vez.
    limite: u16 = pagina,

    pub fn texto(b: *const Busca) []const u8 {
        return b.buf[0..b.len];
    }

    pub fn com(texto_in: []const u8, cargo: Id, ordem: Ordem) Busca {
        var b: Busca = .{ .cargo = cargo, .ordem = ordem };
        const s = std.mem.trim(u8, texto_in, " \t\r\n");
        const n = @min(s.len, max_busca);
        // Sem partir um caractere no meio.
        var cut = n;
        while (cut > 0 and cut < s.len and s[cut] & 0xC0 == 0x80) cut -= 1;
        @memcpy(b.buf[0..cut], s[0..cut]);
        b.len = @intCast(cut);
        return b;
    }

    /// Mesma busca (sem olhar a página).
    pub fn mesma(a: *const Busca, b: *const Busca) bool {
        return a.cargo == b.cargo and a.ordem == b.ordem and std.mem.eql(u8, a.texto(), b.texto());
    }
};

/// Um ID (só dígitos, 15 a 20): a busca é por `user_id`, não por nome.
pub fn pareceId(s: []const u8) ?Id {
    if (s.len < 15 or s.len > 20) return null;
    for (s) |ch| if (!std.ascii.isDigit(ch)) return null;
    return std.fmt.parseInt(Id, s, 10) catch null;
}

/// Corpo do POST /guilds/{id}/members-search.
pub fn corpoBusca(gpa: std.mem.Allocator, b: *const Busca) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.print(gpa, "{{\"limit\":{d},\"sort\":{d}", .{ std.math.clamp(b.limite, 1, 1000), @intFromEnum(b.ordem) });
    const tx = b.texto();
    if (tx.len > 0) {
        if (pareceId(tx)) |uid| {
            try out.print(gpa, ",\"or_query\":{{\"user_id\":{{\"or_query\":[\"{d}\"]}}}}", .{uid});
        } else {
            try out.appendSlice(gpa, ",\"or_query\":{\"usernames\":{\"or_query\":[");
            try conta.writeString(&out, gpa, tx);
            try out.appendSlice(gpa, "]}}");
        }
    }
    if (b.cargo != 0) try out.print(gpa, ",\"and_query\":{{\"role_ids\":{{\"and_query\":[\"{d}\"]}}}}", .{b.cargo});
    if (b.depois) |c| try out.print(gpa, ",\"after\":{{\"guild_joined_at\":{d},\"user_id\":\"{d}\"}}", .{ c.entrou_ms, c.user });
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Um membro achado. `apelido`, `usuario` e `cargos` com o c_allocator.
pub const Membro = struct {
    id: Id,
    apelido: []const u8 = "",
    /// O nome de usuário (o @ dele): o Store não guarda o de todo mundo.
    usuario: []const u8 = "",
    /// Quando entrou no servidor (ms Unix; 0 = não veio).
    entrou_ms: i64 = 0,
    cargos: []const Id = &.{},
    /// Castigo até (s Unix; 0 = sem).
    castigo_s: i64 = 0,
    /// Ainda não passou pela triagem de regras.
    pendente: bool = false,
    /// `join_source_type` (0 = não sabe).
    origem: u8 = 0,

    pub fn deinit(m: Membro, gpa: std.mem.Allocator) void {
        if (m.apelido.len > 0) gpa.free(m.apelido);
        if (m.usuario.len > 0) gpa.free(m.usuario);
        if (m.cargos.len > 0) gpa.free(m.cargos);
    }

    pub fn temCargo(m: *const Membro, r: Id) bool {
        return std.mem.indexOfScalar(Id, m.cargos, r) != null;
    }
};

pub fn freeMembros(gpa: std.mem.Allocator, list: []Membro) void {
    for (list) |m| m.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

/// A próxima página, se a última veio cheia (e o último tem a data de entrada).
pub fn proxima(list: []const Membro, veio: usize) ?Cursor {
    return proximaDe(list, veio, pagina);
}

/// O mesmo, com páginas de `limite`.
pub fn proximaDe(list: []const Membro, veio: usize, limite: u16) ?Cursor {
    if (veio < limite or list.len == 0) return null;
    const u = list[list.len - 1];
    if (u.entrou_ms == 0) return null;
    return .{ .user = u.id, .entrou_ms = u.entrou_ms };
}

/// Dar ou tirar um cargo de alguém: "Gerenciar cargos", o cargo abaixo do nosso mais
/// alto (o dono mexe em todos), e nunca o @everyone nem um cargo de bot ou integração.
pub fn podeMexerCargo(dono: bool, manage_roles: bool, meu_topo: i32, meu_topo_id: Id, r: types.Role) bool {
    if (r.id == r.guild or r.managed) return false;
    if (dono) return true;
    if (!manage_roles) return false;
    if (meu_topo != r.position) return meu_topo > r.position;
    return meu_topo_id < r.id;
}

/// Caminho do PUT (dar) ou DELETE (tirar) /guilds/{id}/members/{user}/roles/{role}.
pub fn caminhoCargo(buf: []u8, guild: Id, user: Id, role: Id) ![]const u8 {
    return std.fmt.bufPrint(buf, "/guilds/{d}/members/{d}/roles/{d}", .{ guild, user, role });
}

// --- Testes ---------------------------------------------------------------------------------

const t = std.testing;

test "membros admin: corpo da busca" {
    const a = t.allocator;
    var b = Busca.com("  ana ", 0, .recentes);
    const c1 = try corpoBusca(a, &b);
    defer a.free(c1);
    try t.expectEqualStrings("{\"limit\":50,\"sort\":1,\"or_query\":{\"usernames\":{\"or_query\":[\"ana\"]}}}", c1);
    b = Busca.com("", 77, .antigos);
    b.depois = .{ .user = 9, .entrou_ms = 1_700_000_000_000 };
    const c2 = try corpoBusca(a, &b);
    defer a.free(c2);
    try t.expectEqualStrings("{\"limit\":50,\"sort\":2,\"and_query\":{\"role_ids\":{\"and_query\":[\"77\"]}},\"after\":{\"guild_joined_at\":1700000000000,\"user_id\":\"9\"}}", c2);
    // Um ID busca pelo ID; aspas no nome vão escapadas.
    b = Busca.com("123456789012345678", 0, .recentes);
    const c3 = try corpoBusca(a, &b);
    defer a.free(c3);
    try t.expectEqualStrings("{\"limit\":50,\"sort\":1,\"or_query\":{\"user_id\":{\"or_query\":[\"123456789012345678\"]}}}", c3);
    b = Busca.com("a\"b", 0, .recentes);
    const c4 = try corpoBusca(a, &b);
    defer a.free(c4);
    try t.expect(std.mem.indexOf(u8, c4, "\"a\\\"b\"") != null);
    try t.expect(pareceId("12345") == null and pareceId("1234567890123456ab") == null);
}

test "membros admin: busca corta sem partir caractere e compara" {
    var long: [120]u8 = @splat('a');
    long[99] = 0xC3;
    long[100] = 0xA7;
    const b = Busca.com(&long, 0, .recentes);
    try t.expectEqual(@as(usize, 99), b.texto().len);
    var x = Busca.com("ana", 1, .recentes);
    const y = Busca.com("ana", 1, .recentes);
    x.depois = .{ .user = 1, .entrou_ms = 2 };
    try t.expect(x.mesma(&y));
    try t.expect(!x.mesma(&Busca.com("ana", 2, .recentes)));
}

test "membros admin: próxima página" {
    var list: [pagina]Membro = undefined;
    for (&list, 0..) |*m, i| m.* = .{ .id = i + 1, .entrou_ms = @intCast(1000 + i) };
    const c = proxima(&list, pagina).?;
    try t.expectEqual(@as(Id, pagina), c.user);
    try t.expectEqual(@as(i64, 1000 + pagina - 1), c.entrou_ms);
    try t.expect(proxima(list[0..10], 10) == null);
    list[pagina - 1].entrou_ms = 0;
    try t.expect(proxima(&list, pagina) == null);
}

test "membros admin: dar e tirar cargo" {
    const r: types.Role = .{ .id = 40, .guild = 9, .name = "x", .position = 4 };
    try t.expect(podeMexerCargo(false, true, 5, 50, r));
    try t.expect(!podeMexerCargo(false, true, 4, 41, r));
    try t.expect(podeMexerCargo(false, true, 4, 39, r));
    try t.expect(!podeMexerCargo(false, false, 9, 1, r));
    try t.expect(podeMexerCargo(true, false, 0, 0, r));
    try t.expect(!podeMexerCargo(true, true, 9, 1, .{ .id = 9, .guild = 9, .name = "@everyone" }));
    try t.expect(!podeMexerCargo(true, true, 9, 1, .{ .id = 10, .guild = 9, .name = "bot", .managed = true, .position = 1 }));
    var b: [96]u8 = undefined;
    try t.expectEqualStrings("/guilds/1/members/2/roles/3", try caminhoCargo(&b, 1, 2, 3));
}
