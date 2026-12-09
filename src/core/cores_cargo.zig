//! As cores de um cargo como o Discord manda em `colors` (o objeto do cargo, Role Colors):
//! a primária (a mesma do `color` antigo), a secundária, que faz um degradê de duas, e a
//! terciária, que só existe no estilo holográfico (o único trio que o Discord aceita). Os
//! servidores com o recurso ENHANCED_ROLE_COLORS escolhem; os outros só têm a primária.
//!
//! Aqui só a conta: ler o JSON, a cor em cada ponto do degradê (o nome vai da esquerda para
//! a direita, da primária para a última) e o corpo que o editor de cargos manda. Quem pinta
//! é ui/widgets.zig.
const std = @import("std");
const j = @import("../net/jsonx.zig");
const Value = std.json.Value;

pub const Cores = struct {
    primaria: u32 = 0,
    secundaria: ?u32 = null,
    terciaria: ?u32 = null,

    /// Mais de uma cor: o nome sai em degradê.
    pub fn degrade(c: Cores) bool {
        return c.primaria != 0 and c.secundaria != null;
    }

    pub fn holografico(c: Cores) bool {
        return c.degrade() and c.terciaria != null;
    }

    /// As paradas do degradê, da esquerda para a direita (2 ou 3; 1 = cor única).
    pub fn paradas(c: Cores, out: *[3]u32) []const u32 {
        out[0] = c.primaria;
        if (!c.degrade()) return out[0..1];
        out[1] = c.secundaria.?;
        if (c.terciaria) |ter| {
            out[2] = ter;
            return out[0..3];
        }
        return out[0..2];
    }
};

/// O trio do estilo holográfico, o único com terceira cor que o Discord aceita.
pub const holografico: Cores = .{ .primaria = 11127295, .secundaria = 16759788, .terciaria = 16761760 };

fn cor(v: ?Value) ?u32 {
    const n = j.int(v) orelse return null;
    return @intCast(std.math.clamp(n, 0, 0xffffff));
}

/// As cores de um objeto de cargo: `colors`, quando veio, senão o `color` antigo.
pub fn ler(role: Value) Cores {
    const antiga = cor(j.get(role, "color")) orelse 0;
    const cs = j.get(role, "colors") orelse return .{ .primaria = antiga };
    if (cs != .object) return .{ .primaria = antiga };
    var out: Cores = .{ .primaria = cor(j.get(cs, "primary_color")) orelse antiga };
    // Sem primária (cargo sem cor), o resto não conta: o nome fica sem cor de cargo.
    if (out.primaria == 0) return out;
    out.secundaria = cor(j.get(cs, "secondary_color"));
    if (out.secundaria != null) out.terciaria = cor(j.get(cs, "tertiary_color"));
    return out;
}

fn canal(rgb: u32, shift: u5) f32 {
    return @floatFromInt((rgb >> shift) & 0xff);
}

fn mistura(a: u32, b: u32, k: f32) u32 {
    var out: u32 = 0;
    inline for (.{ 16, 8, 0 }) |sh| {
        const v = canal(a, sh) + (canal(b, sh) - canal(a, sh)) * k;
        out |= @as(u32, @intFromFloat(std.math.clamp(@round(v), 0, 255))) << sh;
    }
    return out;
}

/// A cor (RGB) no ponto `t` do degradê, de 0 (esquerda) a 1 (direita). Com três paradas,
/// a do meio fica em 0,5.
pub fn corEm(c: Cores, ponto: f32) u32 {
    var buf: [3]u32 = undefined;
    const p = c.paradas(&buf);
    const k = std.math.clamp(ponto, 0, 1);
    if (p.len == 1) return p[0];
    if (p.len == 2) return mistura(p[0], p[1], k);
    return if (k < 0.5) mistura(p[0], p[1], k * 2) else mistura(p[1], p[2], (k - 0.5) * 2);
}

/// O brilho que corre pelo nome holográfico: o ponto `t` deslocado de `fase` (0 a 1, uma
/// volta) num vai e volta, para não haver emenda quando a volta recomeça. Com fase 0 é o
/// próprio `t` (o nome parado é o mesmo degradê).
pub fn correr(ponto: f32, fase: f32) f32 {
    const s = @mod(std.math.clamp(ponto, 0, 1) * 0.5 + fase, 1.0);
    return if (s <= 0.5) s * 2 else (1 - s) * 2;
}

