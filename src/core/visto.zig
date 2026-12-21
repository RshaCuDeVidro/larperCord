//! Visto por último: quando o app viu cada amigo (e cada pessoa de DM) online pela última
//! vez. Só o que chega para o app aberto (PRESENCE_UPDATE e as presenças do READY e do
//! READY_SUPPLEMENTAL): quem passa de online/ausente/não perturbe para offline ganha a hora
//! de agora; quem ainda estava online quando a conexão caiu ou o app fechou, a hora disso.
//! Quem fica invisível parece offline, então isto é "a última vez que o app viu online", e
//! a tela diz assim.
//!
//! Na memória, um mapa pequeno (pessoa → segundos). No disco (ui/historicos_dados.zig,
//! "visto.lpv" na pasta da conta), o mapa inteiro com o formato dos históricos
//! (core/historico_formato.zig, "LPV1"): um registro de 16 bytes por pessoa, regravado
//! de uma vez a cada meio minuto (só se mudou) e ao sair. Quem deixou de ser amigo ou de
//! ter DM aberta, e o visto há mais de 90 dias, sai na gravação. Puro e testado no
//! `zig build test`.
const std = @import("std");
const formato = @import("historico_formato.zig");
const Id = @import("types.zig").Id;

pub const magic = "LPV1";

/// Visto há mais disso: sai.
pub const max_idade_s: i64 = 90 * 86400;
/// Teto do mapa (o Discord deixa ter até 1000 amigos; as DMs abertas cabem junto).
pub const max_pessoas: usize = 8192;

pub const tam_registro = 16;

pub const Entrada = struct {
    user: Id,
    visto_s: i64,

    pub fn escrever(e: Entrada, buf: *[tam_registro]u8) []const u8 {
        std.mem.writeInt(u64, buf[0..8], e.user, .little);
        std.mem.writeInt(i64, buf[8..16], e.visto_s, .little);
        return buf;
    }

    /// null: registro de outro tamanho (estragado ou de uma versão que esta não conhece).
    pub fn ler(c: []const u8) ?Entrada {
        if (c.len != tam_registro) return null;
        const user = std.mem.readInt(u64, c[0..8], .little);
        if (user == 0) return null;
        return .{ .user = user, .visto_s = std.mem.readInt(i64, c[8..16], .little) };
    }
};

