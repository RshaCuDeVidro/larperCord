//! Mensagens agendadas ("Enviar depois…" nas opções da caixa): o texto da caixa sai numa
//! hora marcada (em 30 minutos, em 1 hora, amanhã às 9:00 ou a data e a hora escolhidas)
//! ou "quando conectar". O Discord não agenda mensagens de usuário: quem manda é este
//! app, aberto e conectado na hora. A lista fica só neste computador, num JSON por conta
//! (quem lê e grava o arquivo é ui/agendadas.zig; nunca o token).
//!
//! A hora que passou com o app fechado (ou sem conexão) não sai calada: na próxima
//! conexão a mensagem fica "atrasada" e a pessoa escolhe (enviar agora, outro horário ou
//! cancelar). O envio que o Discord recusa (sem permissão, modo lento, canal apagado,
//! sessão recusada) fica na lista com o motivo.
//!
//! Aqui fica a parte pura: as escolhas prontas, ler a hora digitada, o que sai agora e o
//! que atrasou, quando o app precisa acordar, o motivo de uma recusa e o arquivo. Testada
//! em `zig build test`.
const std = @import("std");
const types = @import("types.zig");
const j = @import("../net/jsonx.zig");
const lembretes = @import("lembretes.zig");
const limites = @import("limites.zig");
const envio = @import("envio.zig");
const Id = types.Id;

pub const Zone = lembretes.Zone;

pub const max_items = 200;
/// O texto (bytes): o tamanho da caixa.
pub const max_texto = 16 * 1024 - 1;
/// O nome do canal e do servidor guardados (bytes): a lista os mostra sem o canal carregado.
pub const max_nome = 200;
/// Até quando dá para agendar (366 dias).
pub const max_adiante_ms: i64 = 366 * 86_400_000;
/// Passou mais que isto da hora com o app aberto e conectado (o computador dormiu, o
/// laço ficou parado): pergunta em vez de mandar atrasada.
pub const folga_ms: i64 = 2 * 60_000;
/// Enviando há mais que isto sem a confirmação do Discord: pergunta (pode ter ido).
pub const espera_envio_ms: i64 = 2 * 60_000;
/// Quantas saem de uma vez (as outras na próxima volta do laço).
pub const lote = 5;

// --- Horário --------------------------------------------------------------------------

/// As escolhas prontas da janelinha.
pub const Preset = enum { min30, h1, amanha9 };

/// Quando sai (ms UTC) a escolha pronta, contando de `now_ms`. As de duração são tempo de
/// verdade; "amanhã às 9:00" é a hora no relógio da parede (core/lembretes.zig).
pub fn presetDue(p: Preset, now_ms: i64, zone: Zone) i64 {
    return switch (p) {
        .min30 => now_ms + 30 * 60_000,
        .h1 => now_ms + 3_600_000,
        .amanha9 => lembretes.atLocal(zone, lembretes.localDay(zone, now_ms) + 1, 9, 0),
    };
}

/// Dá para agendar para essa hora: depois de agora e até `max_adiante_ms`.
pub fn horaValida(due_ms: i64, now_ms: i64) bool {
    return due_ms > now_ms and due_ms - now_ms <= max_adiante_ms;
}

/// A hora digitada no "ou escreva": duração ("30m", "2h", "1d", "45 min", "3 horas",
/// "2 часа", "30分"), hora do dia ("18:30", "9", "9am", "6:30 pm", "18h30"), dia ("hoje",
/// "amanhã", "tomorrow", "завтра", "明日") e data ("25/12", "25.12.2027", "2027-12-25"),
/// juntos em qualquer ordem ("amanhã 9:00", "25/12 14:00"). `dia_primeiro`: "03/04" é 3 de
/// abril (o jeito do idioma; com um número maior que 12, vale o que fizer sentido). A
/// data com pontos é sempre dia.mês, e a de quatro dígitos na frente, ano-mês-dia.
///
/// Só a hora: hoje, ou amanhã se já passou. Só o dia ou a data: às 9:00. A data sem o ano
/// que já passou neste ano: a do ano que vem. Devolve ms UTC (pode ser no passado: quem
/// chama diz que já passou); null = não entendeu.
pub fn lerHorario(texto: []const u8, now_ms: i64, zone: Zone, dia_primeiro: bool) ?i64 {
    var nb: [160]u8 = undefined;
    const t = normalizar(&nb, texto) orelse return null;
    if (t.len == 0) return null;
    if (lerDuracao(t)) |ms| return now_ms + ms;

    var hora: ?[2]i64 = null;
    var dia_rel: ?i64 = null;
    var data: ?[3]i64 = null; // ano (0 = sem), mês, dia
    var it = std.mem.tokenizeScalar(u8, t, ' ');
    while (it.next()) |tok0| {
        var tok = tok0;
        // "9 pm": o am/pm separado vai com o número de antes.
        if (ehAmPm(tok)) return null;
        var jb: [24]u8 = undefined;
        if (it.peek()) |prox| if (ehAmPm(prox) and tok.len + prox.len < jb.len) {
            tok = std.fmt.bufPrint(&jb, "{s}{s}", .{ tok, prox }) catch return null;
            _ = it.next();
        };
        if (palavraDia(tok)) |rel| {
            if (dia_rel != null or data != null) return null;
            dia_rel = rel;
        } else if (lerData(tok, dia_primeiro)) |dt| {
            if (dia_rel != null or data != null) return null;
            data = dt;
        } else if (lerHora(tok)) |hm| {
            if (hora != null) return null;
            hora = hm;
        } else if (!conector(tok)) return null;
    }
    const today = lembretes.localDay(zone, now_ms);
    if (data) |dt| {
        const hm = hora orelse .{ 9, 0 };
        const ano_hoje = lembretes.civilFromDays(today).year;
        var ano = if (dt[0] != 0) dt[0] else ano_hoje;
        if (!dataExiste(ano, dt[1], dt[2])) return null;
        var due = lembretes.atLocal(zone, lembretes.daysFromCivil(ano, dt[1], dt[2]), hm[0], hm[1]);
        if (dt[0] == 0 and due <= now_ms) {
            ano += 1;
            if (!dataExiste(ano, dt[1], dt[2])) return null;
            due = lembretes.atLocal(zone, lembretes.daysFromCivil(ano, dt[1], dt[2]), hm[0], hm[1]);
        }
        return due;
    }
    if (dia_rel) |rel| {
        const hm = hora orelse .{ 9, 0 };
        return lembretes.atLocal(zone, today + rel, hm[0], hm[1]);
    }
    const hm = hora orelse return null;
    const hoje = lembretes.atLocal(zone, today, hm[0], hm[1]);
    if (hoje > now_ms) return hoje;
    return lembretes.atLocal(zone, today + 1, hm[0], hm[1]);
}

/// Minúsculas (só ASCII), espaços juntos, "às"/"at" e vírgulas como espaço.
fn normalizar(buf: []u8, s: []const u8) ?[]const u8 {
    var n: usize = 0;
    for (std.mem.trim(u8, s, " \t\r\n")) |ch0| {
        const ch = if (ch0 == ',' or ch0 == '\t') ' ' else std.ascii.toLower(ch0);
        if (ch == ' ' and (n == 0 or buf[n - 1] == ' ')) continue;
        if (n == buf.len) return null;
        buf[n] = ch;
        n += 1;
    }
    return std.mem.trimEnd(u8, buf[0..n], " ");
}

