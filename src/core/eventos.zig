//! Eventos marcados dos servidores (docs.discord.food "Guild Scheduled Event"):
//! GUILD_SCHEDULED_EVENT_* pelo gateway, a lista com quantos têm interesse
//! (GET /guilds/{id}/scheduled-events?with_user_count=true), o "Tenho interesse"
//! (PUT/DELETE .../users/@me), criar, editar (inclusive começar e encerrar) e excluir.
//!
//! Aqui: o evento, quem pode o quê, a recorrência simples (as que o Discord aceita de
//! um cliente) e o corpo de cada pedido, com a data digitada no fuso de quem usa. Tudo
//! puro e testado; a tela é ui/eventos.zig (o texto das datas, ui/eventos_tempo.zig).
const std = @import("std");
const types = @import("types.zig");
const palco = @import("palco.zig");
const Id = types.Id;

pub const bit = struct {
    pub const administrator: u64 = 1 << 3;
    pub const manage_channels: u64 = 1 << 4;
    pub const view_channel: u64 = 1 << 10;
    pub const connect: u64 = 1 << 20;
    pub const mute_members: u64 = 1 << 22;
    pub const move_members: u64 = 1 << 24;
    pub const manage_events: u64 = 1 << 33;
    pub const create_events: u64 = 1 << 44;
};

pub const Status = enum(u8) { agendado = 1, ativo = 2, concluido = 3, cancelado = 4, _ };
pub const Tipo = enum(u8) { palco = 1, voz = 2, externo = 3, _ };

pub const max_nome = 100;
pub const max_descricao = 1000;
pub const max_local = 100;

/// Frequência da recorrência (os números do Discord).
pub const Freq = enum(u8) { anual = 0, mensal = 1, semanal = 2, diaria = 3, _ };

/// A recorrência como o Discord guarda. `dias`: um bit por dia (0 = segunda … 6 =
/// domingo, como na API); `n`/`dia_n`: a N-ésima semana do mês naquele dia
/// (`by_n_weekday`); `mes`/`dia_mes`: a data no ano.
pub const Recorrencia = struct {
    freq: Freq = .semanal,
    intervalo: u8 = 1,
    dias: u7 = 0,
    n: u8 = 0,
    dia_n: u8 = 0,
    mes: u8 = 0,
    dia_mes: u8 = 0,
    /// Começo da série (s Unix).
    inicio_s: i64 = 0,
};

/// As recorrências que o formulário oferece (as mesmas do cliente oficial), todas
/// montadas a partir do dia do começo.
pub const Repete = enum(u8) { nunca, diario, dias_uteis, semanal, quinzenal, mensal, anual };

/// Um evento. Textos alocados com o c_allocator (vazio = não tem).
pub const Evento = struct {
    id: Id = 0,
    guild: Id = 0,
    /// O canal (palco ou voz); 0 no externo.
    channel: Id = 0,
    criador: Id = 0,
    nome: []const u8 = "",
    descricao: []const u8 = "",
    /// Onde é, no externo (`entity_metadata.location`).
    local: []const u8 = "",
    /// O hash da capa no CDN (vazio = sem capa).
    imagem: []const u8 = "",
    inicio_s: i64 = 0,
    /// 0 = sem fim marcado (só o externo exige).
    fim_s: i64 = 0,
    status: Status = .agendado,
    tipo: Tipo = .voz,
    /// Quantos têm interesse (`user_count`; só vem na lista com a contagem).
    interessados: u32 = 0,
    contagem: bool = false,
    /// Temos interesse? null = ainda não sabemos.
    meu_interesse: ?bool = null,
    recorrencia: ?Recorrencia = null,

    pub fn deinit(e: *const Evento, gpa: std.mem.Allocator) void {
        for ([_][]const u8{ e.nome, e.descricao, e.local, e.imagem }) |s| if (s.len > 0) gpa.free(s);
    }

    /// Agendado ou acontecendo agora (o que a contagem do "Eventos" mostra).
    pub fn aberto(e: *const Evento) bool {
        return e.status == .agendado or e.status == .ativo;
    }
};

