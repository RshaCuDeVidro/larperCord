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
/// Passou mais que isto da hora (o app sem conexão, o computador dormiu, o laço ficou
/// parado): pergunta em vez de mandar atrasada. Uma reconexão rápida não passa disso.
pub const folga_ms: i64 = 2 * 60_000;
/// O menor tempo de espera depois de um 429 sem `retry_after`.
pub const espera_minima_ms: i64 = 1000;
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

/// A hora escolhida na janelinha: o dia e o minuto dos botões e, vindo da hora escrita, o
/// instante exato dela. "2h" é daqui a 2 horas de verdade, com os segundos e sem passar pelo
/// relógio da parede (na hora que se repete na volta do horário de verão, o dia e o minuto
/// sozinhos davam a primeira vez dela, que pode já ter passado). O exato vale enquanto os
/// botões não mudam.
pub const Escolha = struct {
    dia: i64 = 0,
    min: i64 = 0,
    exato: ?i64 = null,
    exato_dia: i64 = 0,
    exato_min: i64 = 0,

    pub fn poe(e: *Escolha, zone: Zone, ms: i64) void {
        e.dia = lembretes.localDay(zone, ms);
        e.min = lembretes.localMinute(zone, ms);
        e.exato = null;
    }

    pub fn poeExato(e: *Escolha, zone: Zone, ms: i64) void {
        e.poe(zone, ms);
        e.exato = ms;
        e.exato_dia = e.dia;
        e.exato_min = e.min;
    }

    pub fn due(e: *const Escolha, zone: Zone) i64 {
        if (e.exato) |x| if (e.dia == e.exato_dia and e.min == e.exato_min) return x;
        return lembretes.atLocal(zone, e.dia, @divFloor(e.min, 60), @mod(e.min, 60));
    }
};

/// O jeito do idioma e do relógio de ler a hora escrita.
pub const Jeito = struct {
    /// "03/04" é 3 de abril (o jeito do idioma; com um número maior que 12, vale o que
    /// fizer sentido).
    dia_primeiro: bool = true,
    /// "18h" sozinho é a hora do dia (em português, "às 18h"); sem, é a duração ("2h", daqui
    /// a 2 horas). "+18h" e "em 18h" são duração nos dois.
    h_do_dia: bool = false,
    /// Relógio de 12 horas: "9" sem am/pm é o próximo 9 que vier (9:00 ou 21:00).
    h12: bool = false,
};

