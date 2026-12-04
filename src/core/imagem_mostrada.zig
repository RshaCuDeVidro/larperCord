//! A última imagem que cada ícone mostrou (os servidores na barra). Enquanto a de agora
//! carrega (outro tamanho pedido, um hash novo que o GUILD_UPDATE trouxe, a textura que
//! saiu da GPU), quem desenha mostra a de antes: um ícone que já apareceu nunca volta para
//! a sigla. Sem GPU nem ImGui: quem procura as imagens é quem chama (`images`), e os
//! testes usam um de mentira. Tamanho fixo, sem alocar: um lugar por servidor da conta
//! (o Discord deixa entrar em até 200).
const std = @import("std");

/// O endereço mais longo guardado (o do CDN tem uns 100); maior que isso não é lembrado.
pub const max_url = 160;
const cap = 256;
/// Quantos lugares a busca olha a partir do primeiro (cheio: o primeiro é trocado).
const probe = 8;

pub const Shown = struct {
    slots: [cap]Slot = @splat(.{}),
    /// Vezes que um ícone que já tinha aparecido ficou sem imagem nenhuma (a de antes
    /// também saiu do cache): o QA confere que fica em zero.
    fallbacks: u32 = 0,

    const Slot = struct { id: u64 = 0, len: u8 = 0, px: f32 = 0, url: [max_url]u8 = undefined };

    /// A imagem para `id`: a de `url` em `px` pixels, se já está pronta (e ela vira a
    /// última); senão a última que ficou pronta, se ainda está no cache; senão null (quem
    /// chama desenha a sigla). `images.ready(url, px)` pede a imagem (a nova continua
    /// carregando) e `images.peek(url, px)` só olha (a de antes não é pedida de novo).
    pub fn pick(s: *Shown, comptime T: type, id: u64, url: []const u8, px: f32, images: anytype) ?T {
        if (images.ready(url, px)) |t| {
            s.note(id, url, px);
            return t;
        }
        const slot = s.find(id) orelse return null;
        const same = slot.px == px and std.mem.eql(u8, slot.url[0..slot.len], url);
        if (!same) if (images.peek(slot.url[0..slot.len], slot.px)) |t| return t;
        s.fallbacks +%= 1;
        return null;
    }

    /// O que `id` mostrou por último, se lembra.
    pub fn last(s: *Shown, id: u64) ?[]const u8 {
        const slot = s.find(id) orelse return null;
        return slot.url[0..slot.len];
    }

    fn start(id: u64) usize {
        return @intCast(std.hash.int(id) % cap);
    }

    fn find(s: *Shown, id: u64) ?*Slot {
        if (id == 0) return null;
        for (0..probe) |k| {
            const slot = &s.slots[(start(id) + k) % cap];
            if (slot.id == id) return slot;
            if (slot.id == 0) return null;
        }
        return null;
    }

    fn note(s: *Shown, id: u64, url: []const u8, px: f32) void {
        if (id == 0 or url.len > max_url) return;
        const slot = s.find(id) orelse for (0..probe) |k| {
            const free = &s.slots[(start(id) + k) % cap];
            if (free.id == 0) break free;
        } else &s.slots[start(id)];
        slot.id = id;
        slot.px = px;
        slot.len = @intCast(url.len);
        @memcpy(slot.url[0..url.len], url);
    }
};