/// Os abertos primeiro: os ao vivo, depois pelo começo.
pub fn antes(_: void, a: Evento, b: Evento) bool {
    const aa = a.status == .ativo;
    const ba = b.status == .ativo;
    if (aa != ba) return aa;
    if (a.inicio_s != b.inicio_s) return a.inicio_s < b.inicio_s;
    return a.id < b.id;
}

fn tem(p: u64, b: u64) bool {
    return p & bit.administrator != 0 or p & b != 0;
}

/// Criar um evento deste tipo, com as permissões do servidor (externo) ou do canal.
pub fn podeCriar(tipo: Tipo, p: u64) bool {
    if (!tem(p, bit.create_events) and !tem(p, bit.manage_events)) return false;
    return switch (tipo) {
        .externo => true,
        .voz => tem(p, bit.view_channel) and tem(p, bit.connect),
        .palco => palco.moderador(p),
        _ => false,
    };
}

/// Editar, começar, encerrar ou excluir: quem criou (com CREATE_EVENTS) ou MANAGE_EVENTS,
/// mais o que o tipo pede no canal.
pub fn podeEditar(e: *const Evento, me: Id, p: u64) bool {
    const dono = e.criador != 0 and e.criador == me and tem(p, bit.create_events);
    if (!dono and !tem(p, bit.manage_events)) return false;
    return switch (e.tipo) {
        .externo => true,
        .voz => tem(p, bit.view_channel) and tem(p, bit.connect),
        .palco => palco.moderador(p),
        _ => false,
    };
}

/// O que dá para fazer com o status (as mudanças que o Discord aceita).
pub const Acao = enum { nenhuma, comecar, encerrar, cancelar };

pub fn proximoStatus(a: Acao) ?Status {
    return switch (a) {
        .nenhuma => null,
        .comecar => .ativo,
        .encerrar => .concluido,
        .cancelar => .cancelado,
    };
}

pub fn acoes(e: *const Evento) struct { comecar: bool, encerrar: bool, cancelar: bool } {
    return .{
        .comecar = e.status == .agendado,
        .encerrar = e.status == .ativo,
        .cancelar = e.status == .agendado,
    };
}

/// O canal tem um evento acontecendo agora (o selo "ao vivo" na lista de canais)?
pub fn aoVivoNo(lista: []const Evento, channel: Id) bool {
    if (channel == 0) return false;
    for (lista) |*e| if (e.channel == channel and e.status == .ativo) return true;
    return false;
}

/// Quantos abertos o servidor tem (o número ao lado de "Eventos").
pub fn abertos(lista: []const Evento, guild: Id) u32 {
    var n: u32 = 0;
    for (lista) |*e| if (e.guild == guild and e.aberto()) {
        n += 1;
    };
    return n;
}

// --- Recorrência ----------------------------------------------------------------------

/// Dia da semana na API (0 = segunda … 6 = domingo) de um dia desde 1970 (quinta).
pub fn diaSemana(dias: i64) u8 {
    return @intCast(@mod(dias + 3, 7));
}

/// Qual semana do mês (1 a 5) é o dia `d`.
pub fn semanaDoMes(d: u8) u8 {
    return @intCast((d - 1) / 7 + 1);
}

/// A recorrência escolhida no formulário, montada a partir do começo (no fuso de quem
/// marca: `offset_s` = hora local - UTC). null = não repete.
pub fn recorrenciaDe(r: Repete, inicio_s: i64, offset_s: i64) ?Recorrencia {
    const local_dias = @divFloor(inicio_s + offset_s, 86400);
    const ds = diaSemana(local_dias);
    const c = palco.civil(local_dias);
    const base: Recorrencia = .{ .inicio_s = inicio_s };
    return switch (r) {
        .nunca => null,
        .diario => blk: {
            var x = base;
            x.freq = .diaria;
            break :blk x;
        },
        .dias_uteis => blk: {
            var x = base;
            x.freq = .diaria;
            x.dias = 0b0011111;
            break :blk x;
        },
        .semanal, .quinzenal => blk: {
            var x = base;
            x.freq = .semanal;
            x.intervalo = if (r == .quinzenal) 2 else 1;
            x.dias = @as(u7, 1) << @intCast(ds);
            break :blk x;
        },
        .mensal => blk: {
            var x = base;
            x.freq = .mensal;
            x.n = semanaDoMes(c.d);
            x.dia_n = ds;
            break :blk x;
        },
        .anual => blk: {
            var x = base;
            x.freq = .anual;
            x.mes = c.m;
            x.dia_mes = c.d;
            break :blk x;
        },
    };
}