/// A hora digitada no "ou escreva": duração ("30m", "2h", "1d", "45 min", "3 horas",
/// "2 часа", "30分"), hora do dia ("18:30", "9", "9am", "6:30 pm", "18h30", e "18h" com
/// `h_do_dia`), dia ("hoje", "amanhã", "tomorrow", "завтра", "明日") e data ("25/12",
/// "25.12.2027", "2027-12-25"), juntos em qualquer ordem ("amanhã 9h", "25/12 14:00"). A
/// data com pontos é sempre dia.mês, e a de quatro dígitos na frente, ano-mês-dia.
///
/// Só a hora: hoje, ou amanhã se já passou (com `h12` e sem am/pm, a próxima das duas). Só
/// o dia ou a data: às 9:00. A data sem o ano que já passou neste ano: a do ano que vem.
/// Devolve ms UTC (pode ser no passado: quem chama diz que já passou); null = não entendeu.
pub fn lerHorario(texto: []const u8, now_ms: i64, zone: Zone, jeito: Jeito) ?i64 {
    var nb: [160]u8 = undefined;
    const t = normalizar(&nb, texto) orelse return null;
    if (t.len == 0) return null;
    if (lerDuracao(t, jeito.h_do_dia)) |ms| return now_ms + ms;

    var hora: ?Hora = null;
    var dia_rel: ?i64 = null;
    var data: ?[3]i64 = null; // ano (0 = sem), mês, dia
    var it = std.mem.tokenizeScalar(u8, t, ' ');
    while (it.next()) |tok0| {
        var tok = tok0;
        // "9 pm": o am/pm separado vai com o número de antes.
        if (ehAmPm(tok)) return null;
        var jb: [24]u8 = undefined;
        // "18 h": o "h" separado também (com `h_do_dia`).
        if (it.peek()) |prox| if ((ehAmPm(prox) or (jeito.h_do_dia and std.mem.eql(u8, prox, "h"))) and tok.len + prox.len < jb.len) {
            tok = std.fmt.bufPrint(&jb, "{s}{s}", .{ tok, prox }) catch return null;
            _ = it.next();
        };
        if (palavraDia(tok)) |rel| {
            if (dia_rel != null or data != null) return null;
            dia_rel = rel;
        } else if (lerData(tok, jeito.dia_primeiro)) |dt| {
            if (dia_rel != null or data != null) return null;
            data = dt;
        } else if (lerHora(tok)) |hm| {
            if (hora != null) return null;
            hora = hm;
        } else if (!conector(tok)) return null;
    }
    const today = lembretes.localDay(zone, now_ms);
    if (data) |dt| {
        const hm = if (hora) |x| x.hm else .{ 9, 0 };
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
        const hm = if (hora) |x| x.hm else .{ 9, 0 };
        return lembretes.atLocal(zone, today + rel, hm[0], hm[1]);
    }
    const x = hora orelse return null;
    const hm = x.hm;
    // Relógio de 12 horas e nada de am/pm: "9" é o próximo 9, de manhã ou de noite.
    const outra: ?i64 = if (jeito.h12 and !x.ampm and hm[0] >= 1 and hm[0] <= 12) @mod(hm[0], 12) + @as(i64, if (hm[0] == 12) 0 else 12) else null;
    var melhor: ?i64 = null;
    for ([_]?i64{ hm[0], outra }) |hh| {
        const h = hh orelse continue;
        var due = lembretes.atLocal(zone, today, h, hm[1]);
        if (due <= now_ms) due = lembretes.atLocal(zone, today + 1, h, hm[1]);
        if (melhor == null or due < melhor.?) melhor = due;
    }
    return melhor;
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
/// Sem a unidade não é duração (o número sozinho é a hora do dia). Com `h_do_dia`, "18h"
/// sem "+", "em" ou "daqui a" na frente também não ("às 18h" em português).
fn lerDuracao(t0: []const u8, h_do_dia: bool) ?i64 {
    var t = t0;
    var com_prefixo = false;
    for ([_][]const u8{ "+", "in ", "em ", "daqui a ", "daqui ", "через " }) |p| if (std.mem.startsWith(u8, t, p)) {
        t = std.mem.trimStart(u8, t[p.len..], " ");
        com_prefixo = true;
        break;
    };
    var i: usize = 0;
    while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
    if (i == 0 or i > 5) return null;
    const n = std.fmt.parseInt(i64, t[0..i], 10) catch return null;
    const resto = std.mem.trim(u8, t[i..], " ");
    if (resto.len == 0) return null;
    if (h_do_dia and !com_prefixo and std.mem.eql(u8, resto, "h")) return null;
    for (unidades) |u| if (std.mem.eql(u8, resto, u.s)) {
        const ms = n * u.ms;
        if (ms <= 0 or ms > max_adiante_ms) return null;
        return ms;
    };
    return null;
}

/// Uma hora lida: [hora, minuto] em 24 h, e se veio com am/pm.
const Hora = struct { hm: [2]i64, ampm: bool };

/// "18:30", "9", "9am", "6:30pm", "18h30", "18h", "12am" (meia-noite).
fn lerHora(s0: []const u8) ?Hora {
    var s = s0;
    var meio: ?bool = null; // true = pm
    for ([_]struct { []const u8, bool }{ .{ "a.m.", false }, .{ "p.m.", true }, .{ "a.m", false }, .{ "p.m", true }, .{ "am", false }, .{ "pm", true } }) |x| {
        if (std.mem.endsWith(u8, s, x[0])) {
            s = s[0 .. s.len - x[0].len];
            meio = x[1];
            break;
        }
    }
    // "18h30", "18:30" e "18h" (o texto inteiro "18h" só chega aqui com `h_do_dia`; ver
    // lerDuracao). "18:" não.
    const sep = std.mem.indexOfAny(u8, s, ":h");
    const hs = if (sep) |k| s[0..k] else s;
    const ms_txt = if (sep) |k| s[k + 1 ..] else "";
    if (sep != null and ms_txt.len == 0 and s[sep.?] != 'h') return null;
    if (hs.len == 0 or hs.len > 2 or ms_txt.len > 2 or (ms_txt.len != 0 and ms_txt.len != 2)) return null;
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
    return .{ .hm = .{ h, m }, .ampm = meio != null };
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
    /// O Discord pediu uma verificação (captcha) e ela não foi feita: nada saiu.
    captcha,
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
    /// O nonce do último envio. Fica depois de a espera acabar (atrasada) ou da recusa:
    /// a confirmação que chega tarde ainda tira a mensagem da lista (nada de enviar duas
    /// vezes). Só um envio novo troca.
    nonce: u64 = 0,
    enviando_desde_ms: i64 = 0,
    /// O Discord pediu um captcha nesse envio: espera a pessoa resolver (ou desistir), sem
    /// o prazo de `espera_envio_ms` (resolvido, o mesmo pedido sai de novo).
    captcha: bool = false,
    /// Modo lento ou limite do Discord: espera até aqui (ms) para sair, sem contar como
    /// atraso.
    nao_antes_ms: i64 = 0,

    /// A hora de verdade de sair: a marcada, ou o fim da espera do modo lento.
    pub fn sai(it: *const Item) i64 {
        return @max(it.due_ms, it.nao_antes_ms);
    }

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

pub const Bloqueio = enum { nenhum, outro_app, sem_trava };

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
    /// Este app não manda nada da lista (a trava dela é de outro larperCord aberto, ou não
    /// deu para travar): só mostra.
    bloqueio: Bloqueio = .nenhum,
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

    pub const Mudanca = enum { feito, nao_existe, enviando };

    /// "Cancelar envio": a que está saindo não (o Discord pode estar com ela).
    pub fn cancelar(l: *Lista, gpa: std.mem.Allocator, id: u32) Mudanca {
        const it = l.find(id) orelse return .nao_existe;
        if (it.estado == .enviando) return .enviando;
        _ = l.remove(gpa, id);
        return .feito;
    }

    /// Dá para editar, reagendar ou mandar agora? (a que está saindo, não).
    pub fn mudavel(l: *const Lista, id: u32) Mudanca {
        const it = l.find(id) orelse return .nao_existe;
        return if (it.estado == .enviando) .enviando else .feito;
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
        it.captcha = false;
        it.nao_antes_ms = 0;
        // O nonce fica: a confirmação do envio de antes, se chegar, ainda a tira da lista.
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

    /// O app vai mandar (com este nonce): espera a confirmação. Quem chama grava o arquivo
    /// antes de pedir à rede (com `attempted`: o app que fecha no meio pergunta ao abrir).
    pub fn marcarEnviando(l: *Lista, id: u32, nonce: u64, now_ms: i64) void {
        const it = l.find(id) orelse return;
        it.estado = .enviando;
        it.nonce = nonce;
        it.enviando_desde_ms = now_ms;
        it.tentou = true;
        it.captcha = false;
        it.nao_antes_ms = 0;
    }

    /// Modo lento ou limite do Discord antes de mandar (o portão da caixa): espera até
    /// `ate_ms` sem contar como atraso.
    pub fn esperar(l: *Lista, id: u32, ate_ms: i64) void {
        const it = l.find(id) orelse return;
        it.nao_antes_ms = ate_ms;
        l.sort();
    }

    /// Nem saiu (o portão da caixa, o limite de caracteres): o motivo fica.
    pub fn recusar(l: *Lista, id: u32, erro: Erro) void {
        const it = l.find(id) orelse return;
        it.estado = .falhou;
        it.erro = erro;
        it.http = 0;
        it.tentou = false;
    }

    /// A do envio `nonce`: a que está saindo, e também a que a espera já deu por atrasada,
    /// a recusada e a reagendada depois dele (o nonce fica até um envio novo).
    pub fn porNonce(l: *const Lista, nonce: u64) ?*Item {
        if (nonce == 0) return null;
        for (l.items.items) |*it| if (it.nonce == nonce) return it;
        return null;
    }

    /// O Discord confirmou o envio `nonce` (a resposta 2xx do POST ou o MESSAGE_CREATE com
    /// ele): sai da lista, mesmo que a espera já a tenha dado por atrasada. O número dela
    /// (null = não era daqui, ou já tinha saído).
    pub fn confirmar(l: *Lista, gpa: std.mem.Allocator, nonce: u64) ?u32 {
        const it = l.porNonce(nonce) orelse return null;
        const id = it.id;
        _ = l.remove(gpa, id);
        return id;
    }

    /// A resposta ruim do envio (net/discord.zig `send_failed`).
    pub const Falha = struct {
        /// O HTTP (0 = sem resposta, ou nem pediu).
        status: u16 = 0,
        code: u32 = 0,
        /// O POST chegou a sair (sem resposta, pode ter ido); false: nem foi pedido.
        saiu: bool = false,
        captcha: CaptchaFase = .nao,
        /// O Discord disse quanto esperar (429).
        retry_ms: u32 = 0,
    };

    pub const CaptchaFase = enum(u2) {
        nao,
        /// O Discord pediu um captcha: o pedido fica guardado até a pessoa resolver.
        pediu,
        /// A pessoa desistiu (ou não deu para abrir): nada saiu.
        desistiu,
    };

    pub const Resultado = enum {
        /// Fica com o motivo (a pessoa escolhe).
        falhou,
        /// Modo lento ou limite: volta a esperar e sai sozinha depois.
        espera,
        /// Esperando o captcha, ou a atrasada que agora se sabe que não saiu: nada a avisar.
        quieto,
    };

    /// O Discord recusou (ou não respondeu) o envio `nonce`. O captcha pedido não é uma
    /// recusa: a mensagem continua saindo até ele ser resolvido ou largado. O modo lento e
    /// o limite do Discord (429) voltam a esperar o tempo que ele disse. O resto fica com o
    /// motivo; sem resposta (`rede`), "pode ter ido" só se o POST saiu. A resposta de um
    /// envio que a espera já deu por atrasado só tira o "pode ter ido" quando nada saiu.
    /// null: não era daqui (ou não muda nada).
    pub fn falhar(l: *Lista, nonce: u64, f: Falha, now_ms: i64) ?struct { it: *Item, r: Resultado } {
        const it = l.porNonce(nonce) orelse return null;
        const erro: Erro = if (f.captcha == .desistiu) .captcha else erroDoHttp(f.status, f.code);
        const nada_saiu = f.captcha == .desistiu or erro != .rede or !f.saiu;
        switch (it.estado) {
            .enviando => {},
            .atrasada => {
                // O captcha pedido ainda pode sair (resolvido, a confirmação a tira da lista).
                if (!it.tentou or f.captcha == .pediu or !nada_saiu) return null;
                it.tentou = false;
                return .{ .it = it, .r = .quieto };
            },
            .agendada, .falhou => return null,
        }
        if (f.captcha == .pediu) {
            it.captcha = true;
            return .{ .it = it, .r = .quieto };
        }
        it.captcha = false;
        if (erro == .modo_lento) {
            it.estado = .agendada;
            it.erro = .nenhum;
            it.http = 0;
            it.tentou = false;
            it.nao_antes_ms = now_ms + @max(@as(i64, f.retry_ms), espera_minima_ms);
            l.sort();
            return .{ .it = l.porNonce(nonce).?, .r = .espera };
        }
        it.estado = .falhou;
        it.erro = erro;
        it.http = f.status;
        it.tentou = !nada_saiu;
        return .{ .it = it, .r = .falhou };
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

    /// "Enviar depois" foi ligado de novo (Configurações → Recursos): a hora que passou com
    /// ele desligado não sai calada, pergunta (como a do app fechado). Quantas mudaram.
    pub fn religou(l: *Lista, now_ms: i64) usize {
        var n: usize = 0;
        for (l.items.items) |*it| {
            if (it.estado != .agendada or it.caixa or it.sai() > now_ms) continue;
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
    /// ela voltar, se passar da folga). Conectado: sai a que venceu há até `folga_ms` (o
    /// tempo de verdade sem conexão, ou com o laço parado, que passou da hora; uma
    /// reconexão rápida não atrasa nada) e a "quando conectar" desta sessão; a que venceu
    /// há mais que isso e a "quando conectar" de outra sessão ficam atrasadas; a que está
    /// saindo há mais de `espera_envio_ms` também (pode ter ido), menos a que espera um
    /// captcha. A que espera o modo lento conta a partir do fim da espera. Os números das
    /// que saem vão para `out` (as que não couberem, na próxima volta).
    pub fn passo(l: *Lista, now_ms: i64, conectado: bool, out: []u32) Passo {
        var p: Passo = .{};
        if (!conectado) return p;
        for (l.items.items) |*it| switch (it.estado) {
            .agendada => {
                if (it.nao_antes_ms > now_ms) continue;
                const sai = if (it.caixa)
                    it.sessao
                else if (it.sai() > now_ms)
                    continue
                else
                    now_ms - it.sai() <= folga_ms;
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
            // O nonce fica: a confirmação que chegar depois ainda a tira da lista.
            .enviando => if (!it.captcha and now_ms - it.enviando_desde_ms > espera_envio_ms) {
                it.estado = .atrasada;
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
                .agendada => if (it.caixa) it.nao_antes_ms else it.sai(),
                .enviando => if (it.captcha) continue else it.enviando_desde_ms + espera_envio_ms + 1,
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
            if (it.estado == .agendada and !it.caixa and (c.proxima_ms == 0 or it.sai() < c.proxima_ms)) c.proxima_ms = it.sai();
        }
        return c;
    }

    fn sort(l: *Lista) void {
        std.sort.insertion(Item, l.items.items, {}, before);
    }

    fn before(_: void, a: Item, b: Item) bool {
        return if (a.sai() != b.sai()) a.sai() < b.sai() else a.id < b.id;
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
    try tt.expectEqual(@as(?i64, now + 30 * 60_000), lerHorario("30m", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, now + 2 * 3_600_000), lerHorario(" 2h ", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, now + 45 * 60_000), lerHorario("em 45 min", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, now + 3 * 3_600_000), lerHorario("in 3 hours", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, now + 2 * 3_600_000), lerHorario("через 2 часа", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, now + 30 * 60_000), lerHorario("30分", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, now + 86_400_000), lerHorario("+1d", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, null), lerHorario("0m", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, null), lerHorario("400 dias", now, z, .{ .dia_primeiro = true }));
    // Hora do dia: hoje se ainda vem, senão amanhã.
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 30)), lerHorario("18:30", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 30)), lerHorario("18h30", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("9", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("9am", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 30)), lerHorario("6:30 PM", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 0, 0)), lerHorario("12am", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 15, 0)), lerHorario("3 p.m.", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 14, 0)), lerHorario("14:00", now, z, .{ .dia_primeiro = true }));
    // Dia e hora, em qualquer ordem e com "às"/"at".
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("amanhã às 9:00", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 21, 15)), lerHorario("9:15pm tomorrow", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("завтра", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 8, 0)), lerHorario("明日 8:00", now, z, .{ .dia_primeiro = false }));
    // "hoje" com uma hora que já passou: passado (quem chama avisa).
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 10, 0)), lerHorario("hoje 10:00", now, z, .{ .dia_primeiro = true }));
    // Datas: o jeito do idioma, os pontos, o ano na frente, o ano que vem.
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 25, 14, 0)), lerHorario("25/12 14:00", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 25, 14, 0)), lerHorario("12/25 2pm", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2027, 4, 3, 9, 0)), lerHorario("03/04", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2027, 3, 4, 9, 0)), lerHorario("03/04", now, z, .{ .dia_primeiro = false }));
    // 25/12 com o idioma de mês na frente: 25 só pode ser o dia.
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 25, 9, 0)), lerHorario("25/12", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 1, 9, 0)), lerHorario("1.12.", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2027, 12, 25, 18, 0)), lerHorario("25.12.2027 18:00", now, z, .{ .dia_primeiro = false }));
    try tt.expectEqual(@as(?i64, local(z, 2027, 1, 2, 7, 5)), lerHorario("2027-01-02 07:05", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, local(z, 2027, 1, 2, 9, 0)), lerHorario("2/1/27", now, z, .{ .dia_primeiro = true }));
    // Sem ano e já passou neste: o do ano que vem.
    try tt.expectEqual(@as(?i64, local(z, 2027, 11, 17, 10, 0)), lerHorario("17/11 10:00", now, z, .{ .dia_primeiro = true }));
    // Com o ano, no passado: devolve (quem chama diz que já passou).
    try tt.expectEqual(@as(?i64, local(z, 2025, 1, 1, 9, 0)), lerHorario("01/01/2025", now, z, .{ .dia_primeiro = true }));
    // O que não é hora.
    for ([_][]const u8{ "", "   ", "amanhã depois", "25:00", "18:60", "13pm", "0am", "31/02", "2027-13-01", "18:3", "1/2/3/4", "abc", "pm", "hoje amanhã", "9 9", "25-12" }) |s| {
        if (lerHorario(s, now, z, .{ .dia_primeiro = true })) |v| {
            std.debug.print("'{s}' deveria falhar e deu {d}\n", .{ s, v });
            return error.TestUnexpectedResult;
        }
    }
    // "18h" sozinho é duração ("daqui a 18h"); com os minutos, hora do dia.
    try tt.expectEqual(@as(?i64, now + 18 * 3_600_000), lerHorario("18h", now, z, .{ .dia_primeiro = true }));
    try tt.expectEqual(@as(?i64, null), lerHorario("18h30m", now, z, .{ .dia_primeiro = true }));
}

