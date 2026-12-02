//! Mensagem maior que o limite da conta: em vez de só recusar, a caixa oferece
//! "Enviar em N mensagens" (ui/comp_messages.zig) e o app manda os pedaços em ordem
//! (app_dividir.zig). Aqui fica a conta, sem janela nem rede.
//!
//! O corte procura, do maior para o menor: o fim de um parágrafo, o fim de uma linha,
//! o fim de uma frase e o espaço entre palavras, sempre fora de bloco de código e de
//! `código` na linha. Um pedaço muito curto (menos de um terço do que cabe) pula para o
//! próximo tipo de corte, para não sobrar mensagem de três palavras. Sem corte fora do
//! código (um bloco enorme), o bloco é fechado no fim do pedaço e reaberto no próximo,
//! com a mesma linguagem; sem espaço nenhum, corta no caractere. Negrito, sublinhado,
//! riscado e spoiler abertos no corte fecham no fim do pedaço e reabrem no próximo.
//!
//! O Discord conta caracteres (pontos de código), não bytes: 2000, ou 4000 com o Nitro.
const std = @import("std");

/// O limite do Discord para uma mensagem: 4000 com o Nitro (e o Nitro Classic de
/// antes), 2000 sem ele ou com o Nitro Basic.
pub fn limitFor(premium: u8) usize {
    return if (premium == 1 or premium == 2) 4000 else 2000;
}

/// Quantos caracteres (pontos de código) o Discord conta em `text`.
pub fn countChars(text: []const u8) usize {
    var n: usize = 0;
    for (text) |ch| {
        if (ch & 0xC0 != 0x80) n += 1;
    }
    return n;
}

/// Mais que isto já é texto colado por engano (o app não manda uma enxurrada).
pub const max_parts = 20;

/// Negrito, sublinhado, riscado e spoiler: os que dá para fechar e reabrir sem dúvida
/// (o itálico de um `*` só se confunde com lista e com o negrito).
const marks = [_][]const u8{ "**", "__", "~~", "||" };
const Marks = u4;

/// Espaço guardado para fechar os marcadores (2 cada) e o bloco de código ("\n```").
const reserve_marks: usize = marks.len * 2;
const reserve_fence: usize = 4;

/// Um pedaço pronto: o que reabre, o texto e o que fecha.
pub const Piece = struct {
    /// A linha que abre o bloco de código (```zig), quando o pedaço começa dentro dele.
    open_fence: []const u8 = "",
    open_marks: Marks = 0,
    body: []const u8,
    close_marks: Marks = 0,
    close_fence: bool = false,

    pub fn chars(p: Piece) usize {
        var n = countChars(p.body) + 2 * @as(usize, @popCount(p.open_marks)) + 2 * @as(usize, @popCount(p.close_marks));
        if (p.open_fence.len > 0) n += countChars(p.open_fence) + 1;
        if (p.close_fence) n += reserve_fence;
        return n;
    }

    pub fn write(p: Piece, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
        if (p.open_fence.len > 0) {
            try out.appendSlice(gpa, p.open_fence);
            try out.append(gpa, '\n');
        }
        for (marks, 0..) |m, i| if (p.open_marks & bit(i) != 0) try out.appendSlice(gpa, m);
        try out.appendSlice(gpa, p.body);
        var i: usize = marks.len;
        while (i > 0) {
            i -= 1;
            if (p.close_marks & bit(i) != 0) try out.appendSlice(gpa, marks[i]);
        }
        if (p.close_fence) try out.appendSlice(gpa, "\n```");
    }
};

fn bit(i: usize) Marks {
    return @as(Marks, 1) << @intCast(i);
}

const Kind = enum(u2) { para, line, sentence, word };

/// Um lugar onde dá para cortar: antes do byte `at`, com o estado do texto até ali.
const Cand = struct {
    at: usize,
    chars: usize,
    marks: Marks,
    code: bool,
    fence: []const u8,
};

