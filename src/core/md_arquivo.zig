//! Um arquivo Markdown (.md) para a tela (ui/ver_arquivo.zig). O app já desenha o Markdown do
//! Discord; aqui o arquivo é cortado em blocos (parágrafo, código, lista) e o que o Discord não
//! tem vira o mais parecido que ele tem: título de 4 a 6, linha, tabela, tarefa e imagem.
//! Os blocos existem para a tela só interpretar e medir o que aparece.
const std = @import("std");
const tabela = @import("tabela_texto.zig");

pub const max_blocos = 20_000;

/// Os blocos do arquivo, já no Markdown do Discord. Tudo em `a`.
pub fn blocos(a: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var cur: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |crua| {
        if (out.items.len >= max_blocos) break;
        const l = std.mem.trimEnd(u8, crua, " \t\r");
        const t = std.mem.trimStart(u8, l, " \t");
        if (cerca(t)) |marca| {
            // Bloco de código: até a mesma cerca, sem mexer em nada lá dentro.
            try fecha(a, &out, &cur);
            const lang = std.mem.trim(u8, t[marca.len..], "` ~\t");
            try cur.appendSlice(a, "```");
            try cur.appendSlice(a, if (std.mem.indexOfAny(u8, lang, " {`") == null) lang else "");
            try cur.append(a, '\n');
            while (it.next()) |c0| {
                const cl = std.mem.trimEnd(u8, c0, "\r");
                if (std.mem.startsWith(u8, std.mem.trimStart(u8, cl, " \t"), marca)) break;
                // Uma cerca dentro da outra fecharia o bloco do Discord antes da hora.
                try semCerca(a, &cur, cl);
                try cur.append(a, '\n');
            }
            try cur.appendSlice(a, "```");
            try fecha(a, &out, &cur);
            continue;
        }
        if (t.len == 0) {
            try fecha(a, &out, &cur);
            continue;
        }
        if (t[0] == '|') if (it.peek()) |p| if (divisoria(p)) {
            try fecha(a, &out, &cur);
            _ = it.next();
            var tsv: std.ArrayList(u8) = .empty;
            try celulas(a, &tsv, t);
            while (it.peek()) |q| {
                const ql = std.mem.trim(u8, q, " \t\r");
                if (ql.len == 0 or ql[0] != '|') break;
                try celulas(a, &tsv, ql);
                _ = it.next();
            }
            const f = tabela.formatar(a, tsv.items) catch null;
            try out.append(a, f orelse tsv.items);
            continue;
        };
        if (regua(t)) {
            try fecha(a, &out, &cur);
            try out.append(a, "");
            continue;
        }
        const jogos = std.mem.indexOfNone(u8, t, "#") orelse t.len;
        if (jogos >= 1 and jogos <= 6 and jogos < t.len and t[jogos] == ' ') {
            // Título: sozinho no bloco. O Discord vai só até o ###.
            try fecha(a, &out, &cur);
            try cur.appendSlice(a, "###"[0..@min(jogos, 3)]);
            try cur.appendSlice(a, std.mem.trimEnd(u8, t[jogos..], "# "));
            try fecha(a, &out, &cur);
            continue;
        }
        if (cur.items.len > 0) try cur.append(a, '\n');
        try linha(a, &cur, l);
        // Um parágrafo sem fim ainda vira pedaços que dá para medir.
        if (cur.items.len > 4000) try fecha(a, &out, &cur);
    }
    try fecha(a, &out, &cur);
    return out.items;
}

fn fecha(a: std.mem.Allocator, out: *std.ArrayList([]const u8), cur: *std.ArrayList(u8)) error{OutOfMemory}!void {
    if (cur.items.len == 0) return;
    try out.append(a, cur.items);
    cur.* = .empty;
}

fn cerca(t: []const u8) ?[]const u8 {
    for ([_][]const u8{ "```", "~~~" }) |m| if (std.mem.startsWith(u8, t, m)) return m;
    return null;
}

fn semCerca(a: std.mem.Allocator, out: *std.ArrayList(u8), l: []const u8) error{OutOfMemory}!void {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, l, i, "```")) |k| {
        try out.appendSlice(a, l[i..k]);
        try out.appendSlice(a, "`\u{200B}`\u{200B}`");
        i = k + 3;
    }
    try out.appendSlice(a, l[i..]);
}

/// "---", "***", "___".
fn regua(t: []const u8) bool {
    if (t.len < 3 or std.mem.indexOfScalar(u8, "-*_", t[0]) == null) return false;
    var n: usize = 0;
    for (t) |ch| {
        if (ch == t[0]) n += 1 else if (ch != ' ') return false;
    }
    return n >= 3;
}

