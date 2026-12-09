//! Enquetes: o que a mensagem traz (pergunta, opções, prazo, votos) e como os
//! votos mudam com MESSAGE_POLL_VOTE_ADD/REMOVE. A enquete fica à parte da
//! mensagem, por ID (como as reações do histórico), e só existe para quem tem.
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;

/// O Discord aceita até 10 opções.
pub const max_answers = 10;
/// Enquetes guardadas de uma vez: passando disso, a de ID mais antigo sai.
pub const max_kept = 256;

const ev_alloc = std.heap.c_allocator;

pub const Answer = struct {
    /// `answer_id` do Discord (começa em 1, mas não dá para contar com isso).
    id: u32 = 0,
    /// Fatia de `Poll.text_buf`.
    text: []const u8 = "",
    /// Emoji da opção (`len` 0 = nenhum).
    emoji: types.Reaction = .{},
    count: u32 = 0,
    /// Votamos nesta.
    me: bool = false,
};

pub const Poll = struct {
    question: []const u8 = "",
    answers: [max_answers]Answer = @splat(.{}),
    n: u8 = 0,
    /// Quando acaba (s desde 1970; 0 = sem prazo).
    expiry: i64 = 0,
    multi: bool = false,
    /// Os votos vieram. Sem `results`, o Discord diz que são desconhecidos (não zero).
    known: bool = false,
    /// A contagem final já foi feita (depois do fim).
    finalized: bool = false,
    /// Todos os textos numa alocação só (ev_alloc).
    text_buf: []u8 = &.{},

    pub fn slice(p: *const Poll) []const Answer {
        return p.answers[0..p.n];
    }

    pub fn find(p: *Poll, answer: u32) ?*Answer {
        for (p.answers[0..p.n]) |*a| if (a.id == answer) return a;
        return null;
    }

    /// Soma dos votos de todas as opções (numa de várias escolhas, uma
    /// pessoa conta uma vez em cada opção que marcou).
    pub fn total(p: *const Poll) u32 {
        var t: u32 = 0;
        for (p.slice()) |a| t +|= a.count;
        return t;
    }

    pub fn voted(p: *const Poll) bool {
        for (p.slice()) |a| if (a.me) return true;
        return false;
    }

    pub fn ended(p: *const Poll, now_s: i64) bool {
        return p.finalized or (p.expiry != 0 and now_s >= p.expiry);
    }

    /// Um voto chegou (ou saiu). O nosso volta do servidor também: o que já
    /// está marcado não conta duas vezes.
    pub fn vote(p: *Poll, answer: u32, add: bool, mine: bool) void {
        const a = p.find(answer) orelse return;
        if (mine and a.me == add) return;
        if (mine) a.me = add;
        if (!p.known) return;
        if (add) a.count +|= 1 else a.count -|= 1;
    }

    /// Copia a pergunta e as opções para um buffer só (os textos da enquete
    /// passam a apontar para ele). `texts.len` é o número de opções.
    pub fn setTexts(p: *Poll, question: []const u8, texts: []const []const u8) !void {
        var len = question.len;
        for (texts) |t| len += t.len;
        const buf = try ev_alloc.alloc(u8, len);
        @memcpy(buf[0..question.len], question);
        p.question = buf[0..question.len];
        var at = question.len;
        for (texts, 0..) |t, i| {
            @memcpy(buf[at .. at + t.len], t);
            p.answers[i].text = buf[at .. at + t.len];
            at += t.len;
        }
        p.text_buf = buf;
    }
};

pub fn create() !*Poll {
    const p = try ev_alloc.create(Poll);
    p.* = .{};
    return p;
}

pub fn destroy(p: *Poll) void {
    if (p.text_buf.len > 0) ev_alloc.free(p.text_buf);
    ev_alloc.destroy(p);
}

// --- Criar uma enquete --------------------------------------------------------

/// Limites do Discord para criar: a pergunta até 300 caracteres, cada opção até 55.
pub const max_question = 300;
pub const max_answer = 55;

/// Quanto tempo ela fica aberta, em horas (as escolhas do cliente oficial: 1 h, 4 h,
/// 8 h, 24 h, 3 dias, 1 semana e 2 semanas). O Discord aceita até 32 dias.
pub const durations = [_]u16{ 1, 4, 8, 24, 72, 168, 336 };
pub const default_duration: usize = 3;