test "agendadas: hora digitada no horário de verão" {
    // Sábado 7/3/2026 às 20:00 em Nova York: amanhã às 9:00 já é EDT (13:00 UTC).
    const now = local(newYork, 2026, 3, 7, 20, 0);
    try tt.expectEqual(@as(?i64, utcMs(2026, 3, 8, 13, 0)), lerHorario("tomorrow 9am", now, newYork, .{ .dia_primeiro = false }));
    // 2:30 do dia do pulo não existe: vira 3:30 EDT.
    try tt.expectEqual(@as(?i64, utcMs(2026, 3, 8, 7, 30)), lerHorario("3/8 2:30", now, newYork, .{ .dia_primeiro = false }));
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
    const a = try l.add(gpa, sample(base + 60_000, "oi"));
    var s2 = sample(base + 3_600_000, "depois");
    s2.channel = 11;
    const b = try l.add(gpa, s2);
    var out: [lote]u32 = undefined;
    try tt.expectEqual(@as(?i64, base + 60_000), l.nextWake(true));
    // Sem conexão: não acorda nem faz nada.
    try tt.expectEqual(@as(?i64, null), l.nextWake(false));
    try tt.expectEqual(@as(usize, 0), l.passo(base + 70_000, false, &out).enviar);
    // Antes da hora, nada.
    try tt.expectEqual(@as(usize, 0), l.passo(base + 59_999, true, &out).enviar);
    // Na hora (e um pouco depois, dentro da folga): sai.
    const p = l.passo(base + 61_000, true, &out);
    try tt.expectEqual(@as(usize, 1), p.enviar);
    try tt.expectEqual(@as(usize, 0), p.atrasaram);
    try tt.expectEqual(a, out[0]);
    l.marcarEnviando(a, 4242, base + 61_000);
    try tt.expect(l.find(a).?.tentou);
    // Saindo: não sai de novo; acorda no fim da espera.
    try tt.expectEqual(@as(usize, 0), l.passo(base + 62_000, true, &out).enviar);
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
    _ = l.passo(base + 3_600_000, true, &out);
    l.marcarEnviando(b, 99, base + 3_600_000);
    const fr = l.falhar(99, .{ .status = 403, .code = 50013, .saiu = true }, base + 3_600_100).?;
    try tt.expectEqual(Lista.Resultado.falhou, fr.r);
    const f = fr.it;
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
    const p = l.passo(base, true, &out);
    try tt.expectEqual(@as(usize, 0), p.enviar);
    try tt.expectEqual(@as(usize, 1), p.atrasaram);
    try tt.expectEqual(Estado.atrasada, l.find(a).?.estado);
    try tt.expect(l.find(a).?.decidir());
    try tt.expectEqual(@as(?i64, base + 30_000), l.nextWake(true));
    // A de daqui a 30 s sai na hora.
    try tt.expectEqual(@as(usize, 1), l.passo(base + 30_000, true, &out).enviar);
    try tt.expectEqual(b, out[0]);
    l.marcarEnviando(b, 7, base + 30_000);

    // A rede caiu antes da hora e só voltou depois da folga: atrasada também.
    const c = try l.add(gpa, sample(base + 600_000, "na queda"));
    _ = l.passo(base + 650_000, false, &out);
    try tt.expectEqual(Estado.agendada, l.find(c).?.estado);
    const q = l.passo(base + 600_000 + folga_ms + 1, true, &out);
    try tt.expectEqual(@as(usize, 0), q.enviar);
    try tt.expectEqual(Estado.atrasada, l.find(c).?.estado);
    // O envio de `b` ficou sem confirmação além da espera: atrasada, e pode ter ido.
    try tt.expectEqual(Estado.atrasada, l.find(b).?.estado);
    try tt.expect(l.find(b).?.tentou);

    // Com a conexão no ar o tempo todo, mas o laço parado (o computador dormiu): passou da
    // folga, pergunta.
    const e = try l.add(gpa, sample(base + 1_000_000, "dormiu"));
    _ = l.passo(base + 1_000_000 + folga_ms + 1, true, &out);
    try tt.expectEqual(Estado.atrasada, l.find(e).?.estado);

    // "Enviar agora" numa atrasada: sai na próxima volta conectada.
    try tt.expect(l.enviarAgora(a, base + 2_000_000));
    try tt.expectEqual(Estado.agendada, l.find(a).?.estado);
    try tt.expect(!l.find(a).?.tentou);
    try tt.expectEqual(@as(?i64, 0), l.nextWake(true));
    try tt.expectEqual(@as(usize, 0), l.passo(base + 2_000_000, false, &out).enviar);
    try tt.expectEqual(@as(usize, 1), l.passo(base + 2_000_001, true, &out).enviar);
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
    try tt.expectEqual(@as(usize, 0), l.passo(base + 5000, false, &out).enviar);
    try tt.expectEqual(@as(usize, 2), l.contagem(10).caixa);
    // Conectou: a desta sessão sai, mesmo depois da hora em que foi escrita.
    const p = l.passo(base + 300_000, true, &out);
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
    const p = l.passo(base + 10, true, &out);
    try tt.expectEqual(@as(usize, lote), p.enviar);
    // A que vence antes sai antes (a última inserida tem a hora mais cedo).
    try tt.expectEqual(ids[ids.len - 1], out[0]);
    for (out[0..p.enviar], 0..) |id, k| l.marcarEnviando(id, 100 + k, base + 10);
    try tt.expectEqual(@as(usize, 2), l.passo(base + 11, true, &out).enviar);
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
    _ = l.falhar(5, .{ .status = 404, .code = 10003, .saiu = true }, base);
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

test "agendadas: \"18h\" em português é a hora do dia, e o relógio de 12 horas" {
    // Terça, 17/11/2026, 14:32:10 em Brasília.
    const now = utcMs(2026, 11, 17, 17, 32) + 10_000;
    const z = brasilia;
    const pt: Jeito = .{ .h_do_dia = true };
    // "18h", "às 18h", "18 h": hoje às 18:00; "9h" já passou: amanhã.
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 0)), lerHorario("18h", now, z, pt));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 0)), lerHorario("às 18h", now, z, pt));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 18, 0)), lerHorario("18 h", now, z, pt));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("9h", now, z, pt));
    // "amanhã 9h" (recusado antes) e "25/12 18h".
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("amanhã 9h", now, z, pt));
    try tt.expectEqual(@as(?i64, local(z, 2026, 12, 25, 18, 0)), lerHorario("25/12 18h", now, z, pt));
    // "+18h", "em 18h" e "daqui a 18h": duração.
    try tt.expectEqual(@as(?i64, now + 18 * 3_600_000), lerHorario("+18h", now, z, pt));
    try tt.expectEqual(@as(?i64, now + 18 * 3_600_000), lerHorario("em 18h", now, z, pt));
    try tt.expectEqual(@as(?i64, now + 18 * 3_600_000), lerHorario("daqui a 18h", now, z, pt));
    // As outras unidades continuam duração ("2 horas", "30m").
    try tt.expectEqual(@as(?i64, now + 2 * 3_600_000), lerHorario("2 horas", now, z, pt));
    try tt.expectEqual(@as(?i64, now + 30 * 60_000), lerHorario("30m", now, z, pt));
    // Fora do português, "18h" sozinho continua sendo daqui a 18 horas; com o dia, a hora.
    try tt.expectEqual(@as(?i64, now + 18 * 3_600_000), lerHorario("18h", now, z, .{}));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("tomorrow 9h", now, z, .{}));
    for ([_][]const u8{ "24h", "18:", "h", "às", "18hh" }) |s| {
        if (lerHorario(s, now, z, pt)) |v| {
            std.debug.print("'{s}' deveria falhar e deu {d}\n", .{ s, v });
            return error.TestUnexpectedResult;
        }
    }
    // Relógio de 12 horas, sem am/pm: o próximo. Às 14:32, "9" é 21:00 de hoje (não 9:00 de
    // amanhã), "3" é 15:00, "2" é 2:00 de amanhã (14:00 já passou) e "12" é meia-noite.
    const h12: Jeito = .{ .dia_primeiro = false, .h12 = true };
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 21, 0)), lerHorario("9", now, z, h12));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 21, 30)), lerHorario("9:30", now, z, h12));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 17, 15, 0)), lerHorario("3", now, z, h12));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 2, 0)), lerHorario("2", now, z, h12));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 0, 0)), lerHorario("12", now, z, h12));
    // Com am/pm, o que foi escrito; "14:00" não é ambíguo; com o dia, a hora como está.
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("9am", now, z, h12));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 14, 0)), lerHorario("14:00", now, z, h12));
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("tomorrow 9", now, z, h12));
    // No relógio de 24 horas, "9" continua 9:00.
    try tt.expectEqual(@as(?i64, local(z, 2026, 11, 18, 9, 0)), lerHorario("9", now, z, .{}));
}

