//! "Mensagens em todos os servidores": tudo o que uma pessoa mandou nos servidores em
//! comum (e na DM com ela), numa lista só, da mais nova para a mais antiga. Usa a busca do
//! Discord (`GET /guilds/{id}/messages/search?author_id=…`, e a da DM), um pedido de cada
//! vez, com uma pausa entre eles: primeiro a primeira página de cada lugar; depois, só
//! quando a lista chega ao fim na tela, a página seguinte do lugar cuja mensagem mais
//! antiga já buscada é a mais nova (é de lá que vem a próxima na ordem). Paginação pelo
//! `max_id` (a busca por data deixa passar das 10 mil).
//!
//! "Ainda indexando" (202) espera o `retry_after` e tenta o mesmo lugar de novo; o 429
//! espera o que o Discord pediu antes de qualquer pedido; um lugar que não deixa buscar
//! (403) fica de fora. Nada é pedido sem a tela aberta. Puro e testado no `zig build test`.
const std = @import("std");
const ev = @import("event.zig");
const Id = @import("types.zig").Id;

/// Os pedidos daqui têm este bit (a última mensagem do perfil usa o de cima, e a busca do
/// app conta de 1 para cima e nunca chega nele).
pub const req_bit: u32 = 1 << 30;

pub fn owns(req: u32) bool {
    return req & req_bit != 0 and req & (1 << 31) == 0;
}

/// Entre um pedido e outro.
pub const pausa_ms: i64 = 1200;
/// "Ainda indexando": quantas vezes tenta o mesmo lugar.
pub const max_tentativas = 6;
/// Falha de rede: quantas vezes tenta de novo, e depois de quanto.
pub const max_falhas = 2;
pub const espera_falha_ms: i64 = 10_000;
/// Mensagens guardadas, no máximo (a lista para de pedir mais).
pub const max_resultados = 2000;
/// O texto de cada uma, no máximo (o resto o clique mostra na conversa).
pub const max_texto = 400;

pub const Estado = enum { novo, esperando, pronto, fim, proibido, falhou };

pub const Alvo = struct {
    /// 0 = a DM (`channel`).
    guild: Id,
    channel: Id = 0,
    estado: Estado = .novo,
    /// O `max_id` da próxima página (0 = a primeira).
    cursor: Id = 0,
    /// A mensagem mais antiga já buscada daqui (maxInt = nenhuma ainda).
    mais_antiga: Id = std.math.maxInt(Id),
    /// Em `esperando`: não antes disto.
    tentar_ms: i64 = 0,
    tentativas: u8 = 0,
    falhas: u8 = 0,
    total: u32 = 0,
    buscadas: u32 = 0,
    /// Em `esperando` por causa do 202: quantas mensagens o Discord já preparou.
    indexadas: u32 = 0,

    fn temMais(a: *const Alvo) bool {
        return a.estado == .pronto;
    }
};

pub const Resultado = struct {
    guild: Id,
    channel: Id,
    id: Id,
    content: []const u8,
    files: []const u8,
};

pub const Pedido = struct { req: u32, guild: Id, channel: Id, max_id: Id };