/// Uma enquete para mandar, com os textos numa alocação só (`buf`, do alocador de
/// `dupeDraft`). Vai da interface para a rede e quem manda libera (`freeDraft`).
pub const Draft = struct {
    question: []const u8,
    answers: [max_answers][]const u8 = @splat(""),
    /// O emoji de cada resposta (`len` 0 = sem), na mesma ordem.
    emojis: [max_answers]types.Reaction = @splat(.{}),
    n: u8 = 0,
    hours: u16,
    multi: bool = false,
    buf: []u8 = &.{},

    pub fn slice(dr: *const Draft) []const []const u8 {
        return dr.answers[0..dr.n];
    }
};

/// O que impede de mandar o que foi escrito no formulário (`ok`: dá).
pub const Problem = enum { ok, no_question, long_question, no_answers, long_answer, too_many };

/// Confere o formulário: pergunta e opções sem os espaços das pontas; opção vazia é
/// ignorada (o formulário tem campos sobrando). Conta caracteres, não bytes.
pub fn check(question: []const u8, answers: []const []const u8) Problem {
    const q = std.mem.trim(u8, question, " \t\r\n");
    if (q.len == 0) return .no_question;
    if (chars(q) > max_question) return .long_question;
    var n: usize = 0;
    for (answers) |a| {
        const t = std.mem.trim(u8, a, " \t\r\n");
        if (t.len == 0) continue;
        if (chars(t) > max_answer) return .long_answer;
        n += 1;
    }
    if (n == 0) return .no_answers;
    if (n > max_answers) return .too_many;
    return .ok;
}

/// Caracteres (pontos de código) de um texto UTF-8; inválido conta byte a byte.
pub fn chars(t: []const u8) usize {
    return std.unicode.utf8CountCodepoints(t) catch t.len;
}

/// Copia o formulário já conferido (`check` deu `ok`) para uma enquete a mandar: só
/// as opções não vazias, na ordem, sem os espaços das pontas. `hours` vira o prazo
/// válido mais perto (1 h a 32 dias).
pub fn dupeDraft(a: std.mem.Allocator, question: []const u8, answers: []const []const u8, hours: u16, multi: bool) !*Draft {
    return dupeDraftEmojis(a, question, answers, &.{}, hours, multi);
}

/// O mesmo, com o emoji de cada campo (`emojis[i]` é o do campo `i`; o da resposta vazia
/// sai junto com ela).
pub fn dupeDraftEmojis(a: std.mem.Allocator, question: []const u8, answers: []const []const u8, emojis: []const types.Reaction, hours: u16, multi: bool) !*Draft {
    const q = std.mem.trim(u8, question, " \t\r\n");
    var len = q.len;
    for (answers) |t| len += std.mem.trim(u8, t, " \t\r\n").len;
    const buf = try a.alloc(u8, len);
    errdefer a.free(buf);
    const dr = try a.create(Draft);
    dr.* = .{ .question = "", .hours = std.math.clamp(hours, 1, 32 * 24), .multi = multi, .buf = buf };
    @memcpy(buf[0..q.len], q);
    dr.question = buf[0..q.len];
    var at = q.len;
    for (answers, 0..) |raw, i| {
        const t = std.mem.trim(u8, raw, " \t\r\n");
        if (t.len == 0 or dr.n == max_answers) continue;
        @memcpy(buf[at..][0..t.len], t);
        dr.answers[dr.n] = buf[at..][0..t.len];
        if (i < emojis.len) dr.emojis[dr.n] = emojis[i];
        dr.n += 1;
        at += t.len;
    }
    return dr;
}

pub fn freeDraft(a: std.mem.Allocator, dr: *Draft) void {
    if (dr.buf.len > 0) a.free(dr.buf);
    a.destroy(dr);
}

/// A enquete como ela volta do Discord logo depois de criada: sem votos, opções de 1
/// a n, acabando daqui a `hours`. A demonstração usa (net/fake_gateway.zig).
pub fn fromDraft(dr: *const Draft, now_s: i64) !*Poll {
    const p = try create();
    errdefer destroy(p);
    for (dr.slice(), 0..) |_, i| p.answers[i] = .{ .id = @intCast(i + 1), .emoji = dr.emojis[i] };
    p.n = dr.n;
    p.multi = dr.multi;
    p.known = true;
    p.expiry = now_s + @as(i64, dr.hours) * 3600;
    try p.setTexts(dr.question, dr.slice());
    return p;
}

/// Uma cópia que não divide nada com `p` (os textos vão para um buffer novo).
pub fn clone(p: *const Poll) !*Poll {
    const q = try create();
    errdefer destroy(q);
    q.* = p.*;
    q.text_buf = &.{};
    var texts: [max_answers][]const u8 = undefined;
    for (p.slice(), 0..) |a, i| texts[i] = a.text;
    try q.setTexts(p.question, texts[0..p.n]);
    return q;
}