pub const Mapa = struct {
    m: std.AutoHashMapUnmanaged(Id, i64) = .empty,
    /// Mudou desde a última gravação.
    sujo: bool = false,

    pub fn deinit(mp: *Mapa, gpa: std.mem.Allocator) void {
        mp.m.deinit(gpa);
        mp.* = .{};
    }

    /// Esquece tudo (outra conta, histórico apagado) sem soltar a memória.
    pub fn limpar(mp: *Mapa) void {
        mp.m.clearRetainingCapacity();
        mp.sujo = false;
    }

    pub fn get(mp: *const Mapa, user: Id) ?i64 {
        return mp.m.get(user);
    }

    pub fn count(mp: *const Mapa) usize {
        return mp.m.count();
    }

    /// Viu `user` online em `quando_s`: fica o mais novo. Cheio, quem é novo fica de fora.
    pub fn anotar(mp: *Mapa, gpa: std.mem.Allocator, user: Id, quando_s: i64) void {
        if (user == 0) return;
        if (mp.m.getPtr(user)) |v| {
            if (quando_s > v.*) {
                v.* = quando_s;
                mp.sujo = true;
            }
            return;
        }
        if (mp.m.count() >= max_pessoas) return;
        mp.m.put(gpa, user, quando_s) catch return;
        mp.sujo = true;
    }

    /// O que veio do disco junta com o que já foi visto nesta sessão (vale o mais novo). O
    /// visto há mais de 90 dias (ou com a hora no futuro, um relógio errado) fica de fora.
    /// Arquivo de outra coisa: nada. Cortado no meio: o pedaço bom. Devolve quantos leu.
    pub fn juntar(mp: *Mapa, gpa: std.mem.Allocator, bytes: []const u8, agora_s: i64) usize {
        var l = formato.Leitor.abrir(bytes, magic) orelse return 0;
        var n: usize = 0;
        while (l.proximo()) |c| {
            const e = Entrada.ler(c) orelse continue;
            if (!valeAinda(e.visto_s, agora_s)) continue;
            n += 1;
            const antes = mp.sujo;
            mp.anotar(gpa, e.user, e.visto_s);
            // O que já estava no disco não é mudança.
            mp.sujo = antes;
        }
        return n;
    }

    /// Tira quem não é mais acompanhado (`manter` diz quem é) e o visto há mais de 90 dias.
    /// Devolve quantos saíram.
    pub fn podar(mp: *Mapa, agora_s: i64, ctx: anytype, comptime manter: fn (@TypeOf(ctx), Id) bool) usize {
        var fora: [256]Id = undefined;
        var total: usize = 0;
        while (true) {
            var n: usize = 0;
            var it = mp.m.iterator();
            while (it.next()) |kv| {
                if (valeAinda(kv.value_ptr.*, agora_s) and manter(ctx, kv.key_ptr.*)) continue;
                fora[n] = kv.key_ptr.*;
                n += 1;
                if (n == fora.len) break;
            }
            for (fora[0..n]) |u| _ = mp.m.remove(u);
            total += n;
            if (n < fora.len) break;
        }
        if (total > 0) mp.sujo = true;
        return total;
    }

    /// O arquivo inteiro (assinatura e um registro por pessoa, na ordem do ID).
    pub fn serializar(mp: *const Mapa, gpa: std.mem.Allocator) ![]u8 {
        const lista = try gpa.alloc(Entrada, mp.m.count());
        defer gpa.free(lista);
        var it = mp.m.iterator();
        var i: usize = 0;
        while (it.next()) |kv| : (i += 1) lista[i] = .{ .user = kv.key_ptr.*, .visto_s = kv.value_ptr.* };
        std.sort.pdq(Entrada, lista, {}, menorId);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.ensureTotalCapacity(gpa, magic.len + lista.len * (formato.cab_registro + tam_registro));
        out.appendSliceAssumeCapacity(magic);
        var buf: [tam_registro]u8 = undefined;
        for (lista) |e| try formato.registro(&out, gpa, e.escrever(&buf));
        return out.toOwnedSlice(gpa);
    }
};

fn menorId(_: void, a: Entrada, b: Entrada) bool {
    return a.user < b.user;
}

/// Ainda conta: dos últimos 90 dias e não do futuro (um dia de folga para o relógio).
pub fn valeAinda(visto_s: i64, agora_s: i64) bool {
    return visto_s > agora_s - max_idade_s and visto_s <= agora_s + 86400;
}

// --- Como dizer -----------------------------------------------------------------------

pub const Hora = struct { hora: u8, minuto: u8 };
pub const Data = struct { ano: i32, mes: u8, dia: u8, dia_semana: u8, hora: u8, minuto: u8 };

/// O que a tela escreve: "há 3 min", "há 3 h" (menos de 24 h), "ontem às 22:10" ou a data.
pub const Quando = union(enum) {
    agora,
    minutos: u32,
    horas: u32,
    ontem: Hora,
    data: Data,
};

