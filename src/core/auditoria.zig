//! O registro de auditoria em cartões, como no Discord (ui/servidor_listas.zig): o que mudou
//! em cada entrada, campo por campo (`Mudanca`, lido do JSON em net/servidor_json.zig), a cor
//! da ação (criar, mudar, apagar), a frase com os nomes marcados para a tela desenhar cada um
//! do jeito dele, e os valores que viram texto (cor, duração, permissões). Sem Store nem tela.
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;

pub const Tipo = enum(u8) {
    /// Um campo com o valor de antes e o de agora.
    campo,
    /// Um cargo dado ($add) ou tirado ($remove).
    cargo_mais,
    cargo_menos,
};

pub const Mudanca = struct {
    tipo: Tipo = .campo,
    /// A chave do Discord ("name", "topic", "status"…). Cargo: vazia.
    chave: []const u8 = "",
    /// Os valores como texto curto ("true"/"false", números, "#rrggbb" na cor). Cargo: o
    /// nome dele em `novo`.
    velho: []const u8 = "",
    novo: []const u8 = "",
    tem_velho: bool = false,
    tem_novo: bool = false,
    /// O cargo dado ou tirado.
    cargo: Id = 0,
};

/// Quantas mudanças de uma entrada ficam (o resto não aparece).
pub const max_mudancas = 24;

/// Os textos de uma mudança.
pub fn freeUma(gpa: std.mem.Allocator, m: Mudanca) void {
    if (m.chave.len > 0) gpa.free(m.chave);
    if (m.velho.len > 0) gpa.free(m.velho);
    if (m.novo.len > 0) gpa.free(m.novo);
}

/// A lista (alocada inteira em `gpa`) e os textos dela.
pub fn free(gpa: std.mem.Allocator, list: []const Mudanca) void {
    for (list) |m| freeUma(gpa, m);
    if (list.len > 0) gpa.free(list);
}

/// Uma cópia de `list` com os textos alocados em `gpa` (a demonstração monta as dela assim).
pub fn dupe(gpa: std.mem.Allocator, list: []const Mudanca) ![]Mudanca {
    const out = try gpa.alloc(Mudanca, list.len);
    var n: usize = 0;
    errdefer {
        for (out[0..n]) |m| freeUma(gpa, m);
        gpa.free(out);
    }
    for (list) |m| {
        out[n] = .{ .tipo = m.tipo, .tem_velho = m.tem_velho, .tem_novo = m.tem_novo, .cargo = m.cargo };
        out[n].chave = if (m.chave.len > 0) try gpa.dupe(u8, m.chave) else "";
        out[n].velho = if (m.velho.len > 0) try gpa.dupe(u8, m.velho) else "";
        out[n].novo = if (m.novo.len > 0) try gpa.dupe(u8, m.novo) else "";
        n += 1;
    }
    return out;
}

// --- A cor da ação --------------------------------------------------------------------------

/// Verde para o que cria, amarelo para o que muda, vermelho para o que apaga (ou tira alguém).
pub const Tom = enum { cria, muda, apaga };

pub fn tom(tipo: u16) Tom {
    return switch (tipo) {
        1, 24, 25, 26, 121, 144, 145, 150, 151, 192 => .muda,
        // Expulsar, remover inativos, banir, desconectar, apagar mensagens, desafixar, o
        // AutoMod bloqueando e a quarentena, limpar o status.
        20, 21, 22, 27, 72, 73, 75, 143, 146, 193 => .apaga,
        // Revogar o banimento, adicionar bot, fixar.
        23, 28, 74 => .cria,
        // As outras andam de três em três: criar, mudar, apagar (10, 11, 12; 30, 31, 32…),
        // e as permissões do canal (13, 14, 15).
        else => switch (tipo % 10) {
            0, 3 => .cria,
            2, 5 => .apaga,
            else => .muda,
        },
    };
}

// --- A frase com os nomes marcados ------------------------------------------------------------
// A tela formata a frase traduzida com `marca_autor` no lugar de quem fez, `marca_alvo` no
// do alvo e `marca_canal` no de um canal a mais: a ordem fica a da tradução, e cada nome é
// desenhado do jeito dele (o autor em negrito, o alvo clicável).

pub const marca_autor = "\x01";
pub const marca_alvo = "\x02";
pub const marca_canal = "\x03";

pub const Pedaco = struct {
    kind: enum { texto, autor, alvo, canal },
    text: []const u8 = "",
};

