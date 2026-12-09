//! Links de presente do Discord (discord.gift/<código>, discord.com/gifts/<código>): o
//! cartão na mensagem com o que é o presente (o nome, o plano e quanto tempo), de quem
//! veio e se ainda dá para resgatar, e o porquê quando o resgate não dá. Aqui: ler a
//! resposta do GET /entitlements/gift-codes/{código} e a do resgate, sem rede (para
//! testar). O cartão é ui/presente.zig; o pedido, net/extras_net.zig.
//!
//! Resgatar só sai de um clique no botão do cartão, uma vez.
const std = @import("std");
const types = @import("types.zig");
const j = @import("../net/jsonx.zig");
const Id = types.Id;
const Value = std.json.Value;

/// PAYMENT_SOURCE_REQUIRED: o presente pede uma forma de pagamento salva na conta.
pub const flag_pagamento: u32 = 1 << 0;

/// O plano que o presente dá: por quanto tempo (`intervalo` 1 = mês, 2 = ano, 3 = dia).
pub const Plano = struct { intervalo: u8 = 0, quantos: u16 = 0 };

/// O que o cartão mostra (textos alocados com o alocador de `ler`; `deinit` solta).
pub const Presente = struct {
    /// O nome do produto ("Nitro", "Nitro Basic", o nome do jogo).
    nome: []const u8 = "",
    plano: Plano = .{},
    usos: u32 = 0,
    max_usos: u32 = 1,
    /// Já resgatado por nós.
    resgatado: bool = false,
    /// Quando vence (ms desde 1970; 0 = não vence).
    expira_ms: i64 = 0,
    flags: u32 = 0,
    /// Quem deu (0 = o Discord não disse) e o nome dele.
    de: Id = 0,
    de_nome: []const u8 = "",

    pub fn deinit(p: Presente, gpa: std.mem.Allocator) void {
        if (p.nome.len > 0) gpa.free(p.nome);
        if (p.de_nome.len > 0) gpa.free(p.de_nome);
    }
};

/// O presente pela resposta do GET (null = a resposta não é um presente).
pub fn ler(gpa: std.mem.Allocator, v: Value) !?Presente {
    if (j.str(j.get(v, "code")) == null) return null;
    const listing = j.get(v, "store_listing");
    const sku = if (listing) |l| j.get(l, "sku") else null;
    const plan = j.get(v, "subscription_plan");
    // O nome do plano ("Nitro Monthly") diz mais que o do produto ("Nitro").
    const nome = j.str(j.get(plan orelse .null, "name")) orelse
        j.str(j.get(sku orelse .null, "name")) orelse
        j.str(j.get(j.get(sku orelse .null, "application") orelse .null, "name")) orelse "";
    var p: Presente = .{
        .usos = num(u32, j.int(j.get(v, "uses"))),
        .max_usos = @max(num(u32, j.int(j.get(v, "max_uses"))), 1),
        .resgatado = if (j.get(v, "redeemed")) |r| r == .bool and r.bool else false,
        .expira_ms = if (j.str(j.get(v, "expires_at"))) |t| j.isoTime(t) * 1000 else 0,
        .flags = num(u32, j.int(j.get(v, "flags"))),
    };
    if (plan) |pl| p.plano = .{ .intervalo = num(u8, j.int(j.get(pl, "interval"))), .quantos = num(u16, j.int(j.get(pl, "interval_count"))) };
    if (j.get(v, "user")) |u| {
        p.de = j.id(j.get(u, "id")) orelse 0;
        const quem = j.str(j.get(u, "global_name")) orelse j.str(j.get(u, "username")) orelse "";
        if (quem.len > 0) p.de_nome = try gpa.dupe(u8, quem[0..@min(quem.len, 64)]);
    }
    errdefer if (p.de_nome.len > 0) gpa.free(p.de_nome);
    if (nome.len > 0) p.nome = try gpa.dupe(u8, nome[0..@min(nome.len, 100)]);
    return p;
}

fn num(comptime T: type, v: ?i64) T {
    return @intCast(std.math.clamp(v orelse 0, 0, std.math.maxInt(T)));
}

/// Como o presente está agora.
pub const Situacao = enum { disponivel, resgatado, esgotado, expirado };

pub fn situacao(p: *const Presente, now_ms: i64) Situacao {
    if (p.resgatado) return .resgatado;
    if (p.expira_ms != 0 and p.expira_ms <= now_ms) return .expirado;
    if (p.usos >= p.max_usos) return .esgotado;
    return .disponivel;
}

/// Como o resgate terminou. Os códigos são os da API do Discord.
pub const Resgate = enum { ok, ja_resgatado, ja_tem, proprio, pagamento, assinatura, invalido, captcha, limite, sem_conexao, falhou };