pub const Busca = struct {
    user: Id = 0,
    alvos: std.ArrayList(Alvo) = .empty,
    /// Da mais nova para a mais antiga (pelo ID, que é a data).
    resultados: std.ArrayList(Resultado) = .empty,
    no_ar: ?struct { req: u32, alvo: usize } = null,
    /// Nenhum pedido antes disto (a pausa, ou o 429).
    proximo_ms: i64 = 0,
    seq: u32 = 0,
    /// A tela chegou ao fim da lista: pode pedir a próxima página.
    querendo_mais: bool = false,

    pub fn deinit(b: *Busca, gpa: std.mem.Allocator) void {
        b.limparResultados(gpa);
        b.resultados.deinit(gpa);
        b.alvos.deinit(gpa);
        b.* = .{};
    }

    fn limparResultados(b: *Busca, gpa: std.mem.Allocator) void {
        for (b.resultados.items) |r| {
            gpa.free(r.content);
            gpa.free(r.files);
        }
        b.resultados.clearRetainingCapacity();
    }

    /// Começa de novo para `user` nesses lugares.
    pub fn iniciar(b: *Busca, gpa: std.mem.Allocator, user: Id, alvos: []const Alvo) !void {
        b.limparResultados(gpa);
        b.alvos.clearRetainingCapacity();
        try b.alvos.appendSlice(gpa, alvos);
        b.user = user;
        b.no_ar = null;
        b.proximo_ms = 0;
        b.querendo_mais = false;
    }

    /// Ainda tem lugar com página por buscar (ou esperando)?
    pub fn andando(b: *const Busca) bool {
        for (b.alvos.items) |a| switch (a.estado) {
            .novo, .esperando, .pronto => return true,
            else => {},
        };
        return false;
    }

    /// Algum lugar ainda está esperando a primeira página.
    pub fn primeiras(b: *const Busca) usize {
        var n: usize = 0;
        for (b.alvos.items) |a| if (a.mais_antiga == std.math.maxInt(Id) and (a.estado == .novo or a.estado == .esperando)) {
            n += 1;
        };
        return n;
    }

    pub fn indexando(b: *const Busca) ?*const Alvo {
        for (b.alvos.items) |*a| if (a.estado == .esperando and a.indexadas > 0) return a;
        return null;
    }

    fn escolher(b: *const Busca, now_ms: i64) ?usize {
        // Primeiro quem ainda não deu a primeira página (na ordem), ou a que esperava a vez.
        for (b.alvos.items, 0..) |a, i| switch (a.estado) {
            .novo => return i,
            .esperando => if (now_ms >= a.tentar_ms) return i,
            else => {},
        };
        if (!b.querendo_mais or b.resultados.items.len >= max_resultados) return null;
        // Depois, a próxima página de onde a próxima mensagem na ordem vem.
        var melhor: ?usize = null;
        for (b.alvos.items, 0..) |a, i| {
            if (!a.temMais()) continue;
            if (melhor == null or a.mais_antiga > b.alvos.items[melhor.?].mais_antiga) melhor = i;
        }
        return melhor;
    }

    /// O que pedir agora (já marcado como no ar), ou null.
    pub fn proximoPedido(b: *Busca, now_ms: i64) ?Pedido {
        if (b.no_ar != null or now_ms < b.proximo_ms) return null;
        const i = b.escolher(now_ms) orelse return null;
        b.seq = (b.seq +% 1) % req_bit;
        if (b.seq == 0) b.seq = 1;
        const req = b.seq | req_bit;
        b.no_ar = .{ .req = req, .alvo = i };
        const a = b.alvos.items[i];
        return .{ .req = req, .guild = a.guild, .channel = a.channel, .max_id = a.cursor };
    }

    /// A consulta de um pedido, como vai na URL (sem o `?`).
    pub fn params(buf: []u8, user: Id, max_id: Id) []const u8 {
        if (max_id != 0) return std.fmt.bufPrint(buf, "author_id={d}&sort_by=timestamp&sort_order=desc&include_nsfw=true&max_id={d}", .{ user, max_id }) catch "";
        return std.fmt.bufPrint(buf, "author_id={d}&sort_by=timestamp&sort_order=desc&include_nsfw=true", .{user}) catch "";
    }

    /// A resposta de um pedido daqui. Os textos dos resultados são copiados (o evento
    /// continua de quem chamou). false: não era o pedido no ar.
    pub fn entregar(b: *Busca, gpa: std.mem.Allocator, r: ev.SearchResults, now_ms: i64) !bool {
        const no_ar = b.no_ar orelse return false;
        if (no_ar.req != r.req or no_ar.alvo >= b.alvos.items.len) return false;
        b.no_ar = null;
        const a = &b.alvos.items[no_ar.alvo];
        b.proximo_ms = now_ms + pausa_ms;
        switch (r.status) {
            .ok => {
                const mais = a.mais_antiga != std.math.maxInt(Id);
                var novas: u32 = 0;
                for (r.hits) |h| {
                    // Só dela (a busca já filtra), e só o que é mais antigo que o cursor.
                    if (h.author != b.user or h.id == 0) continue;
                    if (a.cursor != 0 and h.id >= a.cursor) continue;
                    if (b.resultados.items.len >= max_resultados) break;
                    if (try b.inserir(gpa, .{ .guild = a.guild, .channel = h.channel, .id = h.id, .content = h.content, .files = h.files })) novas += 1;
                    a.mais_antiga = @min(a.mais_antiga, h.id);
                }
                a.total = r.total;
                a.buscadas += novas;
                a.tentativas = 0;
                a.falhas = 0;
                a.indexadas = 0;
                // Nada de novo (ou já veio tudo): este lugar acabou.
                if (novas == 0 or a.buscadas >= a.total) a.estado = .fim else {
                    a.estado = .pronto;
                    a.cursor = a.mais_antiga;
                }
                // Uma página a cada vez que a tela chega ao fim.
                if (mais) b.querendo_mais = false;
            },
            .indexing => {
                a.tentativas += 1;
                a.indexadas = @max(r.indexed, 1);
                if (a.tentativas > max_tentativas) a.estado = .falhou else {
                    a.estado = .esperando;
                    a.tentar_ms = now_ms + @max(@as(i64, r.retry_ms), 2000);
                }
            },
            .rate_limited => {
                // O 429 vale para todos os pedidos: ninguém antes do prazo.
                const espera = @max(@as(i64, r.retry_ms), 1000);
                a.estado = .esperando;
                a.tentar_ms = now_ms + espera;
                b.proximo_ms = now_ms + espera;
            },
            .forbidden => a.estado = .proibido,
            .failed => {
                a.falhas += 1;
                if (a.falhas > max_falhas) a.estado = .falhou else {
                    a.estado = .esperando;
                    a.tentar_ms = now_ms + espera_falha_ms;
                }
            },
        }
        return true;
    }

    /// No lugar certo da ordem (do ID maior para o menor), sem repetir.
    fn inserir(b: *Busca, gpa: std.mem.Allocator, r: Resultado) !bool {
        const lista = b.resultados.items;
        var lo: usize = 0;
        var hi: usize = lista.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (lista[mid].id > r.id) lo = mid + 1 else hi = mid;
        }
        if (lo < lista.len and lista[lo].id == r.id) return false;
        const content = try gpa.dupe(u8, cortar(r.content, max_texto));
        errdefer gpa.free(content);
        const files = try gpa.dupe(u8, cortar(r.files, 200));
        errdefer gpa.free(files);
        try b.resultados.insert(gpa, lo, .{ .guild = r.guild, .channel = r.channel, .id = r.id, .content = content, .files = files });
        return true;
    }
};

