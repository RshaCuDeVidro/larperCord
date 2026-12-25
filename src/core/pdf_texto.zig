//! O texto de uma página de PDF, com a caixa de cada palavra, para escolher com o mouse e
//! copiar por cima da imagem (ui/ver_arquivo.zig). Vem da jaula (platform/pdf.zig) no formato
//! do `pdftotext -bbox-layout`: quem escreveu pode ser um PDF que tomou o processo de lá, então
//! isto não é um leitor de XML. Só procura quatro etiquetas, com teto de palavras e de texto,
//! números lidos na mão (nada de "nan" nem "inf"), UTF-8 conferido e sem caracteres de
//! controle: o que for colado num terminal é só texto.
const std = @import("std");
const ocr = @import("ocr.zig");

pub const max_palavras = 60_000;
pub const max_texto = 2 * 1024 * 1024;
/// O maior XML que faz sentido ler.
pub const max_bytes: usize = 16 * 1024 * 1024;

/// As caixas são frações da página (0 a 1), para valer em qualquer tamanho na tela.
pub const Palavra = struct { x0: f32, y0: f32, x1: f32, y1: f32, ini: u32, fim: u32, linha: u32 };

pub const Texto = struct {
    s: []u8 = &.{},
    palavras: []Palavra = &.{},

    pub fn deinit(t: *Texto, gpa: std.mem.Allocator) void {
        gpa.free(t.s);
        gpa.free(t.palavras);
        t.* = .{};
    }

    /// A palavra mais perto do ponto (frações da página). `prop`: altura da página sobre a
    /// largura. Subir ou descer conta mais que andar para o lado: na ponta de uma linha, vale
    /// a linha.
    pub fn perto(t: *const Texto, x: f32, y: f32, prop: f32) ?struct { i: usize, dentro: bool } {
        var melhor: ?usize = null;
        var dist: f32 = std.math.floatMax(f32);
        for (t.palavras, 0..) |p, i| {
            const dx = @max(p.x0 - x, x - p.x1, 0);
            const dy = @max(p.y0 - y, y - p.y1, 0) * prop;
            const k = dx + dy * 4;
            if (k < dist) {
                dist = k;
                melhor = i;
            }
            if (k == 0) break;
        }
        return .{ .i = melhor orelse return null, .dentro = dist < 0.006 };
    }
};

const Crua = struct { x0: f32, y0: f32, x1: f32, y1: f32, ini: u32, fim: u32, letras: u32, linha: u32 };

