//! "Explorar canais" do Discord (os servidores com boas-vindas): a pessoa escolhe quais
//! canais e categorias aparecem na lista dela, e o resto some. Mora nas configurações do
//! servidor na conta (user guild settings, docs.discord.food): o bit OPT_IN_CHANNELS_ON
//! do servidor esconde o que não foi escolhido, OPT_IN_CHANNELS_OFF mostra tudo, e o bit
//! OPT_IN_ENABLED da exceção de um canal (ou de uma categoria inteira) o escolhe.
//!
//! Aqui: o que fica à vista, o que muda num clique (como o cliente oficial faz) e o corpo
//! do PATCH /users/@me/guilds/{id}/settings. Tudo puro e testado; a tela é
//! ui/explorar_canais.zig e o pedido sai por app_conta.zig.
const std = @import("std");
const types = @import("types.zig");
const conta = @import("conta.zig");
const Id = types.Id;

pub const opt_in_off: u32 = 1 << 13;
pub const opt_in_on: u32 = 1 << 14;
pub const opt_in_enabled: u32 = 1 << 12;
/// O Discord limita um servidor a 500 canais: um pedido nunca passa disso.
pub const max_canais = 500;

/// O servidor esconde o que a pessoa não escolheu?
pub fn modoEscolha(gs: ?*const conta.GuildSettings) bool {
    const s = gs orelse return false;
    return s.flags & opt_in_on != 0;
}

fn flagsDe(gs: ?*const conta.GuildSettings, id: Id) u32 {
    const s = gs orelse return 0;
    return if (s.override(id)) |o| o.flags else 0;
}

fn escolhido(gs: ?*const conta.GuildSettings, id: Id) bool {
    return flagsDe(gs, id) & opt_in_enabled != 0;
}

/// A pessoa escolheu este canal (ou a categoria dele)? Fora do modo de escolha, tudo está.
/// É o que a caixinha de "Explorar canais" mostra.
pub fn seguido(gs: ?*const conta.GuildSettings, id: Id, parent: Id, categoria: bool) bool {
    if (!modoEscolha(gs)) return true;
    if (escolhido(gs, id)) return true;
    return !categoria and parent != 0 and escolhido(gs, parent);
}

/// O canal aparece na lista de canais? Como `seguido`, e o aberto e o da call ficam
/// (tirar o que está aberto não pode deixar a tela sem nada).
pub fn listado(gs: ?*const conta.GuildSettings, id: Id, parent: Id, categoria: bool, aberto: bool) bool {
    return aberto or seguido(gs, id, parent, categoria);
}

/// Um canal ou categoria que dá para escolher (sem threads; só os que a pessoa vê).
pub const Canal = struct { id: Id, parent: Id = 0, categoria: bool = false };

pub const Mudanca = union(enum) {
    /// "Mostrar todos os canais": ligado sai do modo de escolha.
    mostrar_tudo: bool,
    /// Escolher (true) ou tirar um canal ou categoria.
    canal: struct { id: Id, listar: bool },
};

/// O que vai no pedido: os bits do servidor (null = não mudam) e os de cada exceção que
/// muda (completos: os outros bits de cada uma ficam como estavam).
pub const Plano = struct {
    flags: ?u32 = null,
    canais: []const [2]u64 = &.{},

    pub fn deinit(p: Plano, gpa: std.mem.Allocator) void {
        if (p.canais.len > 0) gpa.free(p.canais);
    }
};

const Mapa = std.AutoArrayHashMapUnmanaged(Id, u32);