/// Vai dando os pedaços de `text`, cada um com no máximo `limit` caracteres.
pub const Splitter = struct {
    rest: []const u8,
    limit: usize,
    fence: []const u8 = "",
    marks: Marks = 0,

    pub fn init(text: []const u8, limit: usize) Splitter {
        return .{ .rest = text, .limit = @max(limit, 32) };
    }

    pub fn next(s: *Splitter) ?Piece {
        while (true) {
            if (s.fence.len == 0) s.rest = std.mem.trimStart(u8, s.rest, " \t\r\n");
            if (s.rest.len == 0) return null;
            const head = (if (s.fence.len > 0) countChars(s.fence) + 1 else 0) + 2 * @as(usize, @popCount(s.marks));
            // Cabe inteiro: é o último. (Sobrou só o fim de um bloco de código: ele fecha
            // no próprio texto.)
            if (countChars(s.rest) + head <= s.limit) {
                const p: Piece = .{ .open_fence = s.fence, .open_marks = s.marks, .body = std.mem.trimEnd(u8, s.rest, " \t\r\n") };
                s.rest = "";
                if (p.body.len == 0 and p.open_fence.len == 0) return null;
                // Sobrou só a cerca que fecha o bloco: o pedaço de antes já fechou.
                if (p.open_fence.len > 0 and std.mem.eql(u8, std.mem.trim(u8, p.body, " \t\r\n"), "```")) return null;
                return p;
            }
            const budget = s.limit -| (head + reserve_marks);
            const c = s.cut(@max(budget, 8));
            const body_raw = s.rest[0..c.at];
            const body = if (c.code) std.mem.trimEnd(u8, body_raw, "\r\n") else std.mem.trimEnd(u8, body_raw, " \t\r\n");
            const p: Piece = .{ .open_fence = s.fence, .open_marks = s.marks, .body = body, .close_marks = c.marks, .close_fence = c.code };
            s.rest = s.rest[c.at..];
            s.fence = if (c.code) c.fence else "";
            s.marks = c.marks;
            // Pedaço vazio (só espaço antes do corte): segue para o próximo.
            if (std.mem.trim(u8, body, " \t\r\n").len == 0 and !p.close_fence and p.open_fence.len == 0) continue;
            return p;
        }
    }

    /// O melhor corte de `rest` com até `budget` caracteres (`budget - 4` dentro de um
    /// bloco de código, que ainda precisa fechar).
    fn cut(s: *const Splitter, budget: usize) Cand {
        const rest = s.rest;
        var best_out: [4]?Cand = @splat(null);
        var best_in: [2]?Cand = @splat(null);
        var hard: ?Cand = null;
        var code = s.fence.len > 0;
        var fence = s.fence;
        var inline_code = false;
        var m = s.marks;
        var chars: usize = 0;
        var i: usize = 0;
        const budget_in = budget -| reserve_fence;
        while (true) {
            if (i > 0 and chars <= budget) {
                const here: Cand = .{ .at = i, .chars = chars, .marks = m, .code = code, .fence = fence };
                if (chars <= (if (code) budget_in else budget)) hard = here;
                if (boundary(rest, i)) |k| {
                    if (!code and !inline_code) {
                        best_out[@intFromEnum(k)] = here;
                    } else if (code and chars <= budget_in and (k == .para or k == .line)) {
                        best_in[0] = here;
                    } else if (code and chars <= budget_in and k == .word) {
                        best_in[1] = here;
                    }
                }
            }
            if (i >= rest.len or chars >= budget) break;
            const r = rest[i..];
            if (std.mem.startsWith(u8, r, "```")) {
                if (code) {
                    code = false;
                    fence = "";
                } else {
                    code = true;
                    fence = fenceLine(r);
                }
                inline_code = false;
                i += 3;
                chars += 3;
                continue;
            }
            if (!code) {
                if (r[0] == '`') {
                    inline_code = !inline_code;
                } else if (std.mem.startsWith(u8, r, "\n\n")) {
                    // `código` na linha não passa de um parágrafo: um acento grave solto
                    // não prende o resto do texto.
                    inline_code = false;
                } else if (!inline_code) {
                    if (markAt(r)) |k| {
                        m ^= bit(k);
                        i += 2;
                        chars += 2;
                        continue;
                    }
                }
            }
            i += std.unicode.utf8ByteSequenceLength(r[0]) catch 1;
            if (i > rest.len) i = rest.len;
            chars += 1;
        }
        const min_fill = budget / 3;
        for (best_out) |b| if (b) |x| if (x.chars >= min_fill) return x;
        if (best_in[0]) |x| if (x.chars >= min_fill) return x;
        // Nada grande o bastante: o mais longe fora do código, depois dentro.
        var far: ?Cand = null;
        for (best_out) |b| if (b) |x| {
            if (far == null or x.at > far.?.at) far = x;
        };
        if (far) |x| return x;
        if (best_in[0]) |x| return x;
        if (best_in[1]) |x| return x;
        if (hard) |x| return x;
        // Nem um caractere coube (não acontece com o limite mínimo): um só.
        const n = std.unicode.utf8ByteSequenceLength(rest[0]) catch 1;
        return .{ .at = @min(n, rest.len), .chars = 1, .marks = s.marks, .code = s.fence.len > 0, .fence = s.fence };
    }
};