fn ehAmPm(s: []const u8) bool {
    for ([_][]const u8{ "am", "pm", "a.m.", "p.m.", "a.m", "p.m" }) |x| if (std.mem.eql(u8, s, x)) return true;
    return false;
}

/// Palavras que só ligam as partes ("amanhã às 9", "tomorrow at 9").
fn conector(s: []const u8) bool {
    for ([_][]const u8{ "às", "as", "at", "в", "on", "em", "в." }) |x| if (std.mem.eql(u8, s, x)) return true;
    return false;
}

/// "hoje" = 0, "amanhã" = 1 (nos idiomas do app).
fn palavraDia(s: []const u8) ?i64 {
    for ([_][]const u8{ "hoje", "today", "сегодня", "Сегодня", "今日" }) |x| if (std.mem.eql(u8, s, x)) return 0;
    for ([_][]const u8{ "amanhã", "amanha", "tomorrow", "tmrw", "завтра", "Завтра", "明日" }) |x| if (std.mem.eql(u8, s, x)) return 1;
    return null;
}

const Unidade = struct { s: []const u8, ms: i64 };
const unidades = [_]Unidade{
    .{ .s = "m", .ms = 60_000 },        .{ .s = "min", .ms = 60_000 },      .{ .s = "mins", .ms = 60_000 },
    .{ .s = "minute", .ms = 60_000 },   .{ .s = "minutes", .ms = 60_000 },  .{ .s = "minuto", .ms = 60_000 },
    .{ .s = "minutos", .ms = 60_000 },  .{ .s = "мин", .ms = 60_000 },      .{ .s = "минут", .ms = 60_000 },
    .{ .s = "минуты", .ms = 60_000 },   .{ .s = "минуту", .ms = 60_000 },   .{ .s = "分", .ms = 60_000 },
    .{ .s = "h", .ms = 3_600_000 },     .{ .s = "hr", .ms = 3_600_000 },    .{ .s = "hrs", .ms = 3_600_000 },
    .{ .s = "hour", .ms = 3_600_000 },  .{ .s = "hours", .ms = 3_600_000 }, .{ .s = "hora", .ms = 3_600_000 },
    .{ .s = "horas", .ms = 3_600_000 }, .{ .s = "ч", .ms = 3_600_000 },     .{ .s = "час", .ms = 3_600_000 },
    .{ .s = "часа", .ms = 3_600_000 },  .{ .s = "часов", .ms = 3_600_000 }, .{ .s = "時間", .ms = 3_600_000 },
    .{ .s = "d", .ms = 86_400_000 },    .{ .s = "day", .ms = 86_400_000 },  .{ .s = "days", .ms = 86_400_000 },
    .{ .s = "dia", .ms = 86_400_000 },  .{ .s = "dias", .ms = 86_400_000 }, .{ .s = "д", .ms = 86_400_000 },
    .{ .s = "день", .ms = 86_400_000 }, .{ .s = "дня", .ms = 86_400_000 },  .{ .s = "дней", .ms = 86_400_000 },
    .{ .s = "日", .ms = 86_400_000 },
};

/// "30m", "+2h", "em 45 min", "in 3 hours", "daqui a 2 horas", "через 2 часа", "30分".
/// Sem a unidade não é duração (o número sozinho é a hora do dia).
fn lerDuracao(t0: []const u8) ?i64 {
    var t = t0;
    for ([_][]const u8{ "+", "in ", "em ", "daqui a ", "daqui ", "через " }) |p| if (std.mem.startsWith(u8, t, p)) {
        t = std.mem.trimStart(u8, t[p.len..], " ");
        break;
    };
    var i: usize = 0;
    while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
    if (i == 0 or i > 5) return null;
    const n = std.fmt.parseInt(i64, t[0..i], 10) catch return null;
    const resto = std.mem.trim(u8, t[i..], " ");
    if (resto.len == 0) return null;
    for (unidades) |u| if (std.mem.eql(u8, resto, u.s)) {
        const ms = n * u.ms;
        if (ms <= 0 or ms > max_adiante_ms) return null;
        return ms;
    };
    return null;
}

/// "18:30", "9", "9am", "6:30pm", "18h30", "12am" (meia-noite). [hora, minuto] em 24 h.
fn lerHora(s0: []const u8) ?[2]i64 {
    var s = s0;
    var meio: ?bool = null; // true = pm
    for ([_]struct { []const u8, bool }{ .{ "a.m.", false }, .{ "p.m.", true }, .{ "a.m", false }, .{ "p.m", true }, .{ "am", false }, .{ "pm", true } }) |x| {
        if (std.mem.endsWith(u8, s, x[0])) {
            s = s[0 .. s.len - x[0].len];
            meio = x[1];
            break;
        }
    }
    // "18h30" e "18:30"; "18h" sozinho é duração (ver lerDuracao).
    const sep = std.mem.indexOfAny(u8, s, ":h");
    const hs = if (sep) |k| s[0..k] else s;
    const ms_txt = if (sep) |k| s[k + 1 ..] else "";
    if (sep != null and ms_txt.len == 0) return null;
    if (hs.len == 0 or hs.len > 2 or ms_txt.len > 2 or (sep != null and ms_txt.len != 2)) return null;
    for (hs) |ch| if (!std.ascii.isDigit(ch)) return null;
    for (ms_txt) |ch| if (!std.ascii.isDigit(ch)) return null;
    var h = std.fmt.parseInt(i64, hs, 10) catch return null;
    const m = if (ms_txt.len > 0) std.fmt.parseInt(i64, ms_txt, 10) catch return null else 0;
    if (m > 59) return null;
    if (meio) |pm| {
        if (h < 1 or h > 12) return null;
        if (h == 12) h = 0;
        if (pm) h += 12;
    } else if (h > 23) return null;
    return .{ h, m };
}

/// "25/12", "12/25" (com `dia_primeiro` false), "25/12/2027", "25.12", "25.12.2027",
/// "2027-12-25", "2027/12/25". [ano (0 = sem), mês, dia].
fn lerData(s: []const u8, dia_primeiro: bool) ?[3]i64 {
    const sep: u8 = for (s) |ch| {
        if (ch == '/' or ch == '.' or ch == '-') break ch;
    } else return null;
    var parts: [3][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, s, "."), sep);
    while (it.next()) |p| {
        if (n == 3 or p.len == 0 or p.len > 4) return null;
        for (p) |ch| if (!std.ascii.isDigit(ch)) return null;
        parts[n] = p;
        n += 1;
    }
    if (n < 2) return null;
    var v: [3]i64 = undefined;
    for (parts[0..n], 0..) |p, i| v[i] = std.fmt.parseInt(i64, p, 10) catch return null;
    // Ano na frente: ano-mês-dia.
    if (parts[0].len == 4) {
        if (n != 3) return null;
        return .{ v[0], v[1], v[2] };
    }
    if (sep == '-') return null;
    for (parts[0..2]) |p| if (p.len > 2) return null;
    var ano: i64 = 0;
    if (n == 3) {
        if (parts[2].len == 2) ano = 2000 + v[2] else if (parts[2].len == 4) ano = v[2] else return null;
    }
    // Com pontos, sempre dia.mês; com barra, o jeito do idioma, a não ser que um dos dois
    // só possa ser dia.
    const dia_antes = sep == '.' or (if (v[0] > 12) true else if (v[1] > 12) false else dia_primeiro);
    const dia = if (dia_antes) v[0] else v[1];
    const mes = if (dia_antes) v[1] else v[0];
    return .{ ano, mes, dia };
}