/// `off_visto`/`off_agora`: os segundos a somar ao UTC para a hora local em cada instante
/// (o horário de verão pode ter mudado no meio).
pub fn classificar(visto_s: i64, agora_s: i64, off_visto: i64, off_agora: i64) Quando {
    const dt = @max(agora_s - visto_s, 0);
    if (dt < 60) return .agora;
    if (dt < 3600) return .{ .minutos = @intCast(@divTrunc(dt, 60)) };
    if (dt < 86400) return .{ .horas = @intCast(@divTrunc(dt, 3600)) };
    const local = visto_s + off_visto;
    const dia = @divFloor(local, 86400);
    const seg: u32 = @intCast(@mod(local, 86400));
    const hora: u8 = @intCast(seg / 3600);
    const minuto: u8 = @intCast(seg % 3600 / 60);
    if (@divFloor(agora_s + off_agora, 86400) - dia == 1) return .{ .ontem = .{ .hora = hora, .minuto = minuto } };
    const ed: std.time.epoch.EpochDay = .{ .day = @intCast(@max(dia, 0)) };
    const yd = ed.calculateYearDay();
    const md = yd.calculateMonthDay();
    return .{ .data = .{
        .ano = yd.year,
        .mes = md.month.numeric(),
        .dia = md.day_index + 1,
        // 1º de janeiro de 1970 foi uma quinta.
        .dia_semana = @intCast(@mod(dia + 4, 7)),
        .hora = hora,
        .minuto = minuto,
    } };
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

fn arquivo(gpa: std.mem.Allocator, lista: []const Entrada) !std.ArrayList(u8) {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(gpa, magic);
    var buf: [tam_registro]u8 = undefined;
    for (lista) |e| try formato.registro(&out, gpa, e.escrever(&buf));
    return out;
}

const agora: i64 = 1_800_000_000;

test "visto por último: anotar guarda o mais novo e marca o que mudou" {
    const gpa = tt.allocator;
    var mp: Mapa = .{};
    defer mp.deinit(gpa);
    mp.anotar(gpa, 5, 100);
    try tt.expect(mp.sujo);
    mp.sujo = false;
    mp.anotar(gpa, 5, 50); // mais velho: nada muda
    try tt.expect(!mp.sujo);
    try tt.expectEqual(@as(?i64, 100), mp.get(5));
    mp.anotar(gpa, 5, 200);
    try tt.expectEqual(@as(?i64, 200), mp.get(5));
    try tt.expect(mp.sujo);
    mp.anotar(gpa, 0, 300); // ninguém
    try tt.expectEqual(@as(usize, 1), mp.count());
}

test "visto por último: gravar e ler de volta, juntando com o que a sessão já viu" {
    const gpa = tt.allocator;
    var mp: Mapa = .{};
    defer mp.deinit(gpa);
    mp.anotar(gpa, 7, agora - 3600);
    mp.anotar(gpa, 3, agora - 7200);
    const bytes = try mp.serializar(gpa);
    defer gpa.free(bytes);
    try tt.expectEqualStrings(magic, bytes[0..4]);
    try tt.expectEqual(@as(usize, 4 + 2 * (formato.cab_registro + tam_registro)), bytes.len);
    // A sessão nova já viu o 7 depois do que o disco sabe, e o 3 nunca.
    var novo: Mapa = .{};
    defer novo.deinit(gpa);
    novo.anotar(gpa, 7, agora - 60);
    novo.sujo = false;
    try tt.expectEqual(@as(usize, 2), novo.juntar(gpa, bytes, agora));
    try tt.expectEqual(@as(?i64, agora - 60), novo.get(7));
    try tt.expectEqual(@as(?i64, agora - 7200), novo.get(3));
    // Ler do disco não é mudança (nada a regravar).
    try tt.expect(!novo.sujo);
}

test "visto por último: arquivo cortado, estragado ou de outra coisa" {
    const gpa = tt.allocator;
    var f = try arquivo(gpa, &.{ .{ .user = 1, .visto_s = agora - 10 }, .{ .user = 2, .visto_s = agora - 20 }, .{ .user = 3, .visto_s = agora - 30 } });
    defer f.deinit(gpa);
    // Cortado no meio do último registro (o app caiu gravando): os dois primeiros.
    {
        var mp: Mapa = .{};
        defer mp.deinit(gpa);
        try tt.expectEqual(@as(usize, 2), mp.juntar(gpa, f.items[0 .. f.items.len - 5], agora));
        try tt.expect(mp.get(3) == null and mp.get(2) != null);
    }
    // Um byte trocado no segundo (o CRC não confere): só o primeiro.
    {
        var ruim = try gpa.dupe(u8, f.items);
        defer gpa.free(ruim);
        ruim[4 + (formato.cab_registro + tam_registro) + formato.cab_registro + 3] ^= 0xFF;
        var mp: Mapa = .{};
        defer mp.deinit(gpa);
        try tt.expectEqual(@as(usize, 1), mp.juntar(gpa, ruim, agora));
        try tt.expect(mp.get(1) != null and mp.get(2) == null);
    }
    // Outra assinatura, vazio, ou só a assinatura: nada (e nada quebra).
    {
        var mp: Mapa = .{};
        defer mp.deinit(gpa);
        var outro = try gpa.dupe(u8, f.items);
        defer gpa.free(outro);
        outro[3] = '9';
        try tt.expectEqual(@as(usize, 0), mp.juntar(gpa, outro, agora));
        try tt.expectEqual(@as(usize, 0), mp.juntar(gpa, "", agora));
        try tt.expectEqual(@as(usize, 0), mp.juntar(gpa, "LP", agora));
        try tt.expectEqual(@as(usize, 0), mp.juntar(gpa, magic, agora));
        try tt.expectEqual(@as(usize, 0), mp.count());
    }
    // Um registro de outro tamanho no meio (outra versão) é pulado; o resto vale.
    {
        var g: std.ArrayList(u8) = .empty;
        defer g.deinit(gpa);
        try g.appendSlice(gpa, magic);
        var buf: [tam_registro]u8 = undefined;
        try formato.registro(&g, gpa, (Entrada{ .user = 1, .visto_s = agora - 5 }).escrever(&buf));
        try formato.registro(&g, gpa, "curto");
        try formato.registro(&g, gpa, (Entrada{ .user = 2, .visto_s = agora - 5 }).escrever(&buf));
        var mp: Mapa = .{};
        defer mp.deinit(gpa);
        try tt.expectEqual(@as(usize, 2), mp.juntar(gpa, g.items, agora));
    }
}

test "visto por último: o velho demais e o do futuro ficam de fora ao ler" {
    const gpa = tt.allocator;
    var f = try arquivo(gpa, &.{
        .{ .user = 1, .visto_s = agora - 91 * 86400 },
        .{ .user = 2, .visto_s = agora - 89 * 86400 },
        .{ .user = 3, .visto_s = agora + 5 * 86400 },
    });
    defer f.deinit(gpa);
    var mp: Mapa = .{};
    defer mp.deinit(gpa);
    try tt.expectEqual(@as(usize, 1), mp.juntar(gpa, f.items, agora));
    try tt.expect(mp.get(2) != null);
}

const Amigos = struct {
    ids: []const Id,
    fn tem(a: *const Amigos, u: Id) bool {
        return std.mem.indexOfScalar(Id, a.ids, u) != null;
    }
};

test "visto por último: podar tira quem não é mais amigo nem de DM e o de mais de 90 dias" {
    const gpa = tt.allocator;
    var mp: Mapa = .{};
    defer mp.deinit(gpa);
    mp.anotar(gpa, 1, agora - 100);
    mp.anotar(gpa, 2, agora - 100); // desfez a amizade
    mp.anotar(gpa, 3, agora - 95 * 86400); // amigo, mas visto há muito tempo
    mp.anotar(gpa, 4, agora - 10);
    mp.sujo = false;
    const amigos: Amigos = .{ .ids = &.{ 1, 3, 4 } };
    try tt.expectEqual(@as(usize, 2), mp.podar(agora, &amigos, Amigos.tem));
    try tt.expect(mp.sujo);
    try tt.expect(mp.get(1) != null and mp.get(2) == null and mp.get(3) == null and mp.get(4) != null);
    // Nada a tirar: continua limpo.
    mp.sujo = false;
    try tt.expectEqual(@as(usize, 0), mp.podar(agora, &amigos, Amigos.tem));
    try tt.expect(!mp.sujo);
    // Mais do que cabe de uma vez (o laço volta até acabar).
    for (100..1100) |u| mp.anotar(gpa, u, agora - 5);
    const ninguem: Amigos = .{ .ids = &.{} };
    try tt.expectEqual(@as(usize, 1002), mp.podar(agora, &ninguem, Amigos.tem));
    try tt.expectEqual(@as(usize, 0), mp.count());
}

test "visto por último: o mapa tem teto" {
    const gpa = tt.allocator;
    var mp: Mapa = .{};
    defer mp.deinit(gpa);
    for (1..max_pessoas + 10) |u| mp.anotar(gpa, u, 1);
    try tt.expectEqual(max_pessoas, mp.count());
    // Quem já está continua sendo atualizado.
    mp.anotar(gpa, 1, 99);
    try tt.expectEqual(@as(?i64, 99), mp.get(1));
}

test "visto por último: minutos, horas, ontem e a data" {
    // 15/01/2027 12:00 UTC (sexta-feira).
    const t0: i64 = 1_800_000_000 - @mod(1_800_000_000, 86400) + 12 * 3600;
    try tt.expect(classificar(t0 - 30, t0, 0, 0) == .agora);
    try tt.expectEqual(@as(u32, 5), classificar(t0 - 5 * 60, t0, 0, 0).minutos);
    try tt.expectEqual(@as(u32, 3), classificar(t0 - 3 * 3600 - 59, t0, 0, 0).horas);
    try tt.expectEqual(@as(u32, 23), classificar(t0 - 86399, t0, 0, 0).horas);
    // Passou de 24 h e foi ontem (no fuso local): "ontem às 22:10".
    const ontem = classificar(t0 - 86400 - 3600 * 2 + 600, t0 + 3 * 3600, -3 * 3600, -3 * 3600);
    try tt.expectEqual(@as(u8, 7), ontem.ontem.hora);
    try tt.expectEqual(@as(u8, 10), ontem.ontem.minuto);
    const o2 = classificar(t0 - 26 * 3600 + 22 * 3600 - 12 * 3600, t0 + 10 * 3600, 0, 0);
    try tt.expect(o2 == .ontem);
    // Antes de ontem: a data e a hora local.
    const d = classificar(t0 - 3 * 86400, t0, -3 * 3600, -3 * 3600);
    try tt.expectEqual(@as(u8, 9), d.data.hora);
    try tt.expectEqual(@as(u8, 0), d.data.minuto);
    const ed: std.time.epoch.EpochDay = .{ .day = @intCast(@divFloor(t0 - 3 * 86400 - 3 * 3600, 86400)) };
    const md = ed.calculateYearDay().calculateMonthDay();
    try tt.expectEqual(@as(u8, md.day_index) + 1, d.data.dia);
    try tt.expectEqual(@as(u8, md.month.numeric()), d.data.mes);
    // O relógio de quem viu andou para trás: "agora", nunca negativo.
    try tt.expect(classificar(t0 + 500, t0, 0, 0) == .agora);
}

test "visto por último: o dia da semana e a data de um dia conhecido" {
    // 2026-11-09 03:39:07 UTC foi uma segunda-feira.
    const t: i64 = 1_794_195_547;
    const d = classificar(t, t + 10 * 86400, 0, 0).data;
    try tt.expectEqual(@as(i32, 2026), d.ano);
    try tt.expectEqual(@as(u8, 11), d.mes);
    try tt.expectEqual(@as(u8, 9), d.dia);
    try tt.expectEqual(@as(u8, 1), d.dia_semana);
    try tt.expectEqual(@as(u8, 3), d.hora);
    try tt.expectEqual(@as(u8, 39), d.minuto);
}