/// Os pedaços da frase `s`, na ordem (até `out.len`).
pub fn pedacos(s: []const u8, out: []Pedaco) []Pedaco {
    var n: usize = 0;
    var start: usize = 0;
    for (s, 0..) |ch, i| {
        if (ch != 1 and ch != 2 and ch != 3) continue;
        if (i > start and n < out.len) {
            out[n] = .{ .kind = .texto, .text = s[start..i] };
            n += 1;
        }
        if (n < out.len) {
            out[n] = .{ .kind = switch (ch) {
                1 => .autor,
                2 => .alvo,
                else => .canal,
            } };
            n += 1;
        }
        start = i + 1;
    }
    if (start < s.len and n < out.len) {
        out[n] = .{ .kind = .texto, .text = s[start..] };
        n += 1;
    }
    return out[0..n];
}

// --- Os valores -------------------------------------------------------------------------------

/// "true"/"false" do JSON.
pub fn booleano(v: []const u8) ?bool {
    if (std.mem.eql(u8, v, "true")) return true;
    if (std.mem.eql(u8, v, "false")) return false;
    return null;
}

/// "rate_limit_per_user" vira "Rate limit per user" (a chave que a tela não conhece).
pub fn chaveLegivel(buf: []u8, key: []const u8) []const u8 {
    const n = @min(key.len, buf.len);
    for (key[0..n], 0..) |ch, i| buf[i] = if (ch == '_' or ch == '$') ' ' else ch;
    const s = std.mem.trim(u8, buf[0..n], " ");
    if (s.len > 0 and s[0] >= 'a' and s[0] <= 'z') {
        const at = @intFromPtr(s.ptr) - @intFromPtr(buf.ptr);
        buf[at] = s[0] - 32;
    }
    return s;
}

/// Segundos como "10 s", "5 min", "2 h" ou "3 d" (as unidades são as mesmas nas línguas da
/// interface; o "nunca" do zero fica com quem chama).
pub fn duracao(buf: []u8, secs: u64) []const u8 {
    if (secs < 60) return std.fmt.bufPrint(buf, "{d} s", .{secs}) catch "";
    if (secs < 3600 or (secs % 3600 != 0 and secs < 86_400)) return std.fmt.bufPrint(buf, "{d} min", .{secs / 60}) catch "";
    if (secs < 86_400 or secs % 86_400 != 0) return std.fmt.bufPrint(buf, "{d} h", .{secs / 3600}) catch "";
    return std.fmt.bufPrint(buf, "{d} d", .{secs / 86_400}) catch "";
}

/// A cor do Discord (um número) como "#rrggbb".
pub fn corHex(buf: []u8, v: u32) []const u8 {
    return std.fmt.bufPrint(buf, "#{x:0>6}", .{v & 0xFF_FFFF}) catch "";
}

/// "#rrggbb" de volta para o número (o quadradinho da cor).
pub fn hexCor(s: []const u8) ?u32 {
    if (s.len != 7 or s[0] != '#') return null;
    return std.fmt.parseInt(u32, s[1..], 16) catch null;
}

/// As permissões que entraram e saíram entre dois campos de permissão (números em texto).
pub fn bitsMudaram(velho: []const u8, novo: []const u8) ?struct { mais: u64, menos: u64 } {
    const a = if (velho.len == 0) 0 else std.fmt.parseInt(u64, velho, 10) catch return null;
    const b = if (novo.len == 0) 0 else std.fmt.parseInt(u64, novo, 10) catch return null;
    return .{ .mais = b & ~a, .menos = a & ~b };
}

/// A chave é de permissões (o cargo, ou o permitido e o negado de um canal).
pub fn chaveDePermissao(key: []const u8) bool {
    return std.mem.eql(u8, key, "permissions") or std.mem.eql(u8, key, "allow") or std.mem.eql(u8, key, "deny");
}

/// A chave é de um canal (o valor é o ID dele).
pub fn chaveDeCanal(key: []const u8) bool {
    const keys = [_][]const u8{ "channel_id", "afk_channel_id", "system_channel_id", "rules_channel_id", "public_updates_channel_id", "parent_id", "safety_alerts_channel_id" };
    for (keys) |k| if (std.mem.eql(u8, key, k)) return true;
    return false;
}

/// A chave é uma duração em segundos.
pub fn chaveDeSegundos(key: []const u8) bool {
    const keys = [_][]const u8{ "rate_limit_per_user", "afk_timeout", "max_age", "default_thread_rate_limit_per_user" };
    for (keys) |k| if (std.mem.eql(u8, key, k)) return true;
    return false;
}