fn dataExiste(ano: i64, mes: i64, dia: i64) bool {
    if (ano < 1970 or ano > 9999 or mes < 1 or mes > 12 or dia < 1) return false;
    const c = lembretes.civilFromDays(lembretes.daysFromCivil(ano, mes, dia));
    return c.year == ano and c.month == mes and c.day == dia;
}

// --- Recusas ------------------------------------------------------------------------------

/// Por que a mensagem não saiu (o cartão diz com palavras; ui/agendadas.zig).
pub const Erro = enum(u8) {
    nenhum,
    /// Sem permissão para enviar no canal (ou a thread trancada).
    sem_permissao,
    /// De castigo ou em quarentena no servidor.
    castigo,
    /// Modo lento, ou o Discord pediu para esperar (429).
    modo_lento,
    /// O canal sumiu (apagado, ou a pessoa saiu do servidor).
    canal_sumiu,
    /// O Discord recusou a sessão (401): entrar de novo.
    sessao,
    /// Sem resposta do Discord (a rede caiu no meio).
    rede,
    /// Outra recusa (o código HTTP fica em `http`).
    recusada,
    /// Passou do limite de caracteres da conta.
    longa,
};

/// O motivo para o portão de envio da caixa (core/limites.zig); null = pode mandar.
pub fn erroDoBloqueio(r: limites.Reason) ?Erro {
    return switch (r) {
        .none, .connecting => null,
        .timed_out, .quarantined => .castigo,
        .thread_locked, .thread_no_permission, .no_permission => .sem_permissao,
        .slowmode, .rate_limited => .modo_lento,
    };
}

/// O motivo para a resposta do Discord ao POST (status 0 = sem resposta) e o `code` do
/// corpo do erro (0 = sem).
pub fn erroDoHttp(status: u16, code: u32) Erro {
    return switch (code) {
        10003 => .canal_sumiu, // Unknown Channel
        50001, 50013 => .sem_permissao, // Missing Access, Missing Permissions
        20016, 20028 => .modo_lento, // slowmode, o limite do canal
        50035, 40005 => .recusada, // Invalid Form Body, grande demais
        else => switch (status) {
            0 => .rede,
            401 => .sessao,
            403 => .sem_permissao,
            404 => .canal_sumiu,
            429 => .modo_lento,
            else => .recusada,
        },
    };
}

// --- A lista ---------------------------------------------------------------------------------

pub const Estado = enum {
    /// Esperando a hora (ou a conexão, com `caixa`).
    agendada,
    /// A hora passou com o app fechado ou sem conexão: a pessoa escolhe.
    atrasada,
    /// Saiu; esperando o Discord confirmar.
    enviando,
    /// O Discord (ou o portão da caixa) recusou: o motivo em `erro`.
    falhou,
};

pub const Item = struct {
    /// Número local, o mesmo no arquivo (0 não existe).
    id: u32,
    channel: Id,
    /// 0 = mensagem direta.
    guild: Id = 0,
    /// Respondendo a esta mensagem (0 = não).
    reply_to: Id = 0,
    /// Quando foi agendada (s) e quando sai (ms, UTC).
    created_s: i64 = 0,
    due_ms: i64,
    estado: Estado = .agendada,
    erro: Erro = .nenhum,
    /// O código HTTP da recusa (`recusada`).
    http: u16 = 0,
    /// O envio começou e a resposta não chegou (o app fechou, a confirmação se perdeu):
    /// pode ter ido. Vai para o arquivo.
    tentou: bool = false,
    /// "Quando conectar" (ou "Enviar agora" sem conexão): sai assim que a conexão estiver
    /// pronta, nesta sessão do app.
    caixa: bool = false,
    /// As opções da caixa na hora de agendar (silenciosa, sem prévias, sem menções,
    /// mencionar quem recebe a resposta, apagar depois de, /tts).
    opts: envio.SendOpts = .{},
    channel_name: []const u8,
    guild_name: []const u8,
    /// O texto como vai (as menções já como <@id>).
    content: []const u8,

    // Só na memória:
    /// Agendada (ou mandada agora) nesta sessão: a "quando conectar" de antes de o app
    /// fechar pergunta em vez de sair.
    sessao: bool = false,
    /// O nonce do envio em andamento (`enviando`).
    nonce: u64 = 0,
    enviando_desde_ms: i64 = 0,

    /// Precisa que a pessoa escolha (atrasou ou foi recusada).
    pub fn decidir(it: *const Item) bool {
        return it.estado == .atrasada or it.estado == .falhou;
    }

    fn free(it: *const Item, gpa: std.mem.Allocator) void {
        for ([_][]const u8{ it.channel_name, it.guild_name, it.content }) |t| gpa.free(t);
    }
};

/// O que a interface pede (app_agendadas.zig faz). Os textos vêm alocados com o gpa da
/// interface.
pub const Action = union(enum) {
    /// O texto da caixa vai para a lista (e a caixa esvazia). `caixa`: "quando conectar".
    agendar: struct { due_ms: i64, caixa: bool = false },
    /// Editar: o texto novo e a hora (`caixa`: "quando conectar").
    editar: struct { id: u32, due_ms: i64, text: []const u8, caixa: bool = false },
    /// Outra hora (a atrasada e a recusada voltam a esperar).
    reagendar: struct { id: u32, due_ms: i64 },
    /// Sai agora (sem conexão: assim que conectar).
    enviar_agora: u32,
    cancelar: u32,
    /// Abre (ou fecha) a lista: a aba Agendadas do painel das salvas.
    abrir_lista,
};

pub const Contagem = struct {
    total: usize = 0,
    decidir: usize = 0,
    caixa: usize = 0,
    /// A próxima hora marcada que vai sair (0 = nenhuma).
    proxima_ms: i64 = 0,
};