/// O contrário, para o formulário de editar: qual das opções é esta recorrência.
pub fn repeteDe(rec: ?Recorrencia) Repete {
    const r = rec orelse return .nunca;
    return switch (r.freq) {
        .diaria => if (r.dias == 0b0011111) .dias_uteis else .diario,
        .semanal => if (r.intervalo == 2) .quinzenal else .semanal,
        .mensal => .mensal,
        .anual => .anual,
        _ => .nunca,
    };
}

/// Uma das combinações que o Discord aceita de um cliente? (As regras da doc: dias da
/// semana só no diário, e de uma lista fixa; no semanal um dia só; N-ésima semana só no
/// mensal; mês e dia só no anual; intervalo diferente de 1 só no semanal.)
pub fn valida(r: *const Recorrencia) bool {
    if (r.intervalo == 0) return false;
    if (r.intervalo != 1 and r.freq != .semanal) return false;
    const dias_ok = [_]u7{ 0b0011111, 0b0111110, 0b1001111, 0b0110000, 0b1100000, 0b1000001 };
    return switch (r.freq) {
        .diaria => r.n == 0 and r.mes == 0 and (r.dias == 0 or std.mem.indexOfScalar(u7, &dias_ok, r.dias) != null),
        .semanal => r.n == 0 and r.mes == 0 and @popCount(r.dias) == 1 and r.intervalo <= 2,
        .mensal => r.dias == 0 and r.mes == 0 and r.n >= 1 and r.n <= 5 and r.dia_n <= 6,
        .anual => r.dias == 0 and r.n == 0 and r.mes >= 1 and r.mes <= 12 and r.dia_mes >= 1 and r.dia_mes <= 31,
        _ => false,
    };
}

fn writeRecorrencia(out: *std.ArrayList(u8), gpa: std.mem.Allocator, r: *const Recorrencia) !void {
    var ib: [32]u8 = undefined;
    try out.print(gpa, "{{\"start\":\"{s}\",\"frequency\":{d},\"interval\":{d}", .{ palco.iso(&ib, r.inicio_s * 1000), @intFromEnum(r.freq), r.intervalo });
    if (r.dias != 0) {
        try out.appendSlice(gpa, ",\"by_weekday\":[");
        var first = true;
        for (0..7) |d| if (r.dias & (@as(u7, 1) << @intCast(d)) != 0) {
            if (!first) try out.append(gpa, ',');
            first = false;
            try out.print(gpa, "{d}", .{d});
        };
        try out.append(gpa, ']');
    } else try out.appendSlice(gpa, ",\"by_weekday\":null");
    if (r.n != 0) try out.print(gpa, ",\"by_n_weekday\":[{{\"n\":{d},\"day\":{d}}}]", .{ r.n, r.dia_n }) else try out.appendSlice(gpa, ",\"by_n_weekday\":null");
    if (r.mes != 0) try out.print(gpa, ",\"by_month\":[{d}],\"by_month_day\":[{d}]", .{ r.mes, r.dia_mes }) else try out.appendSlice(gpa, ",\"by_month\":null,\"by_month_day\":null");
    try out.append(gpa, '}');
}

// --- Datas digitadas --------------------------------------------------------------------

/// "2026-12-24" e "20:30" (hora local) -> s Unix. `offset_s`: hora local - UTC naquele
/// instante (quem chama acerta com o fuso de verdade, por causa do horário de verão).
pub fn lerData(data: []const u8, hora: []const u8, offset_s: i64) ?i64 {
    const d = std.mem.trim(u8, data, " ");
    const h = std.mem.trim(u8, hora, " ");
    var it = std.mem.splitScalar(u8, d, '-');
    const y = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
    const m = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null;
    const dd = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null;
    if (it.next() != null) return null;
    if (y < 2015 or y > 9999 or m < 1 or m > 12 or dd < 1 or dd > diasNoMes(y, m)) return null;
    var hit = std.mem.splitScalar(u8, h, ':');
    const hh = std.fmt.parseInt(u8, hit.next() orelse return null, 10) catch return null;
    const mm = std.fmt.parseInt(u8, hit.next() orelse "0", 10) catch return null;
    if (hit.next() != null or hh > 23 or mm > 59) return null;
    return palco.diasDe(y, m, dd) * 86400 + @as(i64, hh) * 3600 + @as(i64, mm) * 60 - offset_s;
}