/// Planeja como o cliente oficial: sair de "mostrar tudo" pela primeira vez escolhe
/// todas as categorias e os canais soltos (só o que foi tirado some); tirar uma categoria
/// tira os canais dela; tirar um canal de uma categoria escolhida troca a categoria pelos
/// irmãos. null = nada a mandar.
pub fn planejar(gpa: std.mem.Allocator, gs: ?*const conta.GuildSettings, canais: []const Canal, m: Mudanca) !?Plano {
    const atual: u32 = if (gs) |s| s.flags else 0;
    var mudou: Mapa = .empty;
    defer mudou.deinit(gpa);
    // O que a pessoa pediu vai mesmo sem mudar (outro aparelho pode ter mudado antes).
    var pedidos: std.ArrayList(Id) = .empty;
    defer pedidos.deinit(gpa);
    const Op = struct {
        fn efetivo(mp: *const Mapa, g: ?*const conta.GuildSettings, id: Id) u32 {
            return mp.get(id) orelse flagsDe(g, id);
        }
        fn por(mp: *Mapa, a: std.mem.Allocator, g: ?*const conta.GuildSettings, id: Id, on: bool) !void {
            const antes = efetivo(mp, g, id);
            try mp.put(a, id, if (on) antes | opt_in_enabled else antes & ~opt_in_enabled);
        }
    };
    // Nunca usou o modo de escolha (nenhum bit e nada escolhido): começa com tudo escolhido.
    var algum = false;
    if (gs) |s| for (s.overrides) |o| {
        if (o.flags & opt_in_enabled != 0) algum = true;
    };
    const novo = atual & (opt_in_on | opt_in_off) == 0 and !algum;
    const semear = struct {
        fn f(mp: *Mapa, a: std.mem.Allocator, g: ?*const conta.GuildSettings, cs: []const Canal) !void {
            for (cs) |ch| {
                const topo = ch.categoria or ch.parent == 0 or for (cs) |p| {
                    if (p.categoria and p.id == ch.parent) break false;
                } else true;
                if (topo) try Op.por(mp, a, g, ch.id, true);
            }
        }
    }.f;
    var flags = atual;
    switch (m) {
        .mostrar_tudo => |on| {
            if (on) flags = (atual & ~opt_in_on) | opt_in_off else {
                if (novo) try semear(&mudou, gpa, gs, canais);
                flags = (atual & ~opt_in_off) | opt_in_on;
            }
        },
        .canal => |x| {
            const alvo = for (canais) |ch| {
                if (ch.id == x.id) break ch;
            } else return null;
            try pedidos.append(gpa, alvo.id);
            if (!modoEscolha(gs) and novo) try semear(&mudou, gpa, gs, canais);
            if (alvo.categoria) {
                try Op.por(&mudou, gpa, gs, alvo.id, x.listar);
                if (!x.listar) for (canais) |ch| if (!ch.categoria and ch.parent == alvo.id) {
                    try pedidos.append(gpa, ch.id);
                    try Op.por(&mudou, gpa, gs, ch.id, false);
                };
            } else if (x.listar) {
                try Op.por(&mudou, gpa, gs, alvo.id, true);
            } else {
                try Op.por(&mudou, gpa, gs, alvo.id, false);
                // Uma categoria escolhida mostra todos os canais dela: escolhe os irmãos.
                if (alvo.parent != 0 and Op.efetivo(&mudou, gs, alvo.parent) & opt_in_enabled != 0) {
                    try Op.por(&mudou, gpa, gs, alvo.parent, false);
                    for (canais) |ch| if (!ch.categoria and ch.parent == alvo.parent and ch.id != alvo.id) try Op.por(&mudou, gpa, gs, ch.id, true);
                }
            }
            flags = (atual & ~opt_in_off) | opt_in_on;
        },
    }
    var out: std.ArrayList([2]u64) = .empty;
    errdefer out.deinit(gpa);
    var it = mudou.iterator();
    while (it.next()) |e| {
        const id = e.key_ptr.*;
        const v = e.value_ptr.*;
        if (v == flagsDe(gs, id) and std.mem.indexOfScalar(Id, pedidos.items, id) == null) continue;
        if (out.items.len == max_canais) break;
        try out.append(gpa, .{ id, v });
    }
    const muda_flags = flags != atual or m == .canal;
    if (!muda_flags and out.items.len == 0) {
        out.deinit(gpa);
        return null;
    }
    return .{ .flags = if (muda_flags) flags else null, .canais = try out.toOwnedSlice(gpa) };
}