pub const Lista = struct {
    /// Na ordem da hora (a que sai antes, antes).
    items: std.ArrayList(Item) = .empty,
    /// Conta dona da lista (cada conta tem o seu arquivo); 0 = nenhuma.
    owner: Id = 0,
    next_id: u32 = 1,

    pub fn deinit(l: *Lista, gpa: std.mem.Allocator) void {
        l.clear(gpa);
        l.items.deinit(gpa);
    }

    pub fn clear(l: *Lista, gpa: std.mem.Allocator) void {
        for (l.items.items) |*it| it.free(gpa);
        l.items.clearRetainingCapacity();
        l.next_id = 1;
    }

    pub fn find(l: *const Lista, id: u32) ?*Item {
        for (l.items.items) |*it| if (it.id == id) return it;
        return null;
    }

    /// Insere uma cópia de `src` (os textos são duplicados) e devolve o número dela.
    /// `src.id` 0 (ou repetido) ganha um novo. error.Cheia: passou de `max_items`.
    pub fn add(l: *Lista, gpa: std.mem.Allocator, src: Item) !u32 {
        if (l.items.items.len >= max_items) return error.Cheia;
        var it = src;
        if (it.id == 0 or l.find(it.id) != null) it.id = l.next_id;
        it.channel_name = try gpa.dupe(u8, lembretes.clip(src.channel_name, max_nome));
        errdefer gpa.free(it.channel_name);
        it.guild_name = try gpa.dupe(u8, lembretes.clip(src.guild_name, max_nome));
        errdefer gpa.free(it.guild_name);
        it.content = try gpa.dupe(u8, lembretes.clip(src.content, max_texto));
        errdefer gpa.free(it.content);
        try l.items.append(gpa, it);
        l.next_id = @max(l.next_id, it.id +% 1);
        if (l.next_id == 0) l.next_id = 1;
        l.sort();
        return it.id;
    }

    pub fn remove(l: *Lista, gpa: std.mem.Allocator, id: u32) bool {
        for (l.items.items, 0..) |*it, i| if (it.id == id) {
            it.free(gpa);
            _ = l.items.orderedRemove(i);
            return true;
        };
        return false;
    }

    /// Troca o texto. false: não existe, está saindo, ou o texto ficou vazio.
    pub fn setTexto(l: *Lista, gpa: std.mem.Allocator, id: u32, texto: []const u8) !bool {
        const it = l.find(id) orelse return false;
        if (it.estado == .enviando) return false;
        const t = lembretes.clip(std.mem.trim(u8, texto, " \t\r\n"), max_texto);
        if (t.len == 0) return false;
        if (std.mem.eql(u8, t, it.content)) return true;
        const owned = try gpa.dupe(u8, t);
        gpa.free(it.content);
        it.content = owned;
        return true;
    }

    /// Outra hora: volta a esperar (a atrasada e a recusada também).
    pub fn reagendar(l: *Lista, id: u32, due_ms: i64) bool {
        const it = l.find(id) orelse return false;
        if (it.estado == .enviando) return false;
        it.due_ms = due_ms;
        it.estado = .agendada;
        it.erro = .nenhum;
        it.http = 0;
        it.tentou = false;
        it.caixa = false;
        l.sort();
        return true;
    }

    /// "Enviar agora": sai na próxima volta conectada (sem conexão, assim que conectar).
    pub fn enviarAgora(l: *Lista, id: u32, now_ms: i64) bool {
        if (!l.reagendar(id, now_ms)) return false;
        const it = l.find(id).?;
        it.caixa = true;
        it.sessao = true;
        return true;
    }

    /// O app mandou (com este nonce): espera a confirmação.
    pub fn marcarEnviando(l: *Lista, id: u32, nonce: u64, now_ms: i64) void {
        const it = l.find(id) orelse return;
        it.estado = .enviando;
        it.nonce = nonce;
        it.enviando_desde_ms = now_ms;
        it.tentou = true;
    }

    /// Nem saiu (o portão da caixa, o limite de caracteres): o motivo fica.
    pub fn recusar(l: *Lista, id: u32, erro: Erro) void {
        const it = l.find(id) orelse return;
        it.estado = .falhou;
        it.erro = erro;
        it.http = 0;
        it.tentou = false;
    }

    /// A do envio `nonce` (só a que está saindo).
    pub fn porNonce(l: *const Lista, nonce: u64) ?*Item {
        if (nonce == 0) return null;
        for (l.items.items) |*it| if (it.estado == .enviando and it.nonce == nonce) return it;
        return null;
    }

    /// O Discord confirmou o envio `nonce`: sai da lista. O número dela (null = não era daqui).
    pub fn confirmar(l: *Lista, gpa: std.mem.Allocator, nonce: u64) ?u32 {
        const it = l.porNonce(nonce) orelse return null;
        const id = it.id;
        _ = l.remove(gpa, id);
        return id;
    }

    /// O Discord recusou (ou não respondeu) o envio `nonce`: fica com o motivo. Sem resposta
    /// (`rede`), pode ter ido. A mensagem (null = não era daqui).
    pub fn falhar(l: *Lista, nonce: u64, status: u16, code: u32) ?*Item {
        const it = l.porNonce(nonce) orelse return null;
        it.estado = .falhou;
        it.erro = erroDoHttp(status, code);
        it.http = status;
        it.tentou = it.erro == .rede;
        it.nonce = 0;
        return it;
    }

    /// A lista acabou de vir do arquivo: a hora que passou com o app fechado já é atrasada,
    /// e a "quando conectar" de outra sessão também (as duas perguntam). Quantas mudaram.
    pub fn aoAbrir(l: *Lista, now_ms: i64) usize {
        var n: usize = 0;
        for (l.items.items) |*it| {
            if (it.estado != .agendada or it.sessao) continue;
            if (!it.caixa and it.due_ms > now_ms) continue;
            it.estado = .atrasada;
            n += 1;
        }
        return n;
    }

    pub const Passo = struct {
        /// Quantas de `out` saem agora.
        enviar: usize = 0,
        /// Quantas acabaram de ficar atrasadas (a pessoa escolhe).
        atrasaram: usize = 0,
    };

    /// O que fazer agora. Sem conexão, nada (a hora que passar assim vira atrasada quando
    /// ela voltar). Conectado desde `online_desde_ms`: sai a que venceu com a conexão no
    /// ar (até `folga_ms` atrasada) e a "quando conectar" desta sessão; a que venceu antes
    /// da conexão (o app fechado, a rede fora) e a "quando conectar" de outra sessão ficam
    /// atrasadas; a que está saindo há mais de `espera_envio_ms` também (pode ter ido).
    /// Os números das que saem vão para `out` (as que não couberem, na próxima volta).
    pub fn passo(l: *Lista, now_ms: i64, conectado: bool, online_desde_ms: i64, out: []u32) Passo {
        var p: Passo = .{};
        if (!conectado) return p;
        for (l.items.items) |*it| switch (it.estado) {
            .agendada => {
                const sai = if (it.caixa)
                    it.sessao
                else if (it.due_ms > now_ms)
                    continue
                else
                    it.due_ms >= online_desde_ms and now_ms - it.due_ms <= folga_ms;
                if (sai) {
                    if (p.enviar < out.len) {
                        out[p.enviar] = it.id;
                        p.enviar += 1;
                    }
                } else {
                    it.estado = .atrasada;
                    p.atrasaram += 1;
                }
            },
            .enviando => if (now_ms - it.enviando_desde_ms > espera_envio_ms) {
                it.estado = .atrasada;
                it.nonce = 0;
                p.atrasaram += 1;
            },
            .atrasada, .falhou => {},
        };
        return p;
    }

    /// Quando o app precisa acordar (ms UTC); null = nenhuma (sem conexão, nada: quem
    /// acorda é a conexão voltando).
    pub fn nextWake(l: *const Lista, conectado: bool) ?i64 {
        if (!conectado) return null;
        var best: ?i64 = null;
        for (l.items.items) |*it| {
            const t: i64 = switch (it.estado) {
                // A "quando conectar" de outra sessão também: vira atrasada na hora.
                .agendada => if (it.caixa) 0 else it.due_ms,
                .enviando => it.enviando_desde_ms + espera_envio_ms + 1,
                .atrasada, .falhou => continue,
            };
            if (best == null or t < best.?) best = t;
        }
        return best;
    }

    /// As do canal (a faixa em cima da caixa); `channel` 0 = todas.
    pub fn contagem(l: *const Lista, channel: Id) Contagem {
        var c: Contagem = .{};
        for (l.items.items) |*it| {
            if (channel != 0 and it.channel != channel) continue;
            c.total += 1;
            if (it.decidir()) c.decidir += 1;
            if (it.estado == .agendada and it.caixa) c.caixa += 1;
            if (it.estado == .agendada and !it.caixa and (c.proxima_ms == 0 or it.due_ms < c.proxima_ms)) c.proxima_ms = it.due_ms;
        }
        return c;
    }

    fn sort(l: *Lista) void {
        std.sort.insertion(Item, l.items.items, {}, before);
    }

    fn before(_: void, a: Item, b: Item) bool {
        return if (a.due_ms != b.due_ms) a.due_ms < b.due_ms else a.id < b.id;
    }

    /// `{"version":1,"scheduled":[{...}]}`, com os IDs do Discord como texto. A que está
    /// saindo vai como agendada com `attempted` (aberto de novo, pergunta).
    pub fn write(l: *const Lista, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
        try out.appendSlice(gpa, "{\"version\":1,\"scheduled\":[");
        for (l.items.items, 0..) |it, i| {
            if (i > 0) try out.append(gpa, ',');
            const estado: []const u8 = switch (it.estado) {
                .agendada, .enviando => "scheduled",
                .atrasada => "overdue",
                .falhou => "failed",
            };
            try out.print(gpa, "\n{{\"id\":{d},\"channel\":\"{d}\",\"guild\":\"{d}\",\"reply_to\":\"{d}\",\"created\":{d},\"due_ms\":{d},\"state\":\"{s}\"", .{ it.id, it.channel, it.guild, it.reply_to, it.created_s, it.due_ms, estado });
            if (it.estado == .falhou) try out.print(gpa, ",\"error\":\"{t}\",\"http\":{d}", .{ it.erro, it.http });
            if (it.tentou) try out.appendSlice(gpa, ",\"attempted\":true");
            if (it.caixa) try out.appendSlice(gpa, ",\"when_connected\":true");
            const o = it.opts;
            if (o.silent) try out.appendSlice(gpa, ",\"silent\":true");
            if (o.no_embeds) try out.appendSlice(gpa, ",\"no_embeds\":true");
            if (o.no_pings) try out.appendSlice(gpa, ",\"no_pings\":true");
            if (!o.ping_reply) try out.appendSlice(gpa, ",\"ping_reply\":false");
            if (o.tts) try out.appendSlice(gpa, ",\"tts\":true");
            if (o.autodestruir_ms != 0) try out.print(gpa, ",\"delete_after_ms\":{d}", .{o.autodestruir_ms});
            const fields = [_]struct { []const u8, []const u8 }{
                .{ "channel_name", it.channel_name },
                .{ "guild_name", it.guild_name },
                .{ "content", it.content },
            };
            for (fields) |f| {
                try out.print(gpa, ",\"{s}\":", .{f[0]});
                try j.writeString(out, gpa, f[1]);
            }
            try out.append(gpa, '}');
        }
        try out.appendSlice(gpa, "\n]}\n");
    }

    /// Lê o arquivo (substitui a lista). Entradas sem canal, hora ou texto são puladas; a
    /// que estava saindo quando o app fechou (`attempted`) volta atrasada. Arquivo estragado
    /// (cortado no meio, outra coisa): erro, e a lista fica como estava.
    pub fn read(l: *Lista, gpa: std.mem.Allocator, text: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), text, .{});
        if (root != .object) return error.InvalidFormat;
        const lista = j.get(root, "scheduled") orelse return error.InvalidFormat;
        if (lista != .array) return error.InvalidFormat;
        l.clear(gpa);
        for (lista.array.items) |v| {
            if (l.items.items.len >= max_items) break;
            if (v != .object) continue;
            const ch = j.id(j.get(v, "channel")) orelse continue;
            if (ch == 0) continue;
            const due = j.int(j.get(v, "due_ms")) orelse continue;
            const content = j.str(j.get(v, "content")) orelse continue;
            if (std.mem.trim(u8, content, " \t\r\n").len == 0) continue;
            const raw_id = j.int(j.get(v, "id")) orelse 0;
            const tentou = flag(v, "attempted");
            const estado_txt = j.str(j.get(v, "state")) orelse "scheduled";
            var estado: Estado = if (std.mem.eql(u8, estado_txt, "overdue"))
                .atrasada
            else if (std.mem.eql(u8, estado_txt, "failed")) .falhou else .agendada;
            // Saiu e a resposta não veio antes de o app fechar: pode ter ido. Pergunta.
            if (estado == .agendada and tentou) estado = .atrasada;
            const erro: Erro = if (estado == .falhou) blk: {
                const e = j.str(j.get(v, "error")) orelse "";
                break :blk std.meta.stringToEnum(Erro, e) orelse .recusada;
            } else .nenhum;
            const http = j.int(j.get(v, "http")) orelse 0;
            const apaga = j.int(j.get(v, "delete_after_ms")) orelse 0;
            _ = try l.add(gpa, .{
                .id = if (raw_id > 0 and raw_id <= std.math.maxInt(u32)) @intCast(raw_id) else 0,
                .channel = ch,
                .guild = j.id(j.get(v, "guild")) orelse 0,
                .reply_to = j.id(j.get(v, "reply_to")) orelse 0,
                .created_s = j.int(j.get(v, "created")) orelse 0,
                .due_ms = due,
                .estado = estado,
                .erro = if (erro == .nenhum and estado == .falhou) .recusada else erro,
                .http = @intCast(std.math.clamp(http, 0, 999)),
                .tentou = tentou,
                .caixa = flag(v, "when_connected"),
                .opts = .{
                    .silent = flag(v, "silent"),
                    .no_embeds = flag(v, "no_embeds"),
                    .no_pings = flag(v, "no_pings"),
                    .ping_reply = if (j.get(v, "ping_reply")) |x| !(x == .bool and !x.bool) else true,
                    .tts = flag(v, "tts"),
                    .autodestruir_ms = if (apaga > 0) apaga else 0,
                },
                .channel_name = j.str(j.get(v, "channel_name")) orelse "?",
                .guild_name = j.str(j.get(v, "guild_name")) orelse "",
                .content = content,
            });
        }
    }
};