pub fn diasNoMes(y: i64, m: u8) u8 {
    return switch (m) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        else => if (@mod(y, 4) == 0 and (@mod(y, 100) != 0 or @mod(y, 400) == 0)) 29 else 28,
    };
}

/// Para preencher o formulário: "2026-12-24" e "20:30" no fuso de quem usa.
pub fn escreverData(buf_d: []u8, buf_h: []u8, unix_s: i64, offset_s: i64) struct { data: []const u8, hora: []const u8 } {
    const local = unix_s + offset_s;
    const c = palco.civil(@divFloor(local, 86400));
    const secs: u64 = @intCast(@mod(local, 86400));
    return .{
        .data = std.fmt.bufPrint(buf_d, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u64, @intCast(@max(c.y, 0))), c.m, c.d }) catch "",
        .hora = std.fmt.bufPrint(buf_h, "{d:0>2}:{d:0>2}", .{ secs / 3600, secs / 60 % 60 }) catch "",
    };
}

// --- Pedidos ------------------------------------------------------------------------------

/// O formulário de criar/editar. Textos emprestados (quem chama dona); `imagem`: a capa
/// nova já como `data:` URI (null = não muda, "" = tira).
pub const Rascunho = struct {
    nome: []const u8,
    descricao: []const u8 = "",
    tipo: Tipo = .voz,
    channel: Id = 0,
    local: []const u8 = "",
    inicio_s: i64,
    fim_s: i64 = 0,
    imagem: ?[]const u8 = null,
    recorrencia: ?Recorrencia = null,
};

pub const Problema = enum { nenhum, nome, local, canal, fim, fim_antes, passado, recorrencia, descricao };

/// O que falta ou não vale antes de mandar (`agora_s`: começar no passado o Discord recusa).
pub fn conferir(r: *const Rascunho, agora_s: i64, novo: bool) Problema {
    const nome = std.mem.trim(u8, r.nome, " ");
    if (nome.len == 0 or nome.len > max_nome * 4) return .nome;
    if (r.descricao.len > max_descricao * 4) return .descricao;
    switch (r.tipo) {
        .externo => {
            if (std.mem.trim(u8, r.local, " ").len == 0) return .local;
            if (r.fim_s == 0) return .fim;
        },
        else => if (r.channel == 0) return .canal,
    }
    if (novo and r.inicio_s < agora_s) return .passado;
    if (r.fim_s != 0 and r.fim_s <= r.inicio_s) return .fim_antes;
    if (r.recorrencia) |*rc| if (!valida(rc)) return .recorrencia;
    return .nenhum;
}