/// Corpo do PATCH /users/@me/guilds/{id}/settings.
pub fn corpo(gpa: std.mem.Allocator, p: Plano) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    if (p.flags) |f| try out.print(gpa, "\"flags\":{d}", .{f});
    if (p.canais.len > 0) {
        try out.appendSlice(gpa, if (p.flags != null) ",\"channel_overrides\":{" else "\"channel_overrides\":{");
        for (p.canais, 0..) |ch, i| try out.print(gpa, "{s}\"{d}\":{{\"flags\":{d}}}", .{ if (i > 0) "," else "", ch[0], ch[1] });
        try out.append(gpa, '}');
    }
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// O que o Discord devolveria (a demonstração não tem servidor): as configurações de
/// agora com o plano aplicado. As exceções com `gpa`.
pub fn aplicado(gpa: std.mem.Allocator, cur: ?*const conta.GuildSettings, guild: Id, p: Plano) !conta.GuildSettings {
    var gs: conta.GuildSettings = if (cur) |s| s.* else .{ .guild = guild };
    gs.guild = guild;
    var list: std.ArrayList(conta.Override) = .empty;
    errdefer list.deinit(gpa);
    try list.appendSlice(gpa, gs.overrides);
    if (p.flags) |f| gs.flags = f;
    for (p.canais) |ch| {
        const o = for (list.items) |*x| {
            if (x.channel == ch[0]) break x;
        } else blk: {
            try list.append(gpa, .{ .channel = ch[0] });
            break :blk &list.items[list.items.len - 1];
        };
        o.flags = @intCast(ch[1]);
    }
    gs.overrides = try list.toOwnedSlice(gpa);
    return gs;
}

// --- Testes ---------------------------------------------------------------------------------

const testing = std.testing;

fn valorDe(p: Plano, id: Id) ?u64 {
    for (p.canais) |ch| if (ch[0] == id) return ch[1];
    return null;
}

test "explorar canais: o que aparece" {
    var ov = [_]conta.Override{ .{ .channel = 10, .flags = opt_in_enabled }, .{ .channel = 21, .flags = opt_in_enabled } };
    var gs: conta.GuildSettings = .{ .guild = 1, .flags = opt_in_on, .overrides = &ov };
    // Categoria 10 escolhida: ela e os canais dela; 21 escolhido sozinho; 22 não.
    try testing.expect(seguido(&gs, 10, 0, true));
    try testing.expect(seguido(&gs, 11, 10, false));
    try testing.expect(seguido(&gs, 21, 20, false));
    try testing.expect(!seguido(&gs, 22, 20, false));
    try testing.expect(!seguido(&gs, 20, 0, true));
    // O aberto fica mesmo sem estar escolhido.
    try testing.expect(listado(&gs, 22, 20, false, true));
    // Fora do modo de escolha (ou sem configurações), tudo aparece.
    gs.flags = opt_in_off;
    try testing.expect(seguido(&gs, 22, 20, false));
    try testing.expect(seguido(null, 22, 20, false));
}