/// Junta as palavras de um bloco por vez no texto corrido.
const Montador = struct {
    gpa: std.mem.Allocator,
    w: f32,
    h: f32,
    s: std.ArrayList(u8) = .empty,
    palavras: std.ArrayList(Palavra) = .empty,
    cru: std.ArrayList(u8) = .empty,
    bloco: std.ArrayList(Crua) = .empty,
    linha: u32 = 0,

    fn deinit(m: *Montador) void {
        m.s.deinit(m.gpa);
        m.palavras.deinit(m.gpa);
        m.cru.deinit(m.gpa);
        m.bloco.deinit(m.gpa);
    }

    fn cheio(m: *const Montador) bool {
        return m.palavras.items.len + m.bloco.items.len >= max_palavras or m.s.items.len + m.cru.items.len >= max_texto;
    }

    fn palavra(m: *Montador, x0: f32, y0: f32, x1: f32, y1: f32, texto: []const u8, xml: bool) !void {
        // Fora da página, ou do avesso: não aparece na imagem, não se copia sem querer.
        if (!(x1 > x0 and y1 > y0) or x1 <= 0 or y1 <= 0 or x0 >= m.w or y0 >= m.h) return;
        const ini: u32 = @intCast(m.cru.items.len);
        const letras = try limpar(m.gpa, &m.cru, texto, xml);
        if (letras == 0) {
            m.cru.items.len = ini;
            return;
        }
        try m.bloco.append(m.gpa, .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1, .ini = ini, .fim = @intCast(m.cru.items.len), .letras = letras, .linha = m.linha });
    }

    fn fechaBloco(m: *Montador) !void {
        const b = m.bloco.items;
        defer {
            m.bloco.clearRetainingCapacity();
            m.cru.clearRetainingCapacity();
        }
        if (b.len == 0) return;
        // Letra de largura fixa (código): os recuos e os vãos viram espaços.
        var menor: f32 = std.math.floatMax(f32);
        var maior: f32 = 0;
        var esq: f32 = std.math.floatMax(f32);
        for (b) |p| {
            const l = (p.x1 - p.x0) / @as(f32, @floatFromInt(p.letras));
            menor = @min(menor, l);
            maior = @max(maior, l);
            esq = @min(esq, p.x0);
        }
        const letra: ?f32 = if (b.len >= 3 and maior < menor * 1.04) maior else null;
        for (b, 0..) |p, i| {
            const nova = i == 0 or b[i - 1].linha != p.linha;
            if (nova and m.s.items.len > 0) try m.s.append(m.gpa, '\n');
            const vao = if (nova) p.x0 - esq else p.x0 - b[i - 1].x1;
            var n: usize = if (nova) 0 else 1;
            if (letra) |l| n = @max(n, @as(usize, @intFromFloat(std.math.clamp(@round(vao / l), 0, 60))));
            try m.s.appendNTimes(m.gpa, ' ', n);
            const ini: u32 = @intCast(m.s.items.len);
            try m.s.appendSlice(m.gpa, m.cru.items[p.ini..p.fim]);
            try m.palavras.append(m.gpa, .{
                .x0 = std.math.clamp(p.x0 / m.w, 0, 1),
                .y0 = std.math.clamp(p.y0 / m.h, 0, 1),
                .x1 = std.math.clamp(p.x1 / m.w, 0, 1),
                .y1 = std.math.clamp(p.y1 / m.h, 0, 1),
                .ini = ini,
                .fim = @intCast(m.s.items.len),
                .linha = p.linha,
            });
        }
    }

    fn pronto(m: *Montador) !Texto {
        try m.fechaBloco();
        const s = try m.s.toOwnedSlice(m.gpa);
        errdefer m.gpa.free(s);
        return .{ .s = s, .palavras = try m.palavras.toOwnedSlice(m.gpa) };
    }
};

/// O que o pdftotext escreveu. `iw` × `ih`: a imagem da mesma página (numa página girada o
/// tamanho anunciado é o de antes de girar, e as palavras já vêm giradas).
pub fn ler(gpa: std.mem.Allocator, xml: []const u8, iw: u32, ih: u32) error{OutOfMemory}!Texto {
    var m: Montador = .{ .gpa = gpa, .w = 0, .h = 0 };
    defer m.deinit();
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, xml, i, '<')) |a| {
        const f = std.mem.indexOfAnyPos(u8, xml, a + 1, "<>") orelse break;
        if (xml[f] == '<') {
            i = f;
            continue;
        }
        const e = xml[a + 1 .. f];
        i = f + 1;
        if (std.mem.startsWith(u8, e, "page ")) {
            if (m.w > 0) break; // Pedimos uma só.
            const w = numero(e, " width=\"") orelse break;
            const h = numero(e, " height=\"") orelse break;
            if (w < 1 or h < 1) break;
            const deitada = (w > h) != (iw > ih) and iw != ih and w != h;
            m.w = if (deitada) h else w;
            m.h = if (deitada) w else h;
        } else if (m.w == 0) {
            continue;
        } else if (std.mem.eql(u8, e, "/block")) {
            try m.fechaBloco();
        } else if (std.mem.eql(u8, e, "line") or std.mem.startsWith(u8, e, "line ")) {
            m.linha += 1;
        } else if (std.mem.startsWith(u8, e, "word ")) {
            const t = std.mem.indexOfScalarPos(u8, xml, i, '<') orelse break;
            defer i = t;
            if (!std.mem.startsWith(u8, xml[t..], "</word>") or m.cheio()) continue;
            const x0 = numero(e, " xMin=\"") orelse continue;
            const y0 = numero(e, " yMin=\"") orelse continue;
            const x1 = numero(e, " xMax=\"") orelse continue;
            const y1 = numero(e, " yMax=\"") orelse continue;
            try m.palavra(x0, y0, x1, y1, xml[i..t], true);
        }
    }
    return m.pronto();
}