/// POST /guilds/{id}/scheduled-events e PATCH .../{evento} (com tudo: o PATCH aceita os
/// mesmos campos). `privacy_level` 2 = só o servidor, o único que o Discord aceita hoje.
pub fn corpo(gpa: std.mem.Allocator, r: *const Rascunho) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var ib: [32]u8 = undefined;
    try out.appendSlice(gpa, "{\"name\":");
    try palco.writeString(&out, gpa, std.mem.trim(u8, r.nome, " "));
    try out.appendSlice(gpa, ",\"description\":");
    const desc = std.mem.trim(u8, r.descricao, " \n");
    if (desc.len > 0) try palco.writeString(&out, gpa, desc) else try out.appendSlice(gpa, "null");
    try out.print(gpa, ",\"privacy_level\":2,\"entity_type\":{d}", .{@intFromEnum(r.tipo)});
    if (r.tipo == .externo) {
        try out.appendSlice(gpa, ",\"channel_id\":null,\"entity_metadata\":{\"location\":");
        try palco.writeString(&out, gpa, std.mem.trim(u8, r.local, " "));
        try out.append(gpa, '}');
    } else try out.print(gpa, ",\"channel_id\":\"{d}\",\"entity_metadata\":null", .{r.channel});
    try out.print(gpa, ",\"scheduled_start_time\":\"{s}\"", .{palco.iso(&ib, r.inicio_s * 1000)});
    if (r.fim_s != 0) try out.print(gpa, ",\"scheduled_end_time\":\"{s}\"", .{palco.iso(&ib, r.fim_s * 1000)}) else try out.appendSlice(gpa, ",\"scheduled_end_time\":null");
    if (r.imagem) |img| {
        if (img.len == 0) try out.appendSlice(gpa, ",\"image\":null") else {
            try out.appendSlice(gpa, ",\"image\":");
            try palco.writeString(&out, gpa, img);
        }
    }
    if (r.recorrencia) |*rc| {
        try out.appendSlice(gpa, ",\"recurrence_rule\":");
        try writeRecorrencia(&out, gpa, rc);
    } else try out.appendSlice(gpa, ",\"recurrence_rule\":null");
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// PATCH só com o status novo (começar, encerrar, cancelar).
pub fn corpoStatus(buf: []u8, s: Status) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{{\"status\":{d}}}", .{@intFromEnum(s)}) catch null;
}

/// A capa no CDN.
pub fn capaUrl(buf: []u8, e: *const Evento, size: u16) []const u8 {
    if (e.imagem.len == 0) return "";
    if (std.mem.startsWith(u8, e.imagem, "demo:")) return e.imagem;
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/guild-events/{d}/{s}.png?size={d}", .{ e.id, e.imagem, size }) catch "";
}

// --- Testes -----------------------------------------------------------------------------

const t = std.testing;

test "eventos: permissões de criar e editar" {
    const tres = bit.manage_channels | bit.mute_members | bit.move_members;
    try t.expect(podeCriar(.externo, bit.create_events));
    try t.expect(!podeCriar(.externo, bit.view_channel | bit.connect));
    try t.expect(podeCriar(.voz, bit.create_events | bit.view_channel | bit.connect));
    try t.expect(!podeCriar(.voz, bit.create_events | bit.view_channel));
    try t.expect(podeCriar(.palco, bit.manage_events | tres));
    try t.expect(!podeCriar(.palco, bit.create_events | bit.mute_members));
    try t.expect(podeCriar(.palco, bit.administrator));
    const e: Evento = .{ .tipo = .externo, .criador = 7 };
    // Quem criou edita com CREATE_EVENTS; os outros precisam de MANAGE_EVENTS.
    try t.expect(podeEditar(&e, 7, bit.create_events));
    try t.expect(!podeEditar(&e, 8, bit.create_events));
    try t.expect(podeEditar(&e, 8, bit.manage_events));
    const v: Evento = .{ .tipo = .voz, .criador = 7 };
    try t.expect(!podeEditar(&v, 7, bit.create_events));
    try t.expect(podeEditar(&v, 7, bit.create_events | bit.view_channel | bit.connect));
}

test "eventos: status, ao vivo e a contagem dos abertos" {
    const lista = [_]Evento{
        .{ .id = 1, .guild = 5, .channel = 50, .status = .ativo },
        .{ .id = 2, .guild = 5, .status = .agendado },
        .{ .id = 3, .guild = 5, .channel = 51, .status = .concluido },
        .{ .id = 4, .guild = 6, .status = .agendado },
    };
    try t.expectEqual(@as(u32, 2), abertos(&lista, 5));
    try t.expectEqual(@as(u32, 1), abertos(&lista, 6));
    try t.expect(aoVivoNo(&lista, 50));
    try t.expect(!aoVivoNo(&lista, 51));
    try t.expect(!aoVivoNo(&lista, 0));
    const a = acoes(&lista[1]);
    try t.expect(a.comecar and a.cancelar and !a.encerrar);
    const b = acoes(&lista[0]);
    try t.expect(b.encerrar and !b.comecar);
    try t.expectEqual(Status.ativo, proximoStatus(.comecar).?);
    try t.expectEqual(Status.concluido, proximoStatus(.encerrar).?);
    var sb: [24]u8 = undefined;
    try t.expectEqualStrings("{\"status\":2}", corpoStatus(&sb, .ativo).?);
    // Ao vivo primeiro, depois pelo começo.
    var ord = [_]Evento{ .{ .id = 1, .inicio_s = 30 }, .{ .id = 2, .inicio_s = 10 }, .{ .id = 3, .inicio_s = 50, .status = .ativo } };
    std.mem.sort(Evento, &ord, {}, antes);
    try t.expectEqual(@as(Id, 3), ord[0].id);
    try t.expectEqual(@as(Id, 2), ord[1].id);
}