fn flag(v: std.json.Value, name: []const u8) bool {
    const x = j.get(v, name) orelse return false;
    return x == .bool and x.bool;
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

fn brasilia(_: i64) i64 {
    return -3 * 3600;
}

fn utc(_: i64) i64 {
    return 0;
}

/// Nova York em 2026: horário de verão de 8/3 às 2:00 (7:00 UTC) a 1º/11 às 2:00 (6:00 UTC).
fn newYork(s: i64) i64 {
    const start = (lembretes.daysFromCivil(2026, 3, 8) * 86400) + 7 * 3600;
    const end = (lembretes.daysFromCivil(2026, 11, 1) * 86400) + 6 * 3600;
    return if (s >= start and s < end) -4 * 3600 else -5 * 3600;
}

fn local(zone: Zone, y: i64, mo: i64, d: i64, h: i64, mi: i64) i64 {
    return lembretes.atLocal(zone, lembretes.daysFromCivil(y, mo, d), h, mi);
}

fn utcMs(y: i64, mo: i64, d: i64, h: i64, mi: i64) i64 {
    return (lembretes.daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60) * 1000;
}

test "agendadas: as escolhas prontas" {
    // Terça, 17/11/2026, 14:32:10 em Brasília.
    const now = utcMs(2026, 11, 17, 17, 32) + 10_000;
    try tt.expectEqual(now + 30 * 60_000, presetDue(.min30, now, brasilia));
    try tt.expectEqual(now + 3_600_000, presetDue(.h1, now, brasilia));
    try tt.expectEqual(utcMs(2026, 11, 18, 12, 0), presetDue(.amanha9, now, brasilia));
    // 23:59 e 0:01: amanhã é o dia do calendário local.
    try tt.expectEqual(local(brasilia, 2026, 11, 18, 9, 0), presetDue(.amanha9, local(brasilia, 2026, 11, 17, 23, 59), brasilia));
    try tt.expectEqual(local(brasilia, 2026, 11, 19, 9, 0), presetDue(.amanha9, local(brasilia, 2026, 11, 18, 0, 1), brasilia));
    // Virada do ano e o horário de verão (amanhã às 9:00 já no horário novo).
    try tt.expectEqual(utcMs(2027, 1, 1, 9, 0), presetDue(.amanha9, utcMs(2026, 12, 31, 23, 30), utc));
    try tt.expectEqual(utcMs(2026, 3, 8, 13, 0), presetDue(.amanha9, local(newYork, 2026, 3, 7, 20, 0), newYork));
    try tt.expect(horaValida(presetDue(.min30, now, brasilia), now));
    try tt.expect(!horaValida(now, now));
    try tt.expect(!horaValida(now - 1, now));
    try tt.expect(!horaValida(now + max_adiante_ms + 1, now));
}

test "agendadas: ler a hora digitada" {
    // Terça, 17/11/2026, 14:32:10 em Brasília.
    const now = utcMs(2026, 11, 17, 17, 32) + 10_000;
    const z = brasilia;
    // Durações (com unidade), em vários idiomas.
    try tt.expectEqual(@as(?i64, now + 30 * 60_000), lerHorario("30m", now, z, true));
    try tt.expectEqual(@as(?i64, now + 2 * 3_600_000), lerHorario(" 2h ", now, z, true));
    try tt.expectEqual(@as(?i64, now + 45 * 60_000), lerHorario("em 45 min", now, z, true));
    try tt.expectEqual(@as(?i64, now + 3 * 3_600_000), lerHorario("in 3 hours", now, z, false));
    try tt.expectEqual(@as(?i64, now + 2 * 3_600_000), lerHorario("через 2 часа", now, z, true));
    try tt.expectEqual(@as(?i64, now + 30 * 60_000), lerHorario("30分", now, z, false));
    try tt.expectEqual(@as(?i64, now + 86_400_000), lerHorario("+1d", now, z, true));
    try tt.expectEqual(@as(?i64, null), lerHorario("0m", now, z, true));
    try tt.expectEqual(@as(?i64, null), lerHorario("400 dias", now, z, true));
    // Hora do dia: hoje se ainda vem, senão amanhã.
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 30)), lerHorario("18:30", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 30)), lerHorario("18h30", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("9", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("9am", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 30)), lerHorario("6:30 PM", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 0, 0)), lerHorario("12am", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 15, 0)), lerHorario("3 p.m.", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 14, 0)), lerHorario("14:00", now, z, true));
    // Dia e hora, em qualquer ordem e com "às"/"at".
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("amanhã às 9:00", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 21, 15)), lerHorario("9:15pm tomorrow", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("завтра", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 8, 0)), lerHorario("明日 8:00", now, z, false));
    // "hoje" com uma hora que já passou: passado (quem chama avisa).
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 10, 0)), lerHorario("hoje 10:00", now, z, true));
    // Datas: o jeito do idioma, os pontos, o ano na frente, o ano que vem.
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 25, 14, 0)), lerHorario("25/12 14:00", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 25, 14, 0)), lerHorario("12/25 2pm", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2027, 4, 3, 9, 0)), lerHorario("03/04", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2027, 3, 4, 9, 0)), lerHorario("03/04", now, z, false));
    // 25/12 com o idioma de mês na frente: 25 só pode ser o dia.
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 25, 9, 0)), lerHorario("25/12", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 1, 9, 0)), lerHorario("1.12.", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2027, 12, 25, 18, 0)), lerHorario("25.12.2027 18:00", now, z, false));
    try tt.expectEqual(@as(?i64, local(z, 2027, 1, 2, 7, 5)), lerHorario("2027-01-02 07:05", now, z, true));
    try tt.expectEqual(@as(?i64, local(z, 2027, 1, 2, 9, 0)), lerHorario("2/1/27", now, z, true));
    // Sem ano e já passou neste: o do ano que vem.
    try tt.expectEqual(@as(?i64, local(z, 2027, 11, 17, 10, 0)), lerHorario("17/11 10:00", now, z, true));
    // Com o ano, no passado: devolve (quem chama diz que já passou).
    try tt.expectEqual(@as(?i64, local(z, 2025, 1, 1, 9, 0)), lerHorario("01/01/2025", now, z, true));
    // O que não é hora.
    for ([_][]const u8{ "", "   ", "amanhã depois", "25:00", "18:60", "13pm", "0am", "31/02", "2027-13-01", "18:3", "1/2/3/4", "abc", "pm", "hoje amanhã", "9 9", "25-12" }) |s| {
        if (lerHorario(s, now, z, true)) |v| {
            std.debug.print("'{s}' deveria falhar e deu {d}\n", .{ s, v });
            return error.TestUnexpectedResult;
        }
    }
    // "18h" sozinho é duração ("daqui a 18h"); com os minutos, hora do dia.
    try tt.expectEqual(@as(?i64, now + 18 * 3_600_000), lerHorario("18h", now, z, true));
    try tt.expectEqual(@as(?i64, null), lerHorario("18h30m", now, z, true));
}