test "agendadas: a duração escrita fica exata (segundos e a hora que se repete)" {
    // Domingo 1º/11/2026 às 1:10:30 EDT em Nova York: às 2:00 EDT o relógio volta para 1:00.
    const now = utcMs(2026, 11, 1, 5, 10) + 30_000;
    var e: Escolha = .{};
    // "1h": 1:10:30 de novo, agora EST. O dia e o minuto davam o primeiro 1:10 (já passou).
    const ms = lerHorario("1h", now, newYork, .{}).?;
    try tt.expectEqual(now + 3_600_000, ms);
    e.poeExato(newYork, ms);
    try tt.expectEqual(now + 3_600_000, e.due(newYork));
    try tt.expect(horaValida(e.due(newYork), now));
    // "30m" com os segundos.
    e.poeExato(newYork, now + 30 * 60_000);
    try tt.expectEqual(now + 30 * 60_000, e.due(newYork));
    // Mexeu nos botões: vale o dia e o minuto.
    e.min += 5;
    try tt.expectEqual(lembretes.atLocal(newYork, e.dia, @divFloor(e.min, 60), @mod(e.min, 60)), e.due(newYork));
    // Voltou para o mesmo minuto: o exato de novo.
    e.min -= 5;
    try tt.expectEqual(now + 30 * 60_000, e.due(newYork));
    // Pelos botões (sem exato): o minuto cheio.
    e.poe(newYork, now + 30 * 60_000);
    try tt.expectEqual(utcMs(2026, 11, 1, 5, 40), e.due(newYork));
}