test "eventos: recorrência a partir do dia do começo" {
    // Quarta, 2026-12-23 23:30 em São Paulo (-3 h) = 2026-12-24 02:30 UTC: vale o dia local.
    const inicio = (palco.diasDe(2026, 12, 24) * 86400) + 2 * 3600 + 30 * 60;
    const off: i64 = -3 * 3600;
    try t.expect(recorrenciaDe(.nunca, inicio, off) == null);
    const sem = recorrenciaDe(.semanal, inicio, off).?;
    try t.expectEqual(Freq.semanal, sem.freq);
    try t.expectEqual(@as(u7, 1 << 2), sem.dias); // quarta
    try t.expect(valida(&sem));
    const qz = recorrenciaDe(.quinzenal, inicio, off).?;
    try t.expectEqual(@as(u8, 2), qz.intervalo);
    try t.expect(valida(&qz));
    const men = recorrenciaDe(.mensal, inicio, off).?;
    try t.expectEqual(@as(u8, 4), men.n); // a 4ª quarta de dezembro
    try t.expectEqual(@as(u8, 2), men.dia_n);
    try t.expect(valida(&men));
    const an = recorrenciaDe(.anual, inicio, off).?;
    try t.expectEqual(@as(u8, 12), an.mes);
    try t.expectEqual(@as(u8, 23), an.dia_mes);
    try t.expect(valida(&recorrenciaDe(.dias_uteis, inicio, off).?));
    try t.expect(valida(&recorrenciaDe(.diario, inicio, off).?));
    for ([_]Repete{ .nunca, .diario, .dias_uteis, .semanal, .quinzenal, .mensal, .anual }) |r| try t.expectEqual(r, repeteDe(recorrenciaDe(r, inicio, off)));
    // O que o Discord recusa de um cliente.
    try t.expect(!valida(&.{ .freq = .semanal, .dias = 0b11 }));
    try t.expect(!valida(&.{ .freq = .diaria, .dias = 0b101 }));
    try t.expect(!valida(&.{ .freq = .mensal, .intervalo = 2, .n = 1 }));
    try t.expect(!valida(&.{ .freq = .anual, .mes = 13, .dia_mes = 1 }));
    try t.expectEqual(@as(u8, 3), diaSemana(0)); // 1970-01-01, quinta
    try t.expectEqual(@as(u8, 5), semanaDoMes(29));
}

test "eventos: datas digitadas no fuso local e de volta" {
    const off: i64 = -3 * 3600;
    const s = lerData("2026-12-24", "20:30", off).?;
    try t.expectEqual(palco.diasDe(2026, 12, 24) * 86400 + 23 * 3600 + 30 * 60, s);
    var db: [16]u8 = undefined;
    var hb: [8]u8 = undefined;
    const back = escreverData(&db, &hb, s, off);
    try t.expectEqualStrings("2026-12-24", back.data);
    try t.expectEqualStrings("20:30", back.hora);
    try t.expect(lerData("2026-02-29", "10:00", 0) == null);
    try t.expect(lerData("2028-02-29", "10:00", 0) != null);
    try t.expect(lerData("2026-12-24", "24:00", 0) == null);
    try t.expect(lerData("24/12/2026", "10:00", 0) == null);
    try t.expect(lerData("2026-12-24", "9", 0) != null);
}