/// As palavras que o leitor de texto em imagens achou na página desenhada (`w` × `h`).
pub fn deImagem(gpa: std.mem.Allocator, lista: []const ocr.Palavra, w: u32, h: u32) error{OutOfMemory}!Texto {
    var m: Montador = .{ .gpa = gpa, .w = @floatFromInt(w), .h = @floatFromInt(h) };
    defer m.deinit();
    for (lista, 0..) |p, i| {
        if (m.cheio()) break;
        if (i > 0) {
            const v = lista[i - 1];
            const meio = @divTrunc(p.y0 +| p.y1, 2);
            if (meio < v.y0 or meio > v.y1 or p.x0 < v.x0) m.linha += 1;
        }
        // O texto dele não tem etiquetas: os "&lt;" de verdade ficam como estão.
        try m.palavra(@floatFromInt(p.x0), @floatFromInt(p.y0), @floatFromInt(p.x1), @floatFromInt(p.y1), p.texto, false);
    }
    const t = try m.pronto();
    // As caixas dele abraçam cada letra: com a altura da linha, a escolha fica uma faixa só.
    var a: usize = 0;
    while (a < t.palavras.len) {
        var b = a;
        var y0: f32 = 1;
        var y1: f32 = 0;
        while (b < t.palavras.len and t.palavras[b].linha == t.palavras[a].linha) : (b += 1) {
            y0 = @min(y0, t.palavras[b].y0);
            y1 = @max(y1, t.palavras[b].y1);
        }
        for (t.palavras[a..b]) |*p| {
            p.y0 = y0;
            p.y1 = y1;
        }
        a = b;
    }
    return t;
}

/// "12.345", e só isso (os números de lá têm no máximo seis casas).
fn numero(e: []const u8, nome: []const u8) ?f32 {
    const a = (std.mem.indexOf(u8, e, nome) orelse return null) + nome.len;
    const f = std.mem.indexOfScalarPos(u8, e, a, '"') orelse return null;
    var s = e[a..f];
    const neg = s.len > 0 and s[0] == '-';
    if (neg) s = s[1..];
    if (s.len == 0 or s.len > 20 or std.mem.indexOfNone(u8, s, "0123456789.") != null) return null;
    const v = std.fmt.parseFloat(f32, s) catch return null;
    if (!(v < 1e7)) return null;
    return if (neg) -v else v;
}

const entidades = [_]struct { []const u8, u8 }{ .{ "&amp;", '&' }, .{ "&lt;", '<' }, .{ "&gt;", '>' }, .{ "&quot;", '"' }, .{ "&apos;", '\'' }, .{ "&#39;", '\'' } };

/// Põe `s` em `out` sem as entidades (`xml`), controles nem bytes que não são UTF-8. Quantas letras foram.
fn limpar(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8, xml: bool) !u32 {
    var letras: u32 = 0;
    var i: usize = 0;
    volta: while (i < s.len) {
        if (xml and s[i] == '&') for (entidades) |x| if (std.mem.startsWith(u8, s[i..], x[0])) {
            try out.append(gpa, x[1]);
            i += x[0].len;
            letras += 1;
            continue :volta;
        };
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch {
            i += 1;
            continue;
        };
        const cp = if (i + n <= s.len) std.unicode.utf8Decode(s[i..][0..n]) catch null else null;
        const c = cp orelse {
            i += 1;
            continue;
        };
        defer i += n;
        // Controles, e os que viram a ordem do texto sem aparecer.
        if (c < 0x20 or (c >= 0x7F and c < 0xA0) or (c >= 0x202A and c <= 0x202E) or (c >= 0x2066 and c <= 0x2069) or c == 0x2028 or c == 0x2029) continue;
        try out.appendSlice(gpa, s[i..][0..n]);
        letras += 1;
    }
    return letras;
}