test "agendadas: uma reconexão rápida não atrasa nada" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    const a = try l.add(gpa, sample(base, "na reconexão"));
    var out: [lote]u32 = undefined;
    // A hora chegou com a conexão fora (um RESUMED de 3 s): nada sai sem conexão.
    try tt.expectEqual(@as(usize, 0), l.passo(base + 1000, false, &out).enviar);
    // Voltou 3 s depois: sai, não fica atrasada.
    const p = l.passo(base + 3000, true, &out);
    try tt.expectEqual(@as(usize, 1), p.enviar);
    try tt.expectEqual(@as(usize, 0), p.atrasaram);
    try tt.expectEqual(a, out[0]);
}

test "agendadas: a confirmação pelo POST e a que chega depois da espera" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    const a = try l.add(gpa, sample(base, "demorou"));
    var out: [lote]u32 = undefined;
    _ = l.passo(base, true, &out);
    l.marcarEnviando(a, 31, base);
    // A espera acabou sem a resposta (o pedido parado na fila da rede): atrasada, com o nonce.
    _ = l.passo(base + espera_envio_ms + 1, true, &out);
    try tt.expectEqual(Estado.atrasada, l.find(a).?.estado);
    try tt.expectEqual(@as(u64, 31), l.find(a).?.nonce);
    // O pedido saiu depois e o Discord respondeu 2xx: sai da lista (o "Enviar agora" não
    // duplica mais).
    try tt.expectEqual(@as(?u32, a), l.confirmar(gpa, 31));
    try tt.expect(l.find(a) == null);

    // Reagendada depois de atrasar, a confirmação de antes ainda a tira da lista.
    const b = try l.add(gpa, sample(base, "reagendada"));
    _ = l.passo(base, true, &out);
    l.marcarEnviando(b, 32, base);
    _ = l.passo(base + espera_envio_ms + 1, true, &out);
    try tt.expect(l.reagendar(b, base + 3_600_000));
    try tt.expectEqual(@as(?u32, b), l.confirmar(gpa, 32));

    // Recusada: o nonce fica, e uma confirmação atrasada (a recusa era de outra tentativa)
    // também tira.
    const c = try l.add(gpa, sample(base, "recusada"));
    _ = l.passo(base, true, &out);
    l.marcarEnviando(c, 33, base);
    _ = l.falhar(33, .{ .status = 500, .saiu = true }, base);
    try tt.expectEqual(Estado.falhou, l.find(c).?.estado);
    try tt.expectEqual(@as(?u32, c), l.confirmar(gpa, 33));
    // Um envio novo troca o nonce: a confirmação do de antes não acha mais.
    const e = try l.add(gpa, sample(base, "nova"));
    l.marcarEnviando(e, 34, base);
    _ = l.falhar(34, .{ .status = 500, .saiu = true }, base);
    try tt.expect(l.enviarAgora(e, base));
    l.marcarEnviando(e, 35, base);
    try tt.expectEqual(@as(?u32, null), l.confirmar(gpa, 34));
    try tt.expectEqual(@as(?u32, e), l.confirmar(gpa, 35));
}