pub fn resgate(http: i64, code: ?i64, captcha: bool) Resgate {
    if (http >= 200 and http < 300) return .ok;
    if (http == 0) return .sem_conexao;
    if (captcha) return .captcha;
    if (http == 429) return .limite;
    return switch (code orelse 0) {
        10038 => .invalido,
        50050 => .ja_resgatado,
        50051 => .ja_tem,
        50054 => .proprio,
        50070 => .pagamento,
        100021, 100023, 100024 => .assinatura,
        else => if (http == 404) .invalido else .falhou,
    };
}

/// O corpo do resgate: o canal onde o link estava (como o cliente oficial manda).
pub fn corpoResgate(buf: []u8, channel: Id) []const u8 {
    if (channel == 0) return "{}";
    return std.fmt.bufPrint(buf, "{{\"channel_id\":\"{d}\"}}", .{channel}) catch "{}";
}

const tst = std.testing;

test "presente: o nome do plano, o tempo, quem deu e quando vence" {
    const a = tst.allocator;
    const src =
        \\{"code":"abcDEF123","sku_id":"1","application_id":"2","uses":0,"max_uses":1,"redeemed":false,
        \\ "expires_at":"2026-12-24T12:00:00.000000+00:00","flags":1,
        \\ "user":{"id":"77","username":"bia","global_name":"Bia"},
        \\ "store_listing":{"sku":{"name":"Nitro"}},
        \\ "subscription_plan":{"id":"9","name":"Nitro Monthly","interval":1,"interval_count":3}}
    ;
    const parsed = try std.json.parseFromSlice(Value, a, src, .{});
    defer parsed.deinit();
    const p = (try ler(a, parsed.value)).?;
    defer p.deinit(a);
    try tst.expectEqualStrings("Nitro Monthly", p.nome);
    try tst.expectEqual(@as(u8, 1), p.plano.intervalo);
    try tst.expectEqual(@as(u16, 3), p.plano.quantos);
    try tst.expectEqual(@as(Id, 77), p.de);
    try tst.expectEqualStrings("Bia", p.de_nome);
    try tst.expect(p.flags & flag_pagamento != 0);
    // 24/12/2026 12:00 UTC, em ms.
    try tst.expectEqual(@as(i64, 1798113600000), p.expira_ms);
    try tst.expectEqual(Situacao.disponivel, situacao(&p, p.expira_ms - 1000));
    try tst.expectEqual(Situacao.expirado, situacao(&p, p.expira_ms));
}

test "presente: sem plano usa o nome do produto; usado e resgatado" {
    const a = tst.allocator;
    const parsed = try std.json.parseFromSlice(Value, a, "{\"code\":\"x\",\"uses\":1,\"max_uses\":1,\"redeemed\":false,\"expires_at\":null,\"store_listing\":{\"sku\":{\"name\":\"Jogo Legal\"}}}", .{});
    defer parsed.deinit();
    const p = (try ler(a, parsed.value)).?;
    defer p.deinit(a);
    try tst.expectEqualStrings("Jogo Legal", p.nome);
    try tst.expectEqual(@as(i64, 0), p.expira_ms);
    try tst.expectEqual(Situacao.esgotado, situacao(&p, 0));
    var r = p;
    r.resgatado = true;
    try tst.expectEqual(Situacao.resgatado, situacao(&r, 0));
    // Um erro (sem `code` de presente) não vira cartão.
    const err = try std.json.parseFromSlice(Value, a, "{\"message\":\"Unknown Gift Code\",\"code\":10038}", .{});
    defer err.deinit();
    try tst.expect(try ler(a, err.value) == null);
}

test "presente: o porquê de cada resgate recusado" {
    try tst.expectEqual(Resgate.ok, resgate(200, null, false));
    try tst.expectEqual(Resgate.invalido, resgate(404, 10038, false));
    try tst.expectEqual(Resgate.ja_resgatado, resgate(400, 50050, false));
    try tst.expectEqual(Resgate.ja_tem, resgate(400, 50051, false));
    try tst.expectEqual(Resgate.proprio, resgate(400, 50054, false));
    try tst.expectEqual(Resgate.pagamento, resgate(400, 50070, false));
    try tst.expectEqual(Resgate.assinatura, resgate(400, 100023, false));
    try tst.expectEqual(Resgate.captcha, resgate(400, null, true));
    try tst.expectEqual(Resgate.limite, resgate(429, null, false));
    try tst.expectEqual(Resgate.sem_conexao, resgate(0, null, false));
    try tst.expectEqual(Resgate.falhou, resgate(500, null, false));
    var buf: [48]u8 = undefined;
    try tst.expectEqualStrings("{\"channel_id\":\"55\"}", corpoResgate(&buf, 55));
    try tst.expectEqualStrings("{}", corpoResgate(&buf, 0));
}