test "eventos: corpo de criar, com recorrência, capa e o externo" {
    const a = t.allocator;
    const inicio = palco.diasDe(2026, 12, 24) * 86400 + 23 * 3600;
    const rec = recorrenciaDe(.semanal, inicio, 0).?;
    const r: Rascunho = .{ .nome = " Noite do \"filme\" ", .descricao = "pipoca\n", .tipo = .voz, .channel = 77, .inicio_s = inicio, .recorrencia = rec };
    try t.expectEqual(Problema.nenhum, conferir(&r, inicio - 60, true));
    const b = try corpo(a, &r);
    defer a.free(b);
    try t.expectEqualStrings("{\"name\":\"Noite do \\\"filme\\\"\",\"description\":\"pipoca\",\"privacy_level\":2,\"entity_type\":2,\"channel_id\":\"77\",\"entity_metadata\":null,\"scheduled_start_time\":\"2026-12-24T23:00:00.000Z\",\"scheduled_end_time\":null,\"recurrence_rule\":{\"start\":\"2026-12-24T23:00:00.000Z\",\"frequency\":2,\"interval\":1,\"by_weekday\":[3],\"by_n_weekday\":null,\"by_month\":null,\"by_month_day\":null}}", b);
    const ext: Rascunho = .{ .nome = "Encontro", .tipo = .externo, .local = "Praça", .inicio_s = inicio, .fim_s = inicio + 3600, .imagem = "data:image/png;base64,AA==" };
    const b2 = try corpo(a, &ext);
    defer a.free(b2);
    try t.expectEqualStrings("{\"name\":\"Encontro\",\"description\":null,\"privacy_level\":2,\"entity_type\":3,\"channel_id\":null,\"entity_metadata\":{\"location\":\"Praça\"},\"scheduled_start_time\":\"2026-12-24T23:00:00.000Z\",\"scheduled_end_time\":\"2026-12-25T00:00:00.000Z\",\"image\":\"data:image/png;base64,AA==\",\"recurrence_rule\":null}", b2);
    const sem_capa: Rascunho = .{ .nome = "x", .channel = 1, .inicio_s = inicio, .imagem = "" };
    const b3 = try corpo(a, &sem_capa);
    defer a.free(b3);
    try t.expect(std.mem.indexOf(u8, b3, "\"image\":null") != null);
    const mensal = recorrenciaDe(.mensal, inicio, 0).?;
    const rm: Rascunho = .{ .nome = "x", .channel = 1, .inicio_s = inicio, .recorrencia = mensal };
    const b4 = try corpo(a, &rm);
    defer a.free(b4);
    try t.expect(std.mem.indexOf(u8, b4, "\"frequency\":1,\"interval\":1,\"by_weekday\":null,\"by_n_weekday\":[{\"n\":4,\"day\":3}]") != null);
}

test "eventos: o que falta antes de mandar" {
    const base: Rascunho = .{ .nome = "x", .channel = 1, .inicio_s = 1000 };
    try t.expectEqual(Problema.nenhum, conferir(&base, 900, true));
    var r = base;
    r.nome = "  ";
    try t.expectEqual(Problema.nome, conferir(&r, 900, true));
    r = base;
    r.channel = 0;
    try t.expectEqual(Problema.canal, conferir(&r, 900, true));
    r = base;
    r.tipo = .externo;
    try t.expectEqual(Problema.local, conferir(&r, 900, true));
    r.local = "lá";
    try t.expectEqual(Problema.fim, conferir(&r, 900, true));
    r.fim_s = 500;
    try t.expectEqual(Problema.fim_antes, conferir(&r, 400, true));
    // Começar no passado: só num evento novo (editar um que já começou pode).
    try t.expectEqual(Problema.passado, conferir(&base, 2000, true));
    try t.expectEqual(Problema.nenhum, conferir(&base, 2000, false));
    r = base;
    r.recorrencia = .{ .freq = .semanal, .dias = 0b11 };
    try t.expectEqual(Problema.recorrencia, conferir(&r, 900, true));
}

test "eventos: a capa no CDN" {
    var b: [128]u8 = undefined;
    const e: Evento = .{ .id = 9, .imagem = "abc" };
    try t.expectEqualStrings("https://cdn.discordapp.com/guild-events/9/abc.png?size=600", capaUrl(&b, &e, 600));
    const sem: Evento = .{ .id = 9 };
    try t.expectEqualStrings("", capaUrl(&b, &sem, 600));
}