const Fake = struct {
    ready_keys: std.ArrayList([]const u8) = .empty,
    asked: std.ArrayList([]const u8) = .empty,
    arena: std.mem.Allocator,

    fn key(f: *Fake, url: []const u8, px: f32) []const u8 {
        return std.fmt.allocPrint(f.arena, "{d} {s}", .{ px, url }) catch unreachable;
    }
    fn has(f: *Fake, k: []const u8) bool {
        for (f.ready_keys.items) |r| if (std.mem.eql(u8, r, k)) return true;
        return false;
    }
    fn arrive(f: *Fake, url: []const u8, px: f32) void {
        f.ready_keys.append(f.arena, f.key(url, px)) catch unreachable;
    }
    fn evict(f: *Fake, url: []const u8, px: f32) void {
        const k = f.key(url, px);
        for (f.ready_keys.items, 0..) |r, i| if (std.mem.eql(u8, r, k)) {
            _ = f.ready_keys.swapRemove(i);
            return;
        };
    }
    fn askedFor(f: *Fake, url: []const u8, px: f32) bool {
        const k = f.key(url, px);
        for (f.asked.items) |a| if (std.mem.eql(u8, a, k)) return true;
        return false;
    }
    // A "textura" é o próprio endereço, para o teste ver qual veio.
    pub fn ready(f: *Fake, url: []const u8, px: f32) ?[]const u8 {
        const k = f.key(url, px);
        f.asked.append(f.arena, k) catch unreachable;
        return if (f.has(k)) url else null;
    }
    pub fn peek(f: *Fake, url: []const u8, px: f32) ?[]const u8 {
        return if (f.has(f.key(url, px))) url else null;
    }
};

test "ícone que já apareceu não volta para a sigla enquanto o novo carrega" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Fake = .{ .arena = arena.allocator() };
    var s: Shown = .{};
    const a = "https://cdn.discordapp.com/icons/1/abc.png?size=128";
    const b = "https://cdn.discordapp.com/icons/1/def.png?size=128";
    // Ainda carregando e nunca mostrado: a sigla, sem contar como volta.
    try std.testing.expect(s.pick([]const u8, 1, a, 48, &f) == null);
    try std.testing.expectEqual(0, s.fallbacks);
    f.arrive(a, 48);
    try std.testing.expectEqualStrings(a, s.pick([]const u8, 1, a, 48, &f).?);
    // Outro tamanho (o clique encolhia o ícone): o de antes fica, e o novo é pedido.
    try std.testing.expectEqualStrings(a, s.pick([]const u8, 1, a, 46, &f).?);
    try std.testing.expect(f.askedFor(a, 46));
    // Hash novo: o de antes até o novo chegar, e aí o novo vira o lembrado.
    try std.testing.expectEqualStrings(a, s.pick([]const u8, 1, b, 48, &f).?);
    f.arrive(b, 48);
    try std.testing.expectEqualStrings(b, s.pick([]const u8, 1, b, 48, &f).?);
    try std.testing.expectEqualStrings(b, s.last(1).?);
    try std.testing.expectEqual(0, s.fallbacks);
    // Outro servidor nunca mostrado: a sigla, e nada pedido do primeiro.
    try std.testing.expect(s.pick([]const u8, 2, "https://cdn.discordapp.com/icons/2/x.png", 48, &f) == null);
    try std.testing.expectEqual(0, s.fallbacks);
    // A de antes também saiu do cache: aí não há o que mostrar, e isso conta.
    f.evict(b, 48);
    try std.testing.expect(s.pick([]const u8, 1, b, 48, &f) == null);
    try std.testing.expectEqual(1, s.fallbacks);
}

test "ícone: muitos servidores e endereço longo demais" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Fake = .{ .arena = arena.allocator() };
    var s: Shown = .{};
    var ub: [64]u8 = undefined;
    // Mais servidores que lugares: os últimos lembrados continuam certos.
    var id: u64 = 1;
    while (id <= 400) : (id += 1) {
        const url = std.fmt.bufPrint(&ub, "https://cdn/{d}.png", .{id}) catch unreachable;
        f.arrive(url, 48);
        _ = s.pick([]const u8, id, url, 48, &f);
        try std.testing.expectEqualStrings(url, s.last(id).?);
    }
    try std.testing.expectEqualStrings("https://cdn/400.png", s.last(400).?);
    // Endereço maior que o lugar: mostra, mas não lembra.
    const long = "https://cdn.discordapp.com/" ++ @as([200]u8, @splat('x'));
    f.arrive(long, 48);
    try std.testing.expect(s.pick([]const u8, 9999, long, 48, &f) != null);
    try std.testing.expect(s.last(9999) == null);
    try std.testing.expect(s.last(0) == null);
}