/// A chave é uma duração em minutos (o arquivar das threads).
pub fn chaveDeMinutos(key: []const u8) bool {
    return std.mem.eql(u8, key, "auto_archive_duration") or std.mem.eql(u8, key, "default_auto_archive_duration");
}

// --- Testes -------------------------------------------------------------------------------------

const testing = std.testing;

test "auditoria: a cor de cada ação" {
    try testing.expectEqual(Tom.cria, tom(10));
    try testing.expectEqual(Tom.muda, tom(11));
    try testing.expectEqual(Tom.apaga, tom(12));
    try testing.expectEqual(Tom.cria, tom(13));
    try testing.expectEqual(Tom.apaga, tom(15));
    try testing.expectEqual(Tom.apaga, tom(22));
    try testing.expectEqual(Tom.cria, tom(23));
    try testing.expectEqual(Tom.muda, tom(25));
    try testing.expectEqual(Tom.apaga, tom(27));
    try testing.expectEqual(Tom.cria, tom(30));
    try testing.expectEqual(Tom.muda, tom(192));
    try testing.expectEqual(Tom.apaga, tom(193));
    try testing.expectEqual(Tom.muda, tom(1));
}

test "auditoria: a frase em pedaços, na ordem da tradução" {
    var out: [8]Pedaco = undefined;
    const p = pedacos("\x01 mudou os cargos de \x02", &out);
    try testing.expectEqual(@as(usize, 3), p.len);
    try testing.expect(p[0].kind == .autor);
    try testing.expectEqualStrings(" mudou os cargos de ", p[1].text);
    try testing.expect(p[2].kind == .alvo);
    // A tradução pode pôr o alvo antes de quem fez, e um canal no fim.
    const q = pedacos("\x02を\x01が削除 (\x03)", &out);
    try testing.expectEqual(@as(usize, 6), q.len);
    try testing.expect(q[0].kind == .alvo and q[2].kind == .autor and q[4].kind == .canal);
    try testing.expectEqualStrings(")", q[5].text);
    try testing.expectEqual(@as(usize, 1), pedacos("só texto", &out).len);
}

test "auditoria: valores como texto" {
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("Rate limit per user", chaveLegivel(&b, "rate_limit_per_user"));
    try testing.expectEqualStrings("Add", chaveLegivel(&b, "$add"));
    try testing.expectEqualStrings("10 s", duracao(&b, 10));
    try testing.expectEqualStrings("5 min", duracao(&b, 300));
    try testing.expectEqualStrings("90 min", duracao(&b, 5400));
    try testing.expectEqualStrings("2 h", duracao(&b, 7200));
    try testing.expectEqualStrings("7 d", duracao(&b, 604_800));
    try testing.expectEqualStrings("#3498db", corHex(&b, 3447003));
    try testing.expectEqual(@as(?u32, 3447003), hexCor("#3498db"));
    try testing.expectEqual(@as(?u32, null), hexCor("3498db"));
    try testing.expectEqual(@as(?bool, true), booleano("true"));
    try testing.expectEqual(@as(?bool, null), booleano("1"));
    const d = bitsMudaram("8", "12").?;
    try testing.expectEqual(@as(u64, 4), d.mais);
    try testing.expectEqual(@as(u64, 0), d.menos);
    const e = bitsMudaram("6", "").?;
    try testing.expectEqual(@as(u64, 6), e.menos);
    try testing.expect(bitsMudaram("x", "1") == null);
    try testing.expect(chaveDePermissao("deny") and !chaveDePermissao("name"));
    try testing.expect(chaveDeCanal("afk_channel_id") and chaveDeSegundos("max_age") and chaveDeMinutos("auto_archive_duration"));
}

test "auditoria: cópia das mudanças" {
    const src = [_]Mudanca{
        .{ .chave = "name", .velho = "a", .novo = "b", .tem_velho = true, .tem_novo = true },
        .{ .tipo = .cargo_mais, .novo = "Mod", .cargo = 9, .tem_novo = true },
    };
    const out = try dupe(testing.allocator, &src);
    defer free(testing.allocator, out);
    try testing.expectEqualStrings("b", out[0].novo);
    try testing.expectEqual(@as(Id, 9), out[1].cargo);
    try testing.expect(out[1].chave.len == 0);
}