/// `"colors":{...}` para o POST e o PATCH de um cargo (o `color` antigo não vai junto: com
/// os dois, o Discord fica com o `colors`).
pub fn escrever(out: *std.ArrayList(u8), gpa: std.mem.Allocator, c: Cores) !void {
    try out.print(gpa, "\"colors\":{{\"primary_color\":{d},\"secondary_color\":", .{c.primaria & 0xffffff});
    if (c.degrade()) try out.print(gpa, "{d}", .{c.secundaria.? & 0xffffff}) else try out.appendSlice(gpa, "null");
    try out.appendSlice(gpa, ",\"tertiary_color\":");
    if (c.holografico()) try out.print(gpa, "{d}", .{c.terciaria.? & 0xffffff}) else try out.appendSlice(gpa, "null");
    try out.append(gpa, '}');
}

const t = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}

test "cores do cargo: ler o colors e o color antigo" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const so = ler(try parse(a, "{\"color\":3447003}"));
    try t.expectEqual(@as(u32, 3447003), so.primaria);
    try t.expect(!so.degrade());
    const solida = ler(try parse(a, "{\"color\":3447003,\"colors\":{\"primary_color\":3447003,\"secondary_color\":null,\"tertiary_color\":null}}"));
    try t.expect(!solida.degrade() and solida.primaria == 3447003);
    const dg = ler(try parse(a, "{\"color\":16711680,\"colors\":{\"primary_color\":16711680,\"secondary_color\":255,\"tertiary_color\":null}}"));
    try t.expect(dg.degrade() and !dg.holografico());
    try t.expectEqual(@as(?u32, 255), dg.secundaria);
    const holo = ler(try parse(a, "{\"color\":11127295,\"colors\":{\"primary_color\":11127295,\"secondary_color\":16759788,\"tertiary_color\":16761760}}"));
    try t.expect(holo.holografico());
    try t.expectEqual(holografico, holo);
    // Sem cor nenhuma: o resto não conta.
    const sem = ler(try parse(a, "{\"color\":0,\"colors\":{\"primary_color\":0,\"secondary_color\":255}}"));
    try t.expect(sem.primaria == 0 and !sem.degrade());
    // Terciária sem secundária não existe.
    const so_ter = ler(try parse(a, "{\"colors\":{\"primary_color\":10,\"secondary_color\":null,\"tertiary_color\":20}}"));
    try t.expect(!so_ter.degrade() and so_ter.terciaria == null);
}

test "cores do cargo: a cor em cada ponto do degradê" {
    const dg: Cores = .{ .primaria = 0xff0000, .secundaria = 0x0000ff };
    try t.expectEqual(@as(u32, 0xff0000), corEm(dg, 0));
    try t.expectEqual(@as(u32, 0x0000ff), corEm(dg, 1));
    try t.expectEqual(@as(u32, 0x800080), corEm(dg, 0.5));
    // Fora de 0..1 fica na ponta.
    try t.expectEqual(@as(u32, 0x0000ff), corEm(dg, 3));
    const tres: Cores = .{ .primaria = 0x000000 + 1, .secundaria = 0x00ff00, .terciaria = 0xffffff };
    try t.expectEqual(@as(u32, 0x00ff00), corEm(tres, 0.5));
    try t.expectEqual(@as(u32, 0xffffff), corEm(tres, 1));
    const so: Cores = .{ .primaria = 0x123456 };
    try t.expectEqual(@as(u32, 0x123456), corEm(so, 0.7));
    var buf: [3]u32 = undefined;
    try t.expectEqual(@as(usize, 3), holografico.paradas(&buf).len);
}

test "cores do cargo: o brilho que corre no holográfico" {
    // Parado, é o próprio degradê.
    for ([_]f32{ 0, 0.25, 0.5, 1 }) |x| try t.expectApproxEqAbs(x, correr(x, 0), 1e-6);
    // Sem emenda: o fim de uma volta encontra o começo da outra.
    try t.expectApproxEqAbs(correr(0.3, 0), correr(0.3, 1), 1e-5);
    // Sempre dentro do degradê.
    var f: f32 = 0;
    while (f < 1) : (f += 0.05) {
        const v = correr(0.8, f);
        try t.expect(v >= 0 and v <= 1);
    }
}

test "cores do cargo: o corpo do editor" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try escrever(&out, t.allocator, .{ .primaria = 0xff0000, .secundaria = 0x0000ff });
    try t.expectEqualStrings("\"colors\":{\"primary_color\":16711680,\"secondary_color\":255,\"tertiary_color\":null}", out.items);
    out.clearRetainingCapacity();
    try escrever(&out, t.allocator, .{ .primaria = 0x3498db });
    try t.expectEqualStrings("\"colors\":{\"primary_color\":3447003,\"secondary_color\":null,\"tertiary_color\":null}", out.items);
    out.clearRetainingCapacity();
    try escrever(&out, t.allocator, holografico);
    try t.expectEqualStrings("\"colors\":{\"primary_color\":11127295,\"secondary_color\":16759788,\"tertiary_color\":16761760}", out.items);
}