/// As enquetes conhecidas, por mensagem.
pub const Map = struct {
    items: std.AutoHashMapUnmanaged(Id, *Poll) = .empty,

    pub fn get(m: *const Map, id: Id) ?*Poll {
        return m.items.get(id);
    }

    /// Guarda (ou troca pela versão nova) a enquete da mensagem `id`.
    pub fn put(m: *Map, gpa: std.mem.Allocator, id: Id, p: *Poll) !void {
        if (m.items.getPtr(id)) |old| {
            // Sem `results` os votos são desconhecidos, não zero: os que já
            // tínhamos continuam valendo.
            if (!p.known and old.*.known) {
                for (p.answers[0..p.n]) |*a| if (old.*.find(a.id)) |o| {
                    a.count = o.count;
                    a.me = o.me;
                };
                p.known = true;
            }
            destroy(old.*);
            old.* = p;
            return;
        }
        if (m.items.count() >= max_kept) {
            var oldest: Id = std.math.maxInt(Id);
            var it = m.items.keyIterator();
            while (it.next()) |k| oldest = @min(oldest, k.*);
            m.remove(gpa, oldest);
        }
        m.items.put(gpa, id, p) catch |err| {
            destroy(p);
            return err;
        };
    }

    pub fn remove(m: *Map, gpa: std.mem.Allocator, id: Id) void {
        _ = gpa;
        if (m.items.fetchRemove(id)) |kv| destroy(kv.value);
    }

    pub fn deinit(m: *Map, gpa: std.mem.Allocator) void {
        var it = m.items.valueIterator();
        while (it.next()) |p| destroy(p.*);
        m.items.deinit(gpa);
    }
};

fn testPoll(known: bool) !*Poll {
    const p = try create();
    p.n = 3;
    for (p.answers[0..3], 0..) |*a, i| a.id = @intCast(i + 1);
    p.answers[0].count = 2;
    p.answers[1].count = 1;
    p.known = known;
    try p.setTexts("pizza ou lasanha?", &.{ "pizza", "lasanha", "os dois" });
    return p;
}

test "enquete: textos num buffer só" {
    const p = try testPoll(true);
    defer destroy(p);
    try std.testing.expectEqualStrings("pizza ou lasanha?", p.question);
    try std.testing.expectEqualStrings("lasanha", p.answers[1].text);
    try std.testing.expectEqualStrings("os dois", p.answers[2].text);
    try std.testing.expectEqual(@as(u32, 3), p.total());
}

test "enquete: votos dos outros e o nosso eco" {
    const p = try testPoll(true);
    defer destroy(p);
    p.vote(3, true, false);
    try std.testing.expectEqual(@as(u32, 1), p.answers[2].count);
    // O nosso voto volta do servidor duas vezes (outro aparelho, RESUME): conta uma.
    p.vote(2, true, true);
    p.vote(2, true, true);
    try std.testing.expectEqual(@as(u32, 2), p.answers[1].count);
    try std.testing.expect(p.answers[1].me and p.voted());
    p.vote(2, false, true);
    p.vote(2, false, true);
    try std.testing.expectEqual(@as(u32, 1), p.answers[1].count);
    try std.testing.expect(!p.voted());
    // Nunca abaixo de zero, e opção que não existe é ignorada.
    p.vote(3, false, false);
    p.vote(3, false, false);
    p.vote(99, true, false);
    try std.testing.expectEqual(@as(u32, 0), p.answers[2].count);
}

test "enquete: votos desconhecidos só marcam o nosso" {
    const p = try testPoll(false);
    defer destroy(p);
    p.vote(1, true, true);
    p.vote(1, true, false);
    try std.testing.expectEqual(@as(u32, 2), p.answers[0].count);
    try std.testing.expect(p.answers[0].me);
}

test "enquete: fim pelo prazo ou pela contagem final" {
    const p = try testPoll(true);
    defer destroy(p);
    try std.testing.expect(!p.ended(100));
    p.expiry = 50;
    try std.testing.expect(p.ended(50) and !p.ended(49));
    p.expiry = 0;
    p.finalized = true;
    try std.testing.expect(p.ended(0));
}