/// "```zig\n": a linha que abre o bloco (só ``` se o resto não for um nome de linguagem).
fn fenceLine(r: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, r, '\n') orelse return "```";
    const lang = std.mem.trim(u8, r[3..end], " \t\r");
    if (lang.len == 0 or lang.len > 24) return "```";
    for (lang) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '+' or ch == '-' or ch == '#' or ch == '_' or ch == '.')) return "```";
    return std.mem.trimEnd(u8, r[0..end], " \t\r");
}

fn markAt(r: []const u8) ?usize {
    if (r.len < 2) return null;
    for (marks, 0..) |m, k| if (std.mem.startsWith(u8, r, m)) return k;
    return null;
}

/// Que tipo de corte cabe antes do byte `i` (null: no meio de uma palavra).
fn boundary(t: []const u8, i: usize) ?Kind {
    if (i == 0 or i > t.len) return null;
    // No meio de um caractere de vários bytes não se corta.
    if (i < t.len and t[i] & 0xC0 == 0x80) return null;
    const prev = t[i - 1];
    if (prev == '\n') return if (i >= 2 and t[i - 2] == '\n') .para else .line;
    if (prev == ' ' or prev == '\t') {
        if (i >= 2 and std.mem.indexOfScalar(u8, ".!?;", t[i - 2]) != null) return .sentence;
        if (i >= 4 and std.mem.eql(u8, t[i - 4 .. i - 1], "…")) return .sentence;
        return .word;
    }
    // Japonês e chinês terminam a frase sem espaço.
    for ([_][]const u8{ "。", "！", "？" }) |e| if (i >= e.len and std.mem.eql(u8, t[i - e.len .. i], e)) return .sentence;
    return null;
}

/// Em quantas mensagens `text` vai (0 = vazio).
pub fn count(text: []const u8, limit: usize) usize {
    var s = Splitter.init(text, limit);
    var n: usize = 0;
    while (s.next()) |_| n += 1;
    return n;
}

/// Os pedaços de `text` (cada um alocado em `gpa`, a lista também).
pub fn split(gpa: std.mem.Allocator, text: []const u8, limit: usize) ![][]u8 {
    var list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (list.items) |p| gpa.free(p);
        list.deinit(gpa);
    }
    var s = Splitter.init(text, limit);
    while (s.next()) |p| {
        if (list.items.len == max_parts) return error.TooManyParts;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try p.write(gpa, &out);
        try list.append(gpa, try out.toOwnedSlice(gpa));
    }
    return list.toOwnedSlice(gpa);
}