test "agendadas: o captcha não é recusa" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    const a = try l.add(gpa, sample(base, "com captcha"));
    var out: [lote]u32 = undefined;
    _ = l.passo(base, true, &out);
    l.marcarEnviando(a, 40, base);
    // O 400 do captcha: continua saindo, sem motivo, sem aviso.
    const r = l.falhar(40, .{ .status = 400, .saiu = true, .captcha = .pediu }, base).?;
    try tt.expectEqual(Lista.Resultado.quieto, r.r);
    try tt.expectEqual(Estado.enviando, l.find(a).?.estado);
    try tt.expect(!l.find(a).?.decidir());
    // A pessoa demora para resolver: a espera de 2 min não vale (nada de "atrasada" e de
    // "Enviar agora" duplicando quando o captcha resolvido mandar).
    _ = l.passo(base + 10 * espera_envio_ms, true, &out);
    try tt.expectEqual(Estado.enviando, l.find(a).?.estado);
    try tt.expectEqual(@as(?i64, null), l.nextWake(true));
    // Resolveu: o mesmo pedido saiu (2xx), e a confirmação tira da lista.
    try tt.expectEqual(@as(?u32, a), l.confirmar(gpa, 40));

    // Desistiu do captcha: não saiu, e o motivo é o captcha (não "pode ter ido").
    const b = try l.add(gpa, sample(base, "desistiu"));
    _ = l.passo(base, true, &out);
    l.marcarEnviando(b, 41, base);
    _ = l.falhar(41, .{ .status = 400, .saiu = true, .captcha = .pediu }, base);
    const d = l.falhar(41, .{ .captcha = .desistiu }, base + 5000).?;
    try tt.expectEqual(Lista.Resultado.falhou, d.r);
    try tt.expectEqual(Estado.falhou, d.it.estado);
    try tt.expectEqual(Erro.captcha, d.it.erro);
    try tt.expect(!d.it.tentou);
    // Vai e volta no arquivo.
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    try l.write(gpa, &buf);
    var back: Lista = .{};
    defer back.deinit(gpa);
    try back.read(gpa, buf.items);
    try tt.expectEqual(Erro.captcha, back.find(b).?.erro);
}