test "enquete: o mapa troca a versão e esquece a mais antiga" {
    const gpa = std.testing.allocator;
    var m: Map = .{};
    defer m.deinit(gpa);
    try m.put(gpa, 10, try testPoll(false));
    try std.testing.expect(!m.get(10).?.known);
    const voted = try testPoll(true);
    voted.answers[1].me = true;
    try m.put(gpa, 10, voted);
    // Atualização sem `results`: fica com os votos que já tinha.
    try m.put(gpa, 10, try testPoll(false));
    const kept = m.get(10).?;
    try std.testing.expect(kept.known and kept.answers[1].me);
    try std.testing.expectEqual(@as(u32, 2), kept.answers[0].count);
    var id: Id = 100;
    while (m.items.count() < max_kept) : (id += 1) try m.put(gpa, id, try testPoll(true));
    try m.put(gpa, 5000, try testPoll(true));
    try std.testing.expect(m.get(10) == null and m.get(5000) != null);
    m.remove(gpa, 5000);
    try std.testing.expect(m.get(5000) == null);
}

fn repeat(comptime s: []const u8, comptime n: usize) []const u8 {
    const out = comptime blk: {
        var t: []const u8 = "";
        for (0..n) |_| t = t ++ s;
        break :blk t;
    };
    return out;
}

test "criar enquete: o formulário conferido e copiado" {
    try std.testing.expectEqual(Problem.no_question, check("   ", &.{"a"}));
    try std.testing.expectEqual(Problem.no_answers, check("pizza?", &.{ "", "  " }));
    try std.testing.expectEqual(Problem.ok, check("pizza?", &.{ "", " sim " }));
    // 55 caracteres (não bytes): "ã" são dois bytes e conta um.
    const a55 = repeat("ã", 55);
    const a56 = repeat("ã", 56);
    try std.testing.expectEqual(Problem.ok, check("q", &.{a55}));
    try std.testing.expectEqual(Problem.long_answer, check("q", &.{a56}));
    try std.testing.expectEqual(Problem.long_question, check(repeat("x", 301), &.{"a"}));
    try std.testing.expectEqual(Problem.ok, check(repeat("x", 300), &.{"a"}));
    const eleven: [11][]const u8 = @splat("a");
    try std.testing.expectEqual(Problem.too_many, check("q", &eleven));

    const gpa = std.testing.allocator;
    const dr = try dupeDraft(gpa, "  qual sabor? ", &.{ " calabresa", "", "marguerita ", " " }, 24, true);
    defer freeDraft(gpa, dr);
    try std.testing.expectEqualStrings("qual sabor?", dr.question);
    try std.testing.expectEqual(@as(u8, 2), dr.n);
    try std.testing.expectEqualStrings("calabresa", dr.slice()[0]);
    try std.testing.expectEqualStrings("marguerita", dr.slice()[1]);
    try std.testing.expect(dr.multi and dr.hours == 24);
    // O emoji vai com a sua resposta (o do campo vazio some com ele).
    const fogo = types.Reaction.init("🔥");
    const comem = try dupeDraftEmojis(gpa, "q", &.{ "a", "", "b" }, &.{ .{}, types.Reaction.init("🍕"), fogo }, 24, false);
    defer freeDraft(gpa, comem);
    try std.testing.expectEqual(@as(u8, 2), comem.n);
    try std.testing.expectEqual(@as(u8, 0), comem.emojis[0].len);
    try std.testing.expectEqualStrings("🔥", comem.emojis[1].text());
    // Prazo fora do que o Discord aceita vira o mais perto.
    const longo = try dupeDraft(gpa, "q", &.{"a"}, 9999, false);
    defer freeDraft(gpa, longo);
    try std.testing.expectEqual(@as(u16, 768), longo.hours);
    for (durations) |h| try std.testing.expect(h >= 1 and h <= 768);

    // Como volta do Discord: sem votos, opções de 1 a n, o prazo contado de agora.
    const p = try fromDraft(dr, 1000);
    defer destroy(p);
    try std.testing.expectEqualStrings("qual sabor?", p.question);
    try std.testing.expectEqual(@as(u8, 2), p.n);
    try std.testing.expectEqual(@as(u32, 2), p.answers[1].id);
    try std.testing.expectEqualStrings("marguerita", p.answers[1].text);
    try std.testing.expect(p.known and p.multi and p.total() == 0 and !p.ended(1000));
    try std.testing.expectEqual(@as(i64, 1000 + 24 * 3600), p.expiry);
    const q = try clone(p);
    defer destroy(q);
    try std.testing.expect(q.text_buf.ptr != p.text_buf.ptr);
    try std.testing.expectEqualStrings("calabresa", q.answers[0].text);
}