fn cortar(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var n = max;
    while (n > 0 and s[n] & 0xC0 == 0x80) n -= 1;
    return s[0..n];
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

fn hits(user: Id, channel: Id, ids: []const Id) [8]ev.SearchHit {
    var out: [8]ev.SearchHit = undefined;
    for (ids, 0..) |id, i| out[i] = .{ .channel = channel, .id = id, .author = user, .author_name = "", .content = "oi", .files = "" };
    return out;
}

test "busca da pessoa: a primeira página de cada lugar, uma de cada vez, com pausa" {
    const gpa = tt.allocator;
    var b: Busca = .{};
    defer b.deinit(gpa);
    try b.iniciar(gpa, 5, &.{ .{ .guild = 1 }, .{ .guild = 2 }, .{ .guild = 0, .channel = 9 } });
    const p1 = b.proximoPedido(0).?;
    try tt.expect(owns(p1.req));
    try tt.expectEqual(@as(Id, 1), p1.guild);
    try tt.expectEqual(@as(Id, 0), p1.max_id);
    // Com um no ar, nada mais.
    try tt.expect(b.proximoPedido(10) == null);
    var h1 = hits(5, 11, &.{ 100, 90 });
    try tt.expect(try b.entregar(gpa, .{ .req = p1.req, .status = .ok, .hits = h1[0..2], .total = 5 }, 1000));
    // A pausa.
    try tt.expect(b.proximoPedido(1000 + pausa_ms - 1) == null);
    const p2 = b.proximoPedido(1000 + pausa_ms).?;
    try tt.expectEqual(@as(Id, 2), p2.guild);
    var h2 = hits(5, 22, &.{ 95, 80, 90 });
    // Outra pessoa no meio (não devia vir, mas não entra) e um repetido.
    h2[2].author = 6;
    _ = try b.entregar(gpa, .{ .req = p2.req, .status = .ok, .hits = h2[0..3], .total = 2 }, 3000);
    const p3 = b.proximoPedido(3000 + pausa_ms).?;
    try tt.expectEqual(@as(Id, 0), p3.guild);
    try tt.expectEqual(@as(Id, 9), p3.channel);
    _ = try b.entregar(gpa, .{ .req = p3.req, .status = .ok, .hits = &.{}, .total = 0 }, 5000);
    // Juntas, da mais nova para a mais antiga.
    try tt.expectEqual(@as(usize, 4), b.resultados.items.len);
    const ids = [_]Id{ 100, 95, 90, 80 };
    for (ids, b.resultados.items) |id, r| try tt.expectEqual(id, r.id);
    try tt.expectEqual(@as(Id, 2), b.resultados.items[1].guild);
    // O servidor 2 já deu tudo (2 de 2), a DM não tem nada; o 1 tem mais, mas só quando a
    // tela pedir.
    try tt.expectEqual(Estado.fim, b.alvos.items[1].estado);
    try tt.expectEqual(Estado.fim, b.alvos.items[2].estado);
    try tt.expectEqual(Estado.pronto, b.alvos.items[0].estado);
    try tt.expect(b.proximoPedido(99_999) == null);
    b.querendo_mais = true;
    const p4 = b.proximoPedido(99_999).?;
    try tt.expectEqual(@as(Id, 1), p4.guild);
    try tt.expectEqual(@as(Id, 90), p4.max_id);
    var pb: [200]u8 = undefined;
    try tt.expectEqualStrings("author_id=5&sort_by=timestamp&sort_order=desc&include_nsfw=true&max_id=90", Busca.params(&pb, 5, p4.max_id));
    // A mesma página de novo (o Discord ignorou o max_id): nada novo, acabou.
    _ = try b.entregar(gpa, .{ .req = p4.req, .status = .ok, .hits = h1[0..2], .total = 5 }, 100_000);
    try tt.expectEqual(Estado.fim, b.alvos.items[0].estado);
    try tt.expect(!b.andando());
    try tt.expect(!b.querendo_mais);
}

test "busca da pessoa: a próxima página vem de onde a próxima mensagem na ordem está" {
    const gpa = tt.allocator;
    var b: Busca = .{};
    defer b.deinit(gpa);
    try b.iniciar(gpa, 5, &.{ .{ .guild = 1 }, .{ .guild = 2 } });
    var t: i64 = 0;
    const p1 = b.proximoPedido(t).?;
    var h1 = hits(5, 11, &.{ 100, 60 });
    _ = try b.entregar(gpa, .{ .req = p1.req, .status = .ok, .hits = h1[0..2], .total = 10 }, t);
    t += pausa_ms;
    const p2 = b.proximoPedido(t).?;
    var h2 = hits(5, 22, &.{ 95, 85 });
    _ = try b.entregar(gpa, .{ .req = p2.req, .status = .ok, .hits = h2[0..2], .total = 10 }, t);
    t += pausa_ms;
    b.querendo_mais = true;
    // O 2 parou no 85, o 1 no 60: a próxima depois do 85 pode ser do 2.
    try tt.expectEqual(@as(Id, 2), b.proximoPedido(t).?.guild);
}

test "busca da pessoa: indexando, 429, proibido e falha" {
    const gpa = tt.allocator;
    var b: Busca = .{};
    defer b.deinit(gpa);
    try b.iniciar(gpa, 5, &.{ .{ .guild = 1 }, .{ .guild = 2 }, .{ .guild = 3 } });
    // 1: ainda indexando, tenta de novo depois do retry_after (no mínimo 2 s).
    const p1 = b.proximoPedido(0).?;
    _ = try b.entregar(gpa, .{ .req = p1.req, .status = .indexing, .retry_ms = 500, .indexed = 42 }, 0);
    try tt.expectEqual(Estado.esperando, b.alvos.items[0].estado);
    try tt.expectEqual(@as(u32, 42), b.indexando().?.indexadas);
    // Enquanto o 1 espera, vai o 2: 429 de 5 s, ninguém pede antes.
    const p2 = b.proximoPedido(pausa_ms).?;
    try tt.expectEqual(@as(Id, 2), p2.guild);
    _ = try b.entregar(gpa, .{ .req = p2.req, .status = .rate_limited, .retry_ms = 5000 }, pausa_ms);
    try tt.expect(b.proximoPedido(pausa_ms + 4999) == null);
    // Depois do prazo, o 1 (o primeiro esperando que já pode).
    const p3 = b.proximoPedido(pausa_ms + 5000).?;
    try tt.expectEqual(@as(Id, 1), p3.guild);
    // Resposta de outro pedido: ignorada.
    try tt.expect(!try b.entregar(gpa, .{ .req = p3.req +% 7, .status = .ok }, 7000));
    _ = try b.entregar(gpa, .{ .req = p3.req, .status = .forbidden }, 7000);
    try tt.expectEqual(Estado.proibido, b.alvos.items[0].estado);
    // O 2 de novo (depois do 429), e o 3 falha até desistir.
    const p4 = b.proximoPedido(7000 + pausa_ms).?;
    try tt.expectEqual(@as(Id, 2), p4.guild);
    _ = try b.entregar(gpa, .{ .req = p4.req, .status = .ok, .total = 0 }, 9000);
    var now: i64 = 9000 + pausa_ms;
    var falhas: usize = 0;
    while (b.proximoPedido(now)) |p| {
        try tt.expectEqual(@as(Id, 3), p.guild);
        _ = try b.entregar(gpa, .{ .req = p.req, .status = .failed }, now);
        falhas += 1;
        now += espera_falha_ms;
    }
    try tt.expectEqual(@as(usize, max_falhas + 1), falhas);
    try tt.expectEqual(Estado.falhou, b.alvos.items[2].estado);
    // 202 demais: desiste também.
    try b.iniciar(gpa, 5, &.{.{ .guild = 1 }});
    now = 0;
    var n: usize = 0;
    while (b.proximoPedido(now)) |p| : (now += 60_000) {
        _ = try b.entregar(gpa, .{ .req = p.req, .status = .indexing, .retry_ms = 0 }, now);
        n += 1;
    }
    try tt.expectEqual(@as(usize, max_tentativas + 1), n);
    try tt.expectEqual(Estado.falhou, b.alvos.items[0].estado);
}