/// "| --- | :-: |".
fn divisoria(l: []const u8) bool {
    const t = std.mem.trim(u8, l, " \t\r");
    return t.len >= 3 and std.mem.indexOfNone(u8, t, "|-: \t") == null and std.mem.indexOfScalar(u8, t, '-') != null and std.mem.indexOfScalar(u8, t, '|') != null;
}

fn celulas(a: std.mem.Allocator, out: *std.ArrayList(u8), l: []const u8) error{OutOfMemory}!void {
    const t = std.mem.trim(u8, std.mem.trim(u8, l, " \t\r"), "|");
    var it = std.mem.splitScalar(u8, t, '|');
    var prim = true;
    while (it.next()) |x| {
        if (!prim) try out.append(a, '\t');
        prim = false;
        for (std.mem.trim(u8, x, " \t")) |ch| try out.append(a, if (ch == '\t') ' ' else ch);
    }
    try out.append(a, '\n');
}

/// Uma linha comum: "- [x] feito" vira ☑ e "![alt](url)" vira um link (o app não carrega a
/// imagem de um arquivo sozinho: ela diria ao dono do servidor quem abriu).
fn linha(a: std.mem.Allocator, out: *std.ArrayList(u8), l: []const u8) error{OutOfMemory}!void {
    var r = l;
    const ini = std.mem.indexOfNone(u8, l, " \t") orelse 0;
    const t = l[ini..];
    if (t.len >= 6 and (t[0] == '-' or t[0] == '*' or t[0] == '+') and t[1] == ' ' and t[2] == '[' and t[4] == ']' and t[5] == ' ') {
        try out.appendSlice(a, l[0..ini]);
        try out.appendSlice(a, if (t[3] == ' ') "- ☐ " else "- ☑ ");
        r = t[6..];
    } else if (t.len >= 2 and t[0] == '+' and t[1] == ' ') {
        try out.appendSlice(a, l[0..ini]);
        try out.append(a, '-');
        r = t[1..];
    }
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, r, i, "![")) |k| {
        try out.appendSlice(a, r[i..k]);
        // Sem texto alternativo, o link ficaria sem nada para clicar.
        if (std.mem.startsWith(u8, r[k + 2 ..], "](")) {
            try out.appendSlice(a, "[imagem");
        } else try out.append(a, '[');
        i = k + 2;
    }
    try out.appendSlice(a, r[i..]);
}

const T = std.testing;

fn espera(s: []const u8, quer: []const []const u8) !void {
    var ar = std.heap.ArenaAllocator.init(T.allocator);
    defer ar.deinit();
    const b = try blocos(ar.allocator(), s);
    try T.expectEqual(quer.len, b.len);
    for (quer, b) |q, x| try T.expectEqualStrings(q, x);
}

test "md: blocos, título fundo, régua, tarefa e imagem" {
    try espera("# Um\ntexto\nsegue\n\n#### Quatro ##\n---\n- [x] feito\n- [ ] falta\n![foto](https://x/y.png) ![](z)", &.{ "# Um", "texto\nsegue", "### Quatro", "", "- ☑ feito\n- ☐ falta\n[foto](https://x/y.png) [imagem](z)" });
}

test "md: código fica como está, mesmo com # e | dentro" {
    try espera("antes\n~~~sh\n# não é título\n| a | b |\n```\n~~~\ndepois", &.{ "antes", "```sh\n# não é título\n| a | b |\n`\u{200B}`\u{200B}`\n```", "depois" });
    try espera("```zig\nsem fim", &.{"```zig\nsem fim\n```"});
}

test "md: tabela vira o bloco alinhado" {
    try espera("| Nome | Qtd |\n|---|--:|\n| Pão | 12 |\n\nfim", &.{ "```\nNome │ Qtd\n─────┼────\nPão  │  12\n```", "fim" });
}

test "md: lixo não derruba" {
    var prng = std.Random.DefaultPrng.init(9);
    const r = prng.random();
    for (0..5000) |_| {
        var ar = std.heap.ArenaAllocator.init(T.allocator);
        defer ar.deinit();
        var b: [80]u8 = undefined;
        for (&b) |*x| x.* = if (r.uintLessThan(u8, 10) == 0) r.int(u8) else "#|-`~[]!x *_\n\n\t:+"[r.uintLessThan(usize, 17)];
        _ = try blocos(ar.allocator(), &b);
    }
}
