//! O build do cliente web do Discord (`client_build_number`), como o próprio cliente
//! web sabe: a página https://discord.com/app traz `window.GLOBAL_ENV` com o
//! `"BUILD_NUMBER":"684317"`, e o JS lê de lá. Um número parado há meses é mais um
//! sinal de cliente que não é navegador (o número sobe todo dia).
//!
//! Aqui fica só a leitura da página e do cache em disco (sem rede, testado no `zig
//! build test`). A busca, numa thread que não segura nada, e a escolha do número de
//! cada abertura ficam em net/identidade.zig.
const std = @import("std");

/// O da página em 2026-12-02: vale até a primeira busca dar certo, e um número guardado
/// menor que ele (de uma versão velha do app) é trocado por ele.
pub const fallback: u32 = 684317;
/// Uma busca por dia, no máximo.
pub const validade_s: i64 = 24 * 60 * 60;
/// A página tinha 80 KB; muito maior que isso não é ela.
pub const max_pagina = 1024 * 1024;

/// O `BUILD_NUMBER` do `GLOBAL_ENV` da página. null = não está lá, ou não tem cara de
/// build (vazio, com letras, comprido demais ou pequeno demais).
pub fn fromPage(page: []const u8) ?u32 {
    const key = "\"BUILD_NUMBER\":\"";
    const at = std.mem.indexOf(u8, page, key) orelse return null;
    const rest = page[at + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest[0..@min(rest.len, 10)], '"') orelse return null;
    const digits = rest[0..end];
    if (digits.len < 6 or digits.len > 8) return null;
    for (digits) |ch| if (!std.ascii.isDigit(ch)) return null;
    return std.fmt.parseInt(u32, digits, 10) catch null;
}

/// O que fica no disco: o número e quando ele foi lido (segundos Unix).
pub const Cache = struct {
    number: u32,
    at: i64,

    /// "684317 1796228261\n"
    pub fn parse(data: []const u8) ?Cache {
        var it = std.mem.tokenizeAny(u8, data, " \t\r\n");
        const n = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
        const t = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
        if (it.next() != null or n == 0) return null;
        return .{ .number = n, .at = t };
    }

    pub fn write(c: Cache, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "{d} {d}\n", .{ c.number, c.at });
    }

    /// Lido há menos de um dia (um relógio que voltou no tempo não conta como recente).
    pub fn fresh(c: Cache, now: i64) bool {
        return now >= c.at and now - c.at < validade_s;
    }
};

/// O número desta abertura: o guardado, se não for mais velho que o do executável.
pub fn choose(cached: ?Cache) u32 {
    if (cached) |c| if (c.number >= fallback) return c.number;
    return fallback;
}

/// Um número lido da página que vale guardar (nunca abaixo do do executável: uma
/// página estranha não leva o app para trás).
pub fn accept(n: u32) bool {
    return n >= fallback;
}

test "build web: o número sai do GLOBAL_ENV da página" {
    // Um trecho da página de verdade (2026-12-02), sem o resto.
    const page =
        \\<script nonce="x">window.GLOBAL_ENV = {"NODE_ENV":"production","BUILT_AT":"1796199586432","HTML_TIMESTAMP":Date.now(),"BUILD_NUMBER":"684317","PROJECT_ENV":"production","RELEASE_CHANNEL":"stable","VERSION_HASH":"868a881f737ef645f5ac8bac432660e65127a51e","PRIMARY_DOMAIN":"discord.com"};</script>
    ;
    try std.testing.expectEqual(@as(?u32, 684317), fromPage(page));
    try std.testing.expectEqual(@as(?u32, 700001), fromPage("{\"BUILD_NUMBER\":\"700001\"}"));
    // O que não é um build fica de fora.
    for ([_][]const u8{
        "",
        "<html>sem nada</html>",
        "{\"BUILD_NUMBER\":684317}",
        "{\"BUILD_NUMBER\":\"\"}",
        "{\"BUILD_NUMBER\":\"12\"}",
        "{\"BUILD_NUMBER\":\"-684317\"}",
        "{\"BUILD_NUMBER\":\"684317e9\"}",
        "{\"BUILD_NUMBER\":\"999999999999\"}",
        "{\"BUILD_NUMBER\":\"684317",
    }) |bad| try std.testing.expectEqual(@as(?u32, null), fromPage(bad));
}

test "build web: cache em disco, um dia de validade e nunca para trás" {
    var b: [32]u8 = undefined;
    const c: Cache = .{ .number = 684400, .at = 1796228261 };
    const txt = try c.write(&b);
    try std.testing.expectEqualStrings("684400 1796228261\n", txt);
    try std.testing.expectEqual(c, Cache.parse(txt).?);
    try std.testing.expect(Cache.parse("684400") == null);
    try std.testing.expect(Cache.parse("abc 1") == null);
    try std.testing.expect(Cache.parse("684400 1 2") == null);
    try std.testing.expect(c.fresh(c.at + validade_s - 1));
    try std.testing.expect(!c.fresh(c.at + validade_s));
    try std.testing.expect(!c.fresh(c.at - 60));
    try std.testing.expectEqual(@as(u32, 684400), choose(c));
    try std.testing.expectEqual(fallback, choose(null));
    try std.testing.expectEqual(fallback, choose(.{ .number = 667580, .at = 1 }));
    try std.testing.expect(accept(fallback + 1) and !accept(fallback - 1));
}