test "agendadas: hora digitada no horário de verão" {
    // Sábado 7/3/2026 às 20:00 em Nova York: amanhã às 9:00 já é EDT (13:00 UTC).
    const now = local(newYork, 2026, 3, 7, 20, 0);
    try tt.expectEqual(@as(?i64, utcMs(2026, 3, 8, 13, 0)), lerHorario("tomorrow 9am", now, newYork, false));
    // 2:30 do dia do pulo não existe: vira 3:30 EDT.
    try tt.expectEqual(@as(?i64, utcMs(2026, 3, 8, 7, 30)), lerHorario("3/8 2:30", now, newYork, false));
}

test "agendadas: motivo da recusa" {
    try tt.expectEqual(Erro.sem_permissao, erroDoHttp(403, 50013));
    try tt.expectEqual(Erro.sem_permissao, erroDoHttp(403, 0));
    try tt.expectEqual(Erro.canal_sumiu, erroDoHttp(404, 10003));
    try tt.expectEqual(Erro.canal_sumiu, erroDoHttp(404, 0));
    try tt.expectEqual(Erro.sessao, erroDoHttp(401, 0));
    try tt.expectEqual(Erro.modo_lento, erroDoHttp(429, 20016));
    try tt.expectEqual(Erro.modo_lento, erroDoHttp(429, 0));
    try tt.expectEqual(Erro.rede, erroDoHttp(0, 0));
    try tt.expectEqual(Erro.recusada, erroDoHttp(400, 50035));
    try tt.expectEqual(Erro.recusada, erroDoHttp(500, 0));
    try tt.expectEqual(@as(?Erro, null), erroDoBloqueio(.none));
    try tt.expectEqual(@as(?Erro, null), erroDoBloqueio(.connecting));
    try tt.expectEqual(@as(?Erro, .sem_permissao), erroDoBloqueio(.no_permission));
    try tt.expectEqual(@as(?Erro, .sem_permissao), erroDoBloqueio(.thread_locked));
    try tt.expectEqual(@as(?Erro, .castigo), erroDoBloqueio(.timed_out));
    try tt.expectEqual(@as(?Erro, .modo_lento), erroDoBloqueio(.slowmode));
}

fn sample(due: i64, content: []const u8) Item {
    return .{ .id = 0, .channel = 10, .guild = 5, .created_s = 1, .due_ms = due, .channel_name = "geral", .guild_name = "Zig Brasil", .content = content };
}