test "agendadas: o modo lento e o limite do Discord esperam em vez de falhar" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    const a = try l.add(gpa, sample(base, "no modo lento"));
    var out: [lote]u32 = undefined;
    _ = l.passo(base, true, &out);
    l.marcarEnviando(a, 50, base);
    // 429 com o código do modo lento: volta a esperar os 30 s que o Discord disse.
    const r = l.falhar(50, .{ .status = 429, .code = 20016, .saiu = true, .retry_ms = 30_000 }, base + 100).?;
    try tt.expectEqual(Lista.Resultado.espera, r.r);
    const it = l.find(a).?;
    try tt.expectEqual(Estado.agendada, it.estado);
    try tt.expect(!it.decidir() and !it.tentou);
    try tt.expectEqual(@as(?i64, base + 30_100), l.nextWake(true));
    try tt.expectEqual(@as(usize, 0), l.passo(base + 30_000, true, &out).enviar);
    // Acabou a espera: sai (a hora marcada passou há mais que a folga, mas a espera não é
    // atraso).
    const p = l.passo(base + 30_100, true, &out);
    try tt.expectEqual(@as(usize, 1), p.enviar);
    try tt.expectEqual(@as(usize, 0), p.atrasaram);
    // Um 429 sem quanto esperar: pelo menos `espera_minima_ms`.
    l.marcarEnviando(a, 51, base + 30_100);
    _ = l.falhar(51, .{ .status = 429, .saiu = true }, base + 30_200);
    try tt.expectEqual(@as(?i64, base + 30_200 + espera_minima_ms), l.nextWake(true));
    // (A de cima sai da lista: o Discord aceitou.)
    try tt.expectEqual(@as(?u32, a), l.confirmar(gpa, 51));
    // O portão da caixa (o modo lento contado aqui): esperar até o fim dele.
    const b = try l.add(gpa, sample(base + 100_000, "portão"));
    l.esperar(b, base + 100_000 + 5 * folga_ms);
    try tt.expectEqual(@as(usize, 0), l.passo(base + 100_000 + folga_ms + 1, true, &out).atrasaram);
    try tt.expectEqual(Estado.agendada, l.find(b).?.estado);
    // A espera com a conexão caída por muito tempo depois dela: aí sim, atrasada.
    _ = l.passo(base + 100_000 + 5 * folga_ms + folga_ms + 1, true, &out);
    try tt.expectEqual(Estado.atrasada, l.find(b).?.estado);
}

