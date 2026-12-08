//! A última mensagem de alguém num servidor, para o perfil (ui/ultima_msg.zig): o
//! guardado da sessão e o que fazer com cada resposta da busca do Discord. Uma pergunta
//! por pessoa e servidor; servidor que não deixa buscar (403) não é perguntado de novo;
//! "ainda indexando" e falha tentam outra vez mais tarde. Mensagem nova da pessoa que
//! chega ao vivo passa por cima do que veio da busca.
const std = @import("std");
const ev = @import("event.zig");
const Id = @import("types.zig").Id;

/// Os pedidos daqui têm o bit de cima ligado: a busca do app (ui/search.zig) conta de
/// 1 para cima e nunca chega nele.
pub const req_bit: u32 = 1 << 31;

pub fn owns(req: u32) bool {
    return req & req_bit != 0;
}

pub const Found = struct { channel: Id, id: Id };

const State = enum { loading, found, none, retry };

const Entry = struct {
    state: State = .loading,
    req: u32 = 0,
    channel: Id = 0,
    id: Id = 0,
    /// `retry`: perguntar de novo depois disto (ms).
    retry_at: i64 = 0,
};

/// Perfis abertos numa sessão: pouco. Passando disto, começa de novo.
const max_entries = 256;

pub const Cache = struct {
    /// (servidor, pessoa) → o que se sabe.
    entries: std.AutoHashMapUnmanaged([2]Id, Entry) = .empty,
    /// Servidores que não deixam buscar.
    forbidden: std.AutoHashMapUnmanaged(Id, void) = .empty,
    seq: u32 = 0,

    pub fn deinit(c: *Cache, gpa: std.mem.Allocator) void {
        c.entries.deinit(gpa);
        c.forbidden.deinit(gpa);
    }

    pub fn get(c: *const Cache, guild: Id, user: Id) ?Found {
        const e = c.entries.get(.{ guild, user }) orelse return null;
        if (e.state != .found) return null;
        return .{ .channel = e.channel, .id = e.id };
    }

    /// Precisa perguntar? Devolve o número do pedido (e já marca como esperando), ou
    /// null quando já se sabe, já foi perguntado ou o servidor não deixa.
    pub fn ask(c: *Cache, gpa: std.mem.Allocator, guild: Id, user: Id, now_ms: i64) ?u32 {
        if (guild == 0 or user == 0 or c.forbidden.contains(guild)) return null;
        const key: [2]Id = .{ guild, user };
        if (c.entries.getPtr(key)) |e| {
            if (e.state != .retry or now_ms < e.retry_at) return null;
        } else if (c.entries.count() >= max_entries) c.entries.clearRetainingCapacity();
        c.seq = (c.seq +% 1) & ~req_bit;
        if (c.seq == 0) c.seq = 1;
        const req = c.seq | req_bit;
        c.entries.put(gpa, key, .{ .state = .loading, .req = req }) catch return null;
        return req;
    }

    /// A resposta da busca. Os textos dos resultados ficam com quem chamou.
    pub fn deliver(c: *Cache, gpa: std.mem.Allocator, r: ev.SearchResults, now_ms: i64) void {
        var it = c.entries.iterator();
        while (it.next()) |kv| {
            const e = kv.value_ptr;
            if (e.req != r.req or e.state != .loading) continue;
            switch (r.status) {
                .ok => {
                    e.state = .none;
                    // Só uma do próprio autor (a busca já filtra; a demonstração também).
                    for (r.hits) |h| if (h.author == kv.key_ptr[1]) {
                        e.state = .found;
                        e.channel = h.channel;
                        e.id = h.id;
                        break;
                    };
                },
                .forbidden => {
                    e.state = .none;
                    c.forbidden.put(gpa, kv.key_ptr[0], {}) catch {};
                },
                .indexing => {
                    e.state = .retry;
                    e.retry_at = now_ms + @max(@as(i64, r.retry_ms), 2000);
                },
                // Sem resposta: de novo daqui a um minuto, se o perfil abrir.
                .failed, .rate_limited => {
                    e.state = .retry;
                    e.retry_at = now_ms + 60_000;
                },
            }
            return;
        }
    }

    /// Mensagem que chegou ao vivo: mais nova que a guardada, passa a ser a última.
    pub fn seen(c: *Cache, guild: Id, author: Id, channel: Id, id: Id) void {
        if (guild == 0 or id == 0) return;
        const e = c.entries.getPtr(.{ guild, author }) orelse return;
        if (e.state == .loading) return;
        if (e.state == .found and e.id >= id) return;
        e.* = .{ .state = .found, .channel = channel, .id = id };
    }
};

test "última mensagem: uma pergunta por pessoa, a resposta certa e o que chega depois" {
    const gpa = std.testing.allocator;
    var c: Cache = .{};
    defer c.deinit(gpa);
    const a = c.ask(gpa, 5, 7, 0).?;
    try std.testing.expect(owns(a));
    // Esperando ou já sabido: não pergunta de novo.
    try std.testing.expectEqual(@as(?u32, null), c.ask(gpa, 5, 7, 0));
    const b = c.ask(gpa, 6, 7, 0).?;
    try std.testing.expect(a != b);
    try std.testing.expectEqual(@as(?u32, null), c.ask(gpa, 0, 7, 0));
    // Resposta de outro pedido não mexe.
    c.deliver(gpa, .{ .req = 3, .status = .ok }, 0);
    try std.testing.expectEqual(@as(?Found, null), c.get(5, 7));
    var hits = [_]ev.SearchHit{
        .{ .channel = 50, .id = 900, .author = 8, .author_name = "", .content = "", .files = "" },
        .{ .channel = 51, .id = 800, .author = 7, .author_name = "", .content = "", .files = "" },
    };
    c.deliver(gpa, .{ .req = a, .status = .ok, .hits = &hits }, 0);
    try std.testing.expectEqual(@as(?Found, .{ .channel = 51, .id = 800 }), c.get(5, 7));
    // Uma mais nova que chega ao vivo passa por cima; uma mais velha, não.
    c.seen(5, 7, 52, 1000);
    c.seen(5, 7, 50, 10);
    try std.testing.expectEqual(@as(?Found, .{ .channel = 52, .id = 1000 }), c.get(5, 7));
    // Servidor que não deixa buscar: nada aparece e não pergunta mais ninguém de lá.
    c.deliver(gpa, .{ .req = b, .status = .forbidden }, 0);
    try std.testing.expectEqual(@as(?Found, null), c.get(6, 7));
    try std.testing.expectEqual(@as(?u32, null), c.ask(gpa, 6, 99, 0));
    // Ainda indexando: tenta de novo depois do prazo, não antes.
    const x = c.ask(gpa, 9, 1, 0).?;
    c.deliver(gpa, .{ .req = x, .status = .indexing, .retry_ms = 5000 }, 1000);
    try std.testing.expectEqual(@as(?u32, null), c.ask(gpa, 9, 1, 3000));
    try std.testing.expect(c.ask(gpa, 9, 1, 6000) != null);
    // Nenhuma mensagem dela: nada, até uma chegar ao vivo.
    const y = c.ask(gpa, 9, 2, 0).?;
    c.deliver(gpa, .{ .req = y, .status = .ok }, 0);
    try std.testing.expectEqual(@as(?Found, null), c.get(9, 2));
    c.seen(9, 2, 70, 77);
    try std.testing.expectEqual(@as(?Found, .{ .channel = 70, .id = 77 }), c.get(9, 2));
}