test "agendadas: sai na hora com a conexão no ar" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    // Conectado desde antes de agendar.
    const online = base - 3_600_000;
    const a = try l.add(gpa, sample(base + 60_000, "oi"));
    var s2 = sample(base + 3_600_000, "depois");
    s2.channel = 11;
    const b = try l.add(gpa, s2);
    var out: [lote]u32 = undefined;
    try tt.expectEqual(@as(?i64, base + 60_000), l.nextWake(true));
    // Sem conexão: não acorda nem faz nada.
    try tt.expectEqual(@as(?i64, null), l.nextWake(false));
    try tt.expectEqual(@as(usize, 0), l.passo(base + 70_000, false, online, &out).enviar);
    // Antes da hora, nada.
    try tt.expectEqual(@as(usize, 0), l.passo(base + 59_999, true, online, &out).enviar);
    // Na hora (e um pouco depois, dentro da folga): sai.
    const p = l.passo(base + 61_000, true, online, &out);
    try tt.expectEqual(@as(usize, 1), p.enviar);
    try tt.expectEqual(@as(usize, 0), p.atrasaram);
    try tt.expectEqual(a, out[0]);
    l.marcarEnviando(a, 4242, base + 61_000);
    try tt.expect(l.find(a).?.tentou);
    // Saindo: não sai de novo; acorda no fim da espera.
    try tt.expectEqual(@as(usize, 0), l.passo(base + 62_000, true, online, &out).enviar);
    try tt.expectEqual(@as(?i64, base + 61_000 + espera_envio_ms + 1), l.nextWake(true));
    // O Discord confirmou: sai da lista; o outro continua.
    try tt.expectEqual(@as(?u32, null), l.confirmar(gpa, 1));
    try tt.expectEqual(@as(?u32, a), l.confirmar(gpa, 4242));
    try tt.expect(l.find(a) == null);
    try tt.expectEqual(@as(?i64, base + 3_600_000), l.nextWake(true));
    // A contagem do canal: a outra é de outro canal.
    try tt.expectEqual(@as(usize, 0), l.contagem(10).total);
    const cb = l.contagem(11);
    try tt.expectEqual(@as(usize, 1), cb.total);
    try tt.expectEqual(base + 3_600_000, cb.proxima_ms);
    // Recusada pelo Discord: fica, com o motivo, e não acorda mais.
    _ = l.passo(base + 3_600_000, true, online, &out);
    l.marcarEnviando(b, 99, base + 3_600_000);
    const f = l.falhar(99, 403, 50013).?;
    try tt.expectEqual(Estado.falhou, f.estado);
    try tt.expectEqual(Erro.sem_permissao, f.erro);
    try tt.expect(!f.tentou);
    try tt.expectEqual(@as(?i64, null), l.nextWake(true));
    try tt.expectEqual(@as(usize, 1), l.contagem(0).decidir);
    // Reagendar: volta a esperar, sem o motivo.
    try tt.expect(l.reagendar(b, base + 7_200_000));
    try tt.expectEqual(Erro.nenhum, l.find(b).?.erro);
    try tt.expectEqual(@as(?i64, base + 7_200_000), l.nextWake(true));
}

test "agendadas: a hora que passou sem o app pergunta" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    const a = try l.add(gpa, sample(base - 3_600_000, "venceu com o app fechado"));
    const b = try l.add(gpa, sample(base + 30_000, "daqui a pouco"));
    var out: [lote]u32 = undefined;
    // O app conectou agora: a vencida acorda o laço na hora e fica atrasada, sem sair.
    try tt.expect(l.nextWake(true).? <= base);
    const p = l.passo(base, true, base, &out);
    try tt.expectEqual(@as(usize, 0), p.enviar);
    try tt.expectEqual(@as(usize, 1), p.atrasaram);
    try tt.expectEqual(Estado.atrasada, l.find(a).?.estado);
    try tt.expect(l.find(a).?.decidir());
    try tt.expectEqual(@as(?i64, base + 30_000), l.nextWake(true));
    // A de daqui a 30 s sai na hora.
    try tt.expectEqual(@as(usize, 1), l.passo(base + 30_000, true, base, &out).enviar);
    try tt.expectEqual(b, out[0]);
    l.marcarEnviando(b, 7, base + 30_000);

    // A rede caiu antes da hora e voltou depois: atrasada também.
    const c = try l.add(gpa, sample(base + 600_000, "na queda"));
    _ = l.passo(base + 650_000, false, base, &out);
    try tt.expectEqual(Estado.agendada, l.find(c).?.estado);
    const q = l.passo(base + 700_000, true, base + 690_000, &out);
    try tt.expectEqual(@as(usize, 0), q.enviar);
    try tt.expectEqual(Estado.atrasada, l.find(c).?.estado);
    // O envio de `b` ficou sem confirmação além da espera: atrasada, e pode ter ido.
    try tt.expectEqual(Estado.atrasada, l.find(b).?.estado);
    try tt.expect(l.find(b).?.tentou);

    // Com a conexão no ar o tempo todo, mas o laço parado (o computador dormiu): passou da
    // folga, pergunta.
    const e = try l.add(gpa, sample(base + 1_000_000, "dormiu"));
    _ = l.passo(base + 1_000_000 + folga_ms + 1, true, base, &out);
    try tt.expectEqual(Estado.atrasada, l.find(e).?.estado);

    // "Enviar agora" numa atrasada: sai na próxima volta conectada.
    try tt.expect(l.enviarAgora(a, base + 2_000_000));
    try tt.expectEqual(Estado.agendada, l.find(a).?.estado);
    try tt.expect(!l.find(a).?.tentou);
    try tt.expectEqual(@as(?i64, 0), l.nextWake(true));
    try tt.expectEqual(@as(usize, 0), l.passo(base + 2_000_000, false, base, &out).enviar);
    try tt.expectEqual(@as(usize, 1), l.passo(base + 2_000_001, true, base + 2_000_001, &out).enviar);
    try tt.expectEqual(a, out[0]);
}

test "agendadas: quando conectar" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    var s = sample(base, "escrita sem conexão");
    s.caixa = true;
    s.sessao = true;
    const a = try l.add(gpa, s);
    // Da sessão anterior (veio do arquivo): pergunta.
    var s2 = sample(base - 86_400_000, "de ontem");
    s2.caixa = true;
    const b = try l.add(gpa, s2);
    var out: [lote]u32 = undefined;
    try tt.expectEqual(@as(usize, 0), l.passo(base + 5000, false, 0, &out).enviar);
    try tt.expectEqual(@as(usize, 2), l.contagem(10).caixa);
    // Conectou: a desta sessão sai, mesmo depois da hora em que foi escrita.
    const p = l.passo(base + 300_000, true, base + 299_000, &out);
    try tt.expectEqual(@as(usize, 1), p.enviar);
    try tt.expectEqual(a, out[0]);
    try tt.expectEqual(@as(usize, 1), p.atrasaram);
    try tt.expectEqual(Estado.atrasada, l.find(b).?.estado);
}

test "agendadas: muitas de uma vez saem em lotes, na ordem" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    var ids: [lote + 2]u32 = undefined;
    for (&ids, 0..) |*id, i| id.* = try l.add(gpa, sample(base + @as(i64, @intCast(lote + 2 - i)), "x"));
    var out: [lote]u32 = undefined;
    const p = l.passo(base + 10, true, 0, &out);
    try tt.expectEqual(@as(usize, lote), p.enviar);
    // A que vence antes sai antes (a última inserida tem a hora mais cedo).
    try tt.expectEqual(ids[ids.len - 1], out[0]);
    for (out[0..p.enviar], 0..) |id, k| l.marcarEnviando(id, 100 + k, base + 10);
    try tt.expectEqual(@as(usize, 2), l.passo(base + 11, true, 0, &out).enviar);
    try tt.expectError(error.Cheia, blk: {
        var cheia: Lista = .{};
        defer cheia.deinit(gpa);
        for (0..max_items) |_| _ = try cheia.add(gpa, sample(base, "x"));
        break :blk cheia.add(gpa, sample(base, "x"));
    });
}