// --- Testes ---------------------------------------------------------------------------------------

const tst = std.testing;

fn conf(quer: []const u8, xml: []const u8) !Texto {
    var t = try ler(tst.allocator, xml, 100, 200);
    errdefer t.deinit(tst.allocator);
    try tst.expectEqualStrings(quer, t.s);
    for (t.palavras) |p| {
        try tst.expect(p.x0 >= 0 and p.x1 <= 1 and p.y0 >= 0 and p.y1 <= 1 and p.x0 <= p.x1 and p.y0 <= p.y1);
        try tst.expect(p.ini < p.fim and p.fim <= t.s.len);
    }
    return t;
}

const inicio = "<page width=\"100.000000\" height=\"200.000000\"><block><line xMin=\"0\">";

test "pdf: o texto da página, as entidades e a palavra sob o mouse" {
    var t = try conf("a&b <c>\nfim", inicio ++
        "<word xMin=\"10.0\" yMin=\"20.0\" xMax=\"30.0\" yMax=\"30.0\">a&amp;b</word>\n<word xMin=\"40\" yMin=\"20\" xMax=\"50\" yMax=\"30\">&lt;c&gt;</word></line>" ++
        "<line><word xMin=\"10\" yMin=\"40\" xMax=\"44\" yMax=\"50\">fim</word></line></block></page>");
    defer t.deinit(tst.allocator);
    try tst.expectEqual(@as(usize, 3), t.palavras.len);
    try tst.expectApproxEqAbs(@as(f32, 0.1), t.palavras[0].y0, 1e-5);
    const a = t.perto(0.2, 0.12, 2).?;
    try tst.expect(a.i == 0 and a.dentro);
    // Depois do fim da primeira linha: vale a última palavra dela, e não a linha de baixo.
    const b = t.perto(0.9, 0.12, 2).?;
    try tst.expect(b.i == 1 and !b.dentro);
    try tst.expect((Texto{}).perto(0.5, 0.5, 1) == null);
}

test "pdf: código copiado mantém os recuos" {
    var t = try conf("def f():\n    return  1", inicio ++
        "<word xMin=\"10\" yMin=\"20\" xMax=\"16\" yMax=\"30\">def</word><word xMin=\"18\" yMin=\"20\" xMax=\"26\" yMax=\"30\">f():</word></line>" ++
        "<line><word xMin=\"18\" yMin=\"40\" xMax=\"30\" yMax=\"50\">return</word><word xMin=\"34\" yMin=\"40\" xMax=\"36\" yMax=\"50\">1</word></line></block></page>");
    t.deinit(tst.allocator);
}

test "pdf: página girada" {
    // Anunciada de pé (100 × 200), mas a imagem é deitada: as caixas já são da deitada.
    var t = try ler(tst.allocator, inicio ++ "<word xMin=\"150\" yMin=\"50\" xMax=\"190\" yMax=\"60\">x</word>", 200, 100);
    defer t.deinit(tst.allocator);
    try tst.expectApproxEqAbs(@as(f32, 0.75), t.palavras[0].x0, 1e-5);
    try tst.expectApproxEqAbs(@as(f32, 0.5), t.palavras[0].y0, 1e-5);
}