test "agendadas: sem resposta só é \"pode ter ido\" quando o POST saiu" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const base: i64 = 1_800_000_000_000;
    const a = try l.add(gpa, sample(base, "na fila"));
    const b = try l.add(gpa, sample(base + 1, "saiu"));
    var out: [lote]u32 = undefined;
    _ = l.passo(base + 1, true, &out);
    l.marcarEnviando(a, 60, base);
    l.marcarEnviando(b, 61, base);
    // O pedido nem saiu (largado na fila, a conta saiu): não saiu, e o cartão diz isso.
    const ra = l.falhar(60, .{ .saiu = false }, base + 10).?;
    try tt.expectEqual(Erro.rede, ra.it.erro);
    try tt.expect(!ra.it.tentou);
    // Saiu e a resposta não veio: pode ter ido.
    const rb = l.falhar(61, .{ .saiu = true }, base + 10).?;
    try tt.expect(rb.it.tentou);
    // Atrasada pela espera ("pode ter ido") e a resposta chega dizendo que nada saiu.
    const c = try l.add(gpa, sample(base, "atrasou"));
    _ = l.passo(base, true, &out);
    l.marcarEnviando(c, 62, base);
    _ = l.passo(base + espera_envio_ms + 1, true, &out);
    try tt.expect(l.find(c).?.tentou);
    try tt.expectEqual(@as(?Lista.Resultado, .quieto), if (l.falhar(62, .{ .status = 403, .code = 50013, .saiu = true }, base)) |x| x.r else null);
    try tt.expect(!l.find(c).?.tentou);
    try tt.expectEqual(Estado.atrasada, l.find(c).?.estado);
}

test "agendadas: ligado de novo, a hora que passou desligado pergunta" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const a = try l.add(gpa, sample(1000, "passou"));
    const b = try l.add(gpa, sample(9000, "ainda vem"));
    var s3 = sample(500, "quando conectar");
    s3.caixa = true;
    s3.sessao = true;
    const c = try l.add(gpa, s3);
    try tt.expectEqual(@as(usize, 1), l.religou(5000));
    try tt.expectEqual(Estado.atrasada, l.find(a).?.estado);
    try tt.expectEqual(Estado.agendada, l.find(b).?.estado);
    try tt.expectEqual(Estado.agendada, l.find(c).?.estado);
}

test "agendadas: cancelar e editar enquanto sai" {
    const gpa = tt.allocator;
    var l: Lista = .{};
    defer l.deinit(gpa);
    const a = try l.add(gpa, sample(1000, "saindo"));
    try tt.expectEqual(Lista.Mudanca.feito, l.mudavel(a));
    l.marcarEnviando(a, 1, 1000);
    try tt.expectEqual(Lista.Mudanca.enviando, l.cancelar(gpa, a));
    try tt.expectEqual(Lista.Mudanca.enviando, l.mudavel(a));
    try tt.expect(l.find(a) != null);
    try tt.expectEqual(Lista.Mudanca.nao_existe, l.cancelar(gpa, 999));
    _ = l.falhar(1, .{ .status = 403, .saiu = true }, 1000);
    try tt.expectEqual(Lista.Mudanca.feito, l.cancelar(gpa, a));
    try tt.expect(l.find(a) == null);
}