test "agendadas: gravar e ler de volta, e o arquivo estragado" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    var s = sample(base, "olha \"isso\"\nlinha 2 ✨ <@123>");
    s.reply_to = 77;
    s.opts = .{ .silent = true, .no_pings = true, .ping_reply = false, .autodestruir_ms = 3_600_000 };
    const a = try l.add(gpa, s);
    const b = try l.add(gpa, sample(base + 10, "recusada"));
    const c = try l.add(gpa, sample(base + 20, "saindo"));
    var s4 = sample(base + 30, "quando conectar");
    s4.caixa = true;
    s4.sessao = true;
    s4.guild = 0;
    s4.guild_name = "";
    const e = try l.add(gpa, s4);
    l.marcarEnviando(b, 5, base);
    _ = l.falhar(5, 404, 10003);
    l.marcarEnviando(c, 6, base);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try l.write(gpa, &out);
    // Nada de token nem de nonce no arquivo.
    try tt.expect(std.mem.indexOf(u8, out.items, "token") == null);
    try tt.expect(std.mem.indexOf(u8, out.items, "nonce") == null);

    var back: Lista = .{};
    defer back.deinit(gpa);
    try back.read(gpa, out.items);
    try tt.expectEqual(@as(usize, 4), back.items.items.len);
    const ra = back.find(a).?;
    try tt.expectEqualStrings("olha \"isso\"\nlinha 2 ✨ <@123>", ra.content);
    try tt.expectEqual(@as(Id, 77), ra.reply_to);
    try tt.expectEqual(@as(Id, 10), ra.channel);
    try tt.expectEqual(base, ra.due_ms);
    try tt.expectEqual(Estado.agendada, ra.estado);
    try tt.expect(ra.opts.silent and ra.opts.no_pings and !ra.opts.ping_reply and !ra.opts.no_embeds);
    try tt.expectEqual(@as(i64, 3_600_000), ra.opts.autodestruir_ms);
    const rb = back.find(b).?;
    try tt.expectEqual(Estado.falhou, rb.estado);
    try tt.expectEqual(Erro.canal_sumiu, rb.erro);
    try tt.expectEqual(@as(u16, 404), rb.http);
    // A que estava saindo quando o app fechou volta atrasada, com o "pode ter ido".
    const rc = back.find(c).?;
    try tt.expectEqual(Estado.atrasada, rc.estado);
    try tt.expect(rc.tentou);
    try tt.expectEqual(@as(u64, 0), rc.nonce);
    // A "quando conectar" volta como tal, mas de outra sessão (pergunta).
    const re = back.find(e).?;
    try tt.expect(re.caixa and !re.sessao);
    try tt.expectEqual(@as(Id, 0), re.guild);
    // O próximo número continua depois dos que vieram do arquivo.
    const n = try back.add(gpa, sample(base, "nova"));
    try tt.expect(n != a and n != b and n != c and n != e);

    // Cortado no meio (a queda no meio da gravação, um disco cheio): erro, e a lista fica.
    var k: usize = 1;
    while (k < out.items.len - 2) : (k += 7) {
        if (back.read(gpa, out.items[0..k])) |_| {
            // Um corte pode cair onde o JSON ainda fecha: só se ficou igual.
            try tt.expectEqual(@as(usize, 5), back.items.items.len);
        } else |_| try tt.expectEqual(@as(usize, 5), back.items.items.len);
    }
    for ([_][]const u8{ "", "{ isso não é json", "[1,2]", "{\"version\":1}", "{\"scheduled\":{}}", "null" }) |bad| {
        if (back.read(gpa, bad)) |_| return error.TestUnexpectedResult else |_| {}
        try tt.expectEqual(@as(usize, 5), back.items.items.len);
    }
    // Entradas sem canal, hora ou texto são puladas; estado e motivo desconhecidos não
    // derrubam; número repetido ganha outro.
    try back.read(gpa,
        \\{"version":1,"scheduled":[{"id":3,"due_ms":5,"content":"sem canal"},
        \\{"id":3,"channel":"1","due_ms":5,"content":"a"},{"id":3,"channel":"1","due_ms":6,"content":"b","state":"failed","error":"???"},
        \\{"channel":"1","content":"sem hora"},{"channel":"1","due_ms":7,"content":"  "},{"channel":"0","due_ms":7,"content":"canal 0"},
        \\{"channel":"1","due_ms":8,"content":"c","state":"zzz"},7,"x"]}
    );
    try tt.expectEqual(@as(usize, 3), back.items.items.len);
    try tt.expect(back.items.items[0].id != back.items.items[1].id);
    try tt.expectEqual(Estado.falhou, back.items.items[1].estado);
    try tt.expectEqual(Erro.recusada, back.items.items[1].erro);
    try tt.expectEqual(Estado.agendada, back.items.items[2].estado);
}

test "agendadas: ao abrir, o que venceu com o app fechado já aparece atrasado" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    const a = try l.add(gpa, sample(base - 1, "venceu"));
    const b = try l.add(gpa, sample(base + 60_000, "ainda vem"));
    var s3 = sample(base - 86_400_000, "quando conectar, de ontem");
    s3.caixa = true;
    const c = try l.add(gpa, s3);
    var s4 = sample(base, "quando conectar, desta sessão");
    s4.caixa = true;
    s4.sessao = true;
    const e = try l.add(gpa, s4);
    var s5 = sample(base - 10, "recusada");
    s5.estado = .falhou;
    s5.erro = .modo_lento;
    const f = try l.add(gpa, s5);
    try tt.expectEqual(@as(usize, 2), l.aoAbrir(base));
    try tt.expectEqual(Estado.atrasada, l.find(a).?.estado);
    try tt.expectEqual(Estado.agendada, l.find(b).?.estado);
    try tt.expectEqual(Estado.atrasada, l.find(c).?.estado);
    try tt.expectEqual(Estado.agendada, l.find(e).?.estado);
    try tt.expectEqual(Estado.falhou, l.find(f).?.estado);
    try tt.expectEqual(Erro.modo_lento, l.find(f).?.erro);
    try tt.expectEqual(@as(usize, 0), l.aoAbrir(base));
}

test "agendadas: editar e cancelar" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const a = try l.add(gpa, sample(1000, "antes"));
    try tt.expect(try l.setTexto(gpa, a, "  depois  "));
    try tt.expectEqualStrings("depois", l.find(a).?.content);
    // Vazio não troca (a mensagem não pode ficar sem texto).
    try tt.expect(!try l.setTexto(gpa, a, "   "));
    try tt.expectEqualStrings("depois", l.find(a).?.content);
    // Saindo não muda.
    l.marcarEnviando(a, 1, 1000);
    try tt.expect(!try l.setTexto(gpa, a, "outra"));
    try tt.expect(!l.reagendar(a, 5000));
    try tt.expect(l.remove(gpa, a));
    try tt.expect(!l.remove(gpa, a));
    try tt.expect(!l.reagendar(a, 5000));
}