test "pdf: o que vem estragado ou de má-fé não passa" {
    const caixa = "<word xMin=\"1\" yMin=\"1\" xMax=\"9\" yMax=\"9\">";
    // Controles (o ESC de um terminal, a quebra de linha), bidi e UTF-8 partido somem.
    var t = try conf("rm-rf", inicio ++ caixa ++ "rm\x1b\n\u{202E}-\xff\xc3r\u{85}f</word>");
    t.deinit(tst.allocator);
    const nada = [_][]const u8{
        "",
        "<",
        "<<<<>>>>",
        caixa ++ "sem página</word>",
        "<page width=\"nan\" height=\"200\">" ++ caixa ++ "x</word>",
        "<page width=\"0\" height=\"200\">" ++ caixa ++ "x</word>",
        "<page width=\"1e9\" height=\"200\">" ++ caixa ++ "x</word>",
        inicio ++ "<word xMin=\"inf\" yMin=\"1\" xMax=\"9\" yMax=\"9\">x</word>",
        inicio ++ "<word xMin=\"9\" yMin=\"1\" xMax=\"1\" yMax=\"9\">do avesso</word>",
        inicio ++ "<word xMin=\"500\" yMin=\"1\" xMax=\"600\" yMax=\"9\">fora</word>",
        inicio ++ "<word xMin=\"1\" yMin=\"1\" xMax=\"99999999999\" yMax=\"9\">x</word>",
        inicio ++ "<word>x</word>",
        inicio ++ caixa ++ "sem fim",
        inicio ++ caixa ++ "<b>dentro</b></word>",
        inicio ++ caixa ++ "\x1b\x07</word>",
        inicio ++ "<word xMin=\"1",
    };
    for (nada) |x| {
        var v = try conf("", x);
        v.deinit(tst.allocator);
    }
}

test "pdf: texto trocado ao acaso não derruba" {
    const bom = inicio ++ "<word xMin=\"10.5\" yMin=\"20\" xMax=\"30\" yMax=\"30\">a&amp;\u{e7}</word><word xMin=\"40\" yMin=\"20\" xMax=\"50\" yMax=\"30\">b</word></line></block></page>";
    var r = std.Random.DefaultPrng.init(85);
    const x = r.random();
    for (0..20_000) |_| {
        var b: [bom.len]u8 = undefined;
        @memcpy(&b, bom);
        for (0..x.uintLessThan(usize, 8) + 1) |_| b[x.uintLessThan(usize, b.len)] = if (x.boolean()) x.int(u8) else "<>\"&-.9 "[x.uintLessThan(usize, 8)];
        var t = try ler(tst.allocator, b[0..x.uintAtMost(usize, b.len)], 100, 200);
        defer t.deinit(tst.allocator);
        try tst.expect(std.unicode.utf8ValidateSlice(t.s));
        for (t.palavras) |p| try tst.expect(p.x0 >= 0 and p.x1 <= 1 and p.fim <= t.s.len and p.ini < p.fim);
    }
}

test "pdf: o teto de palavras" {
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(tst.allocator);
    try b.appendSlice(tst.allocator, inicio);
    for (0..max_palavras + 500) |_| try b.appendSlice(tst.allocator, "<word xMin=\"1\" yMin=\"1\" xMax=\"9\" yMax=\"9\">x</word>");
    var t = try ler(tst.allocator, b.items, 100, 200);
    defer t.deinit(tst.allocator);
    try tst.expectEqual(@as(usize, max_palavras), t.palavras.len);
}

test "pdf: as palavras lidas de uma página que é só imagem" {
    const l = [_]ocr.Palavra{
        .{ .x0 = 10, .y0 = 10, .x1 = 30, .y1 = 20, .texto = "um" },
        .{ .x0 = 35, .y0 = 11, .x1 = 60, .y1 = 21, .texto = "&lt;" },
        .{ .x0 = 10, .y0 = 40, .x1 = 30, .y1 = 50, .texto = "tr\u{ea}s" },
    };
    var t = try deImagem(tst.allocator, &l, 100, 100);
    defer t.deinit(tst.allocator);
    try tst.expectEqualStrings("um &lt;\ntr\u{ea}s", t.s);
    try tst.expect(t.palavras[0].y1 == t.palavras[1].y1 and t.palavras[2].y0 > t.palavras[1].y1);
}