pub fn freeParts(gpa: std.mem.Allocator, parts: [][]u8) void {
    for (parts) |p| gpa.free(p);
    gpa.free(parts);
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

/// `s` repetido `n` vezes (o `**` de antes saiu da linguagem). Fica até o fim do teste
/// num buffer de cada chamada (`slot`).
var rep_bufs: [4][64 * 1024]u8 = undefined;
fn rep(slot: usize, s: []const u8, n: usize) []const u8 {
    const out = &rep_bufs[slot];
    for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
    return out[0 .. s.len * n];
}

fn cat(slot: usize, pieces: []const []const u8) []const u8 {
    const out = &rep_bufs[slot];
    var n: usize = 0;
    for (pieces) |p| {
        @memcpy(out[n..][0..p.len], p);
        n += p.len;
    }
    return out[0..n];
}

fn expectParts(text: []const u8, limit: usize, want: []const []const u8) !void {
    const parts = try split(tt.allocator, text, limit);
    defer freeParts(tt.allocator, parts);
    if (parts.len != want.len) {
        for (parts, 0..) |p, i| std.debug.print("[{d}] ({d}) {s}\n", .{ i, countChars(p), p });
    }
    try tt.expectEqual(want.len, parts.len);
    for (parts, want) |p, w| try tt.expectEqualStrings(w, p);
}

/// Todo pedaço cabe, nenhum fica vazio, e as letras de `text` aparecem todas, em ordem.
fn expectSound(text: []const u8, limit: usize) !usize {
    const parts = try split(tt.allocator, text, limit);
    defer freeParts(tt.allocator, parts);
    for (parts) |p| {
        try tt.expect(countChars(p) <= limit);
        try tt.expect(std.mem.trim(u8, p, " \n").len > 0);
        try tt.expect(std.unicode.utf8ValidateSlice(p));
    }
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(tt.allocator);
    for (parts) |p| for (p) |ch| if (!std.ascii.isWhitespace(ch)) try joined.append(tt.allocator, ch);
    var at: usize = 0;
    for (text) |ch| {
        if (std.ascii.isWhitespace(ch)) continue;
        // O que foi acrescentado (cercas e marcadores) pode aparecer no meio: pula até achar.
        while (at < joined.items.len and joined.items[at] != ch) at += 1;
        try tt.expect(at < joined.items.len);
        at += 1;
    }
    return parts.len;
}

test "recursos: dividir conta caracteres, não bytes, e o limite do Nitro" {
    try tt.expectEqual(@as(usize, 3), countChars("açã"));
    try tt.expectEqual(@as(usize, 2), countChars("日本"));
    try tt.expectEqual(@as(usize, 1), countChars("👍"));
    try tt.expectEqual(@as(usize, 2000), limitFor(0));
    try tt.expectEqual(@as(usize, 4000), limitFor(2));
    try tt.expectEqual(@as(usize, 4000), limitFor(1));
    try tt.expectEqual(@as(usize, 2000), limitFor(3));
}

test "recursos: dividir texto que cabe é um pedaço só, sem mudar nada" {
    try expectParts("oi, tudo bem?", 2000, &.{"oi, tudo bem?"});
    try tt.expectEqual(@as(usize, 0), count("   \n ", 2000));
    try tt.expectEqual(@as(usize, 1), count(rep(0, "x", 2000), 2000));
    try tt.expectEqual(@as(usize, 2), count(rep(0, "x", 2001), 2000));
}

test "recursos: dividir corta no parágrafo antes da frase e da palavra" {
    const a = "Primeiro parágrafo com umas palavras. E outra frase aqui.";
    const b = "Segundo parágrafo, também com palavras. Mais uma frase.";
    const text = a ++ "\n\n" ++ b;
    try expectParts(text, 80, &.{ a, b });
}

test "recursos: dividir corta na frase quando o parágrafo não cabe" {
    const text = "Uma frase bem curta. Outra frase que também é curta. E a última frase deste texto longo.";
    const parts = try split(tt.allocator, text, 64);
    defer freeParts(tt.allocator, parts);
    try tt.expectEqual(@as(usize, 2), parts.len);
    try tt.expectEqualStrings("Uma frase bem curta. Outra frase que também é curta.", parts[0]);
    try tt.expectEqualStrings("E a última frase deste texto longo.", parts[1]);
}

test "recursos: dividir corta na palavra sem frase e no caractere sem espaço" {
    const words = rep(0, "palavra ", 20);
    const n = try expectSound(words, 40);
    try tt.expect(n >= 4);
    const parts = try split(tt.allocator, words, 40);
    defer freeParts(tt.allocator, parts);
    // Nenhuma palavra partida ao meio.
    for (parts) |p| {
        var it = std.mem.tokenizeScalar(u8, p, ' ');
        while (it.next()) |wd| try tt.expectEqualStrings("palavra", wd);
    }
    // Sem espaço nenhum: corta no caractere, sem quebrar um acento.
    const glued = rep(1, "ação", 30);
    _ = try expectSound(glued, 40);
}

test "recursos: dividir não corta dentro de bloco de código quando dá para evitar" {
    const code = "```zig\nconst a = 1;\nconst b = 2;\n```";
    const text = "Olha esse código aqui embaixo, que resolve o problema todo:\n\n" ++ code ++ "\n\nE depois dele vem um texto que explica o que ele faz, linha por linha.";
    const parts = try split(tt.allocator, text, 90);
    defer freeParts(tt.allocator, parts);
    var whole = false;
    for (parts) |p| if (std.mem.indexOf(u8, p, code) != null) {
        whole = true;
    };
    try tt.expect(whole);
    for (parts) |p| try tt.expect(std.mem.count(u8, p, "```") % 2 == 0);
}

test "recursos: dividir fecha e reabre o bloco de código grande, com a linguagem" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(tt.allocator);
    try buf.appendSlice(tt.allocator, "```python\n");
    for (0..40) |i| try buf.print(tt.allocator, "print({d})  # linha de código\n", .{i});
    try buf.appendSlice(tt.allocator, "```");
    const parts = try split(tt.allocator, buf.items, 300);
    defer freeParts(tt.allocator, parts);
    try tt.expect(parts.len >= 4);
    for (parts, 0..) |p, i| {
        try tt.expect(countChars(p) <= 300);
        try tt.expect(std.mem.startsWith(u8, p, "```python\n"));
        try tt.expect(std.mem.endsWith(u8, p, "```"));
        try tt.expectEqual(@as(usize, 2), std.mem.count(u8, p, "```"));
        // Corta entre linhas: nenhuma linha do código fica partida.
        var it = std.mem.splitScalar(u8, p, '\n');
        while (it.next()) |ln| {
            if (std.mem.startsWith(u8, ln, "```")) continue;
            try tt.expect(std.mem.startsWith(u8, ln, "print(") and std.mem.endsWith(u8, ln, "código"));
        }
        _ = i;
    }
    _ = try expectSound(buf.items, 300);
}