test "explorar canais: o plano de cada clique" {
    const a = testing.allocator;
    const canais = [_]Canal{
        .{ .id = 1 },
        .{ .id = 10, .categoria = true },
        .{ .id = 11, .parent = 10 },
        .{ .id = 12, .parent = 10 },
        .{ .id = 20, .categoria = true },
        .{ .id = 21, .parent = 20 },
    };
    // Servidor que nunca usou: tirar o 11 escolhe tudo o de cima e troca a categoria 10
    // pelo irmão 12. Os outros bits da exceção ficam (o 12 já tinha 2048, "favorito").
    var ov0 = [_]conta.Override{.{ .channel = 12, .flags = 2048 }};
    const gs0: conta.GuildSettings = .{ .guild = 5, .flags = 1 << 11, .overrides = &ov0 };
    const p = (try planejar(a, &gs0, &canais, .{ .canal = .{ .id = 11, .listar = false } })).?;
    defer p.deinit(a);
    try testing.expectEqual(@as(?u32, (1 << 11) | opt_in_on), p.flags);
    try testing.expectEqual(@as(?u64, opt_in_enabled), valorDe(p, 1));
    // A categoria 10 foi escolhida e tirada no mesmo pedido: como no Discord ela já não
    // estava escolhida, nem vai.
    try testing.expect(valorDe(p, 10) == null);
    try testing.expectEqual(@as(?u64, 0), valorDe(p, 11));
    try testing.expectEqual(@as(?u64, 2048 | opt_in_enabled), valorDe(p, 12));
    try testing.expectEqual(@as(?u64, opt_in_enabled), valorDe(p, 20));
    try testing.expect(valorDe(p, 21) == null);
    // Já no modo de escolha: tirar uma categoria tira os canais dela.
    var ov1 = [_]conta.Override{ .{ .channel = 20, .flags = opt_in_enabled }, .{ .channel = 21, .flags = opt_in_enabled } };
    const gs1: conta.GuildSettings = .{ .guild = 5, .flags = opt_in_on, .overrides = &ov1 };
    const p2 = (try planejar(a, &gs1, &canais, .{ .canal = .{ .id = 20, .listar = false } })).?;
    defer p2.deinit(a);
    try testing.expectEqual(@as(?u64, 0), valorDe(p2, 20));
    try testing.expectEqual(@as(?u64, 0), valorDe(p2, 21));
    try testing.expect(valorDe(p2, 1) == null);
    // Escolher um canal só ele.
    const p3 = (try planejar(a, &gs1, &canais, .{ .canal = .{ .id = 11, .listar = true } })).?;
    defer p3.deinit(a);
    try testing.expectEqual(@as(usize, 1), p3.canais.len);
    try testing.expectEqual(@as(?u64, opt_in_enabled), valorDe(p3, 11));
    // "Mostrar todos os canais": só os bits do servidor; a escolha guardada fica.
    const p4 = (try planejar(a, &gs1, &canais, .{ .mostrar_tudo = true })).?;
    defer p4.deinit(a);
    try testing.expectEqual(@as(?u32, opt_in_off), p4.flags);
    try testing.expectEqual(@as(usize, 0), p4.canais.len);
    // Já mostrando tudo: nada a mandar.
    const gs_off: conta.GuildSettings = .{ .guild = 5, .flags = opt_in_off, .overrides = &ov1 };
    try testing.expect(try planejar(a, &gs_off, &canais, .{ .mostrar_tudo = true }) == null);
    // Um canal que não está na lista: nada.
    try testing.expect(try planejar(a, &gs1, &canais, .{ .canal = .{ .id = 99, .listar = true } }) == null);
}

test "explorar canais: o corpo e o que a demonstração aplica" {
    const a = testing.allocator;
    const plano: Plano = .{ .flags = opt_in_on, .canais = &.{ .{ 11, opt_in_enabled }, .{ 12, 0 } } };
    const b = try corpo(a, plano);
    defer a.free(b);
    try testing.expectEqualStrings("{\"flags\":16384,\"channel_overrides\":{\"11\":{\"flags\":4096},\"12\":{\"flags\":0}}}", b);
    const b2 = try corpo(a, .{ .flags = opt_in_off });
    defer a.free(b2);
    try testing.expectEqualStrings("{\"flags\":8192}", b2);
    var ov = [_]conta.Override{.{ .channel = 12, .flags = opt_in_enabled, .muted = true }};
    const cur: conta.GuildSettings = .{ .guild = 5, .overrides = &ov };
    const gs = try aplicado(a, &cur, 5, plano);
    defer a.free(gs.overrides);
    try testing.expectEqual(opt_in_on, gs.flags);
    try testing.expect(seguido(&gs, 11, 10, false));
    try testing.expect(!seguido(&gs, 12, 10, false));
    // O resto da exceção (silenciado) fica.
    try testing.expect(gs.override(12).?.muted);
}