test "recursos: dividir fecha e reabre negrito e spoiler abertos no corte" {
    const text = cat(2, &.{ "**", rep(0, "negrito que não acaba nunca ", 6), "** e ||", rep(1, "segredo bem longo ", 5), "||" });
    const parts = try split(tt.allocator, text, 70);
    defer freeParts(tt.allocator, parts);
    try tt.expect(parts.len >= 3);
    for (parts) |p| {
        try tt.expect(countChars(p) <= 70);
        try tt.expect(std.mem.count(u8, p, "**") % 2 == 0);
        try tt.expect(std.mem.count(u8, p, "||") % 2 == 0);
    }
    try tt.expect(std.mem.startsWith(u8, parts[1], "**"));
}

test "recursos: dividir não corta no meio de código na linha" {
    const text = cat(1, &.{ "texto antes ", rep(0, "x ", 10), "`um código com espaços dentro dele aqui` e o resto do texto depois" });
    const parts = try split(tt.allocator, text, 64);
    defer freeParts(tt.allocator, parts);
    for (parts) |p| try tt.expect(std.mem.count(u8, p, "`") % 2 == 0);
}

test "recursos: dividir texto japonês corta no 。 e cabe no limite" {
    const s = rep(0, "これは日本語の文です。", 30);
    const parts = try split(tt.allocator, s, 100);
    defer freeParts(tt.allocator, parts);
    for (parts) |p| {
        try tt.expect(countChars(p) <= 100);
        try tt.expect(std.mem.endsWith(u8, p, "。"));
    }
    _ = try expectSound(s, 100);
}

test "recursos: dividir texto grande de verdade: 2000 por pedaço, na ordem, sem perder nada" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(tt.allocator);
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    for (0..900) |i| {
        try buf.print(tt.allocator, "palavra{d}", .{i});
        try buf.appendSlice(tt.allocator, switch (r.uintLessThan(u8, 12)) {
            0 => ".\n\n",
            1 => "\n",
            2 => ". ",
            3 => " `x y` ",
            4 => " **forte** ",
            else => " ",
        });
    }
    const n = try expectSound(buf.items, 2000);
    try tt.expect(n >= 5 and n <= 8);
    try tt.expectEqual(n, count(buf.items, 2000));
    // Com o Nitro, menos pedaços.
    try tt.expect(count(buf.items, 4000) < n);
}

test "recursos: dividir recusa uma enxurrada" {
    const huge = rep(0, "a ", 30_000);
    try tt.expectError(error.TooManyParts, split(tt.allocator, huge, 2000));
}
