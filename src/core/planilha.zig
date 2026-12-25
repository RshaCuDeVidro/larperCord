//! Planilhas da conversa como tabela (ui/ver_arquivo.zig): .csv/.tsv e .xlsx. O arquivo é de
//! outra pessoa, então tudo tem teto (linhas, colunas, tamanho de cada parte do .xlsx
//! descomprimida) e nada é executado: fórmula vira o valor que o Excel guardou, macro nem é
//! lida, e o XML não tem DTD nem entidade própria (só as cinco de sempre e as numéricas).
const std = @import("std");
const zip = @import("zip.zig");

pub const max_linhas = 5000;
pub const max_colunas = 100;
pub const max_celula = 2000;
/// O maior pedaço de .xlsx descomprimido que é lido.
const max_parte: u64 = 32 * 1024 * 1024;
pub const max_abas = 32;
const max_textos = 500_000;

pub const Tabela = struct {
    linhas: []const []const []const u8 = &.{},
    colunas: usize = 0,
    /// Havia mais do que o teto.
    cortada: bool = false,
};

pub const Erro = error{ NaoEPlanilha, GrandeDemais, OutOfMemory };

// --- Texto -------------------------------------------------------------------------------------

/// UTF-8 de um arquivo que pode ter vindo em UTF-16 (com BOM) ou no Latin-1 do Excel antigo.
pub fn paraUtf8(a: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    if (std.mem.startsWith(u8, s, "\xEF\xBB\xBF")) return paraUtf8(a, s[3..]);
    const le = std.mem.startsWith(u8, s, "\xFF\xFE");
    if (le or std.mem.startsWith(u8, s, "\xFE\xFF")) {
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 2;
        while (i + 1 < s.len) {
            var cp: u21 = std.mem.readInt(u16, s[i..][0..2], if (le) .little else .big);
            i += 2;
            if (cp >= 0xD800 and cp < 0xDC00 and i + 1 < s.len) {
                const lo = std.mem.readInt(u16, s[i..][0..2], if (le) .little else .big);
                if (lo >= 0xDC00 and lo < 0xE000) {
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                    i += 2;
                }
            }
            try poe(a, &out, cp);
        }
        return out.items;
    }
    if (std.unicode.utf8ValidateSlice(s)) return s;
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, s.len + s.len / 8);
    for (s) |ch| try poe(a, &out, ch);
    return out.items;
}

fn poe(a: std.mem.Allocator, out: *std.ArrayList(u8), cp: u21) error{OutOfMemory}!void {
    var b: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &b) catch {
        return out.appendSlice(a, "\u{FFFD}");
    };
    try out.appendSlice(a, b[0..n]);
}

/// O começo de `s` com no máximo `n` bytes, sem partir uma letra.
fn corta(s: []const u8, n: usize) []const u8 {
    if (s.len <= n) return s;
    var e = n;
    while (e > 0 and s[e] & 0xC0 == 0x80) e -= 1;
    return s[0..e];
}

// --- CSV ---------------------------------------------------------------------------------------

/// O separador da primeira linha: o que mais aparece fora das aspas.
fn separador(s: []const u8) u8 {
    const cands = ",;\t|";
    var n = [_]usize{ 0, 0, 0, 0 };
    var aspas = false;
    for (s) |ch| {
        if (ch == '"') aspas = !aspas;
        if (aspas) continue;
        if (ch == '\n') break;
        if (std.mem.indexOfScalar(u8, cands, ch)) |k| n[k] += 1;
    }
    var best: usize = 0;
    for (n, 0..) |x, k| if (x > n[best]) {
        best = k;
    };
    return cands[best];
}

pub fn csv(a: std.mem.Allocator, bruto: []const u8) Erro!Tabela {
    const s = try paraUtf8(a, bruto);
    const sep = separador(s);
    var linhas: std.ArrayList([]const []const u8) = .empty;
    var linha: std.ArrayList([]const u8) = .empty;
    var t: Tabela = .{};
    var i: usize = 0;
    while (i < s.len) {
        // Um campo.
        var campo: []const u8 = undefined;
        if (s[i] == '"') {
            var out: std.ArrayList(u8) = .empty;
            i += 1;
            while (i < s.len) : (i += 1) {
                if (s[i] == '"') {
                    if (i + 1 < s.len and s[i + 1] == '"') i += 1 else break;
                }
                if (out.items.len < max_celula + 4) try out.append(a, s[i]);
            }
            i = @min(i + 1, s.len);
            // O que vier colado depois das aspas fechadas, até o separador.
            while (i < s.len and s[i] != sep and s[i] != '\n') : (i += 1) {
                if (s[i] != '\r' and out.items.len < max_celula + 4) try out.append(a, s[i]);
            }
            campo = out.items;
        } else {
            const ini = i;
            while (i < s.len and s[i] != sep and s[i] != '\n') i += 1;
            campo = std.mem.trimEnd(u8, s[ini..i], "\r");
        }
        if (linha.items.len < max_colunas) try linha.append(a, corta(campo, max_celula)) else t.cortada = true;
        const fim = i >= s.len or s[i] == '\n';
        // "a,b," no fim do arquivo ainda tem um campo vazio.
        const vazio_no_fim = !fim and i + 1 == s.len;
        i += 1;
        if (vazio_no_fim and linha.items.len < max_colunas) try linha.append(a, "");
        if (!fim and !vazio_no_fim) continue;
        t.colunas = @max(t.colunas, linha.items.len);
        try linhas.append(a, linha.items);
        linha = .empty;
        if (linhas.items.len >= max_linhas) {
            t.cortada = t.cortada or i < s.len;
            break;
        }
    }
    t.linhas = linhas.items;
    if (t.linhas.len == 0) return error.NaoEPlanilha;
    return t;
}

// --- XML mínimo --------------------------------------------------------------------------------

const Xml = struct {
    s: []const u8,
    i: usize = 0,

    const Peca = union(enum) {
        abre: struct { nome: []const u8, attrs: []const u8, vazia: bool },
        fecha: []const u8,
        texto: []const u8,
    };

    fn next(x: *Xml) ?Peca {
        while (x.i < x.s.len) {
            if (x.s[x.i] != '<') {
                const e = std.mem.indexOfScalarPos(u8, x.s, x.i, '<') orelse x.s.len;
                defer x.i = e;
                return .{ .texto = x.s[x.i..e] };
            }
            const r = x.s[x.i..];
            if (std.mem.startsWith(u8, r, "<!--")) {
                x.i = (std.mem.indexOfPos(u8, x.s, x.i + 4, "-->") orelse return null) + 3;
                continue;
            }
            // DTD: não é lida, e um arquivo que tem uma não vem do Excel.
            if (std.mem.startsWith(u8, r, "<!")) return null;
            const e = std.mem.indexOfScalarPos(u8, x.s, x.i, '>') orelse return null;
            const dentro = x.s[x.i + 1 .. e];
            x.i = e + 1;
            if (dentro.len == 0 or dentro[0] == '?') continue;
            if (dentro[0] == '/') return .{ .fecha = local(std.mem.trim(u8, dentro[1..], " \t\r\n")) };
            const vazia = dentro[dentro.len - 1] == '/';
            const corpo = if (vazia) dentro[0 .. dentro.len - 1] else dentro;
            const n = std.mem.indexOfAny(u8, corpo, " \t\r\n") orelse corpo.len;
            return .{ .abre = .{ .nome = local(corpo[0..n]), .attrs = corpo[n..], .vazia = vazia } };
        }
        return null;
    }

    /// O nome sem o prefixo ("x:row").
    fn local(s: []const u8) []const u8 {
        return if (std.mem.lastIndexOfScalar(u8, s, ':')) |k| s[k + 1 ..] else s;
    }
};

fn attr(attrs: []const u8, nome: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, attrs, i, '=')) |eq| {
        const n = std.mem.trim(u8, attrs[i..eq], " \t\r\n");
        var q = eq + 1;
        while (q < attrs.len and std.ascii.isWhitespace(attrs[q])) q += 1;
        if (q >= attrs.len or (attrs[q] != '"' and attrs[q] != '\'')) return null;
        const e = std.mem.indexOfScalarPos(u8, attrs, q + 1, attrs[q]) orelse return null;
        if (std.mem.eql(u8, n, nome)) return attrs[q + 1 .. e];
        i = e + 1;
    }
    return null;
}

fn semEntidade(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) error{OutOfMemory}!void {
    var i: usize = 0;
    while (i < s.len) {
        if (out.items.len >= max_celula + 4) return;
        if (s[i] == '&') {
            if (std.mem.indexOfScalarPos(u8, s[0..@min(s.len, i + 12)], i, ';')) |e| {
                const n = s[i + 1 .. e];
                const cp: ?u21 = if (std.mem.eql(u8, n, "amp")) '&' else if (std.mem.eql(u8, n, "lt")) '<' else if (std.mem.eql(u8, n, "gt")) '>' else if (std.mem.eql(u8, n, "quot")) '"' else if (std.mem.eql(u8, n, "apos")) '\'' else if (std.mem.startsWith(u8, n, "#x"))
                    std.fmt.parseInt(u21, n[2..], 16) catch null
                else if (std.mem.startsWith(u8, n, "#")) std.fmt.parseInt(u21, n[1..], 10) catch null else null;
                if (cp) |x| {
                    try poe(a, out, x);
                    i = e + 1;
                    continue;
                }
            }
        }
        try out.append(a, s[i]);
        i += 1;
    }
}

// --- XLSX --------------------------------------------------------------------------------------

pub const Aba = struct { nome: []const u8, caminho: []const u8 };

pub const Pasta = struct {
    a: std.mem.Allocator,
    dados: []const u8,
    entradas: []const zip.Entry,
    abas: []const Aba,
    textos: []const []const u8,
    /// O estilo n mostra data?
    datas: []const bool,
    antes1904: bool,

    pub fn abrir(a: std.mem.Allocator, dados: []const u8) Erro!Pasta {
        const eocd = zip.findEocd(dados[dados.len - @min(dados.len, zip.tail_max) ..]) catch return error.NaoEPlanilha;
        const fim = @as(u64, eocd.cd_offset) + eocd.cd_size;
        if (fim > dados.len) return error.NaoEPlanilha;
        const entradas = zip.parseCentral(a, dados[eocd.cd_offset..@intCast(fim)], eocd.entries) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NaoEPlanilha;
        var p: Pasta = .{ .a = a, .dados = dados, .entradas = entradas, .abas = &.{}, .textos = &.{}, .datas = &.{}, .antes1904 = false };
        const livro = (try p.parte("xl/workbook.xml")) orelse return error.NaoEPlanilha;
        const rels = (try p.parte("xl/_rels/workbook.xml.rels")) orelse "";
        var abas: std.ArrayList(Aba) = .empty;
        var x: Xml = .{ .s = livro };
        while (x.next()) |t| if (t == .abre) {
            if (std.mem.eql(u8, t.abre.nome, "workbookPr")) {
                const v = attr(t.abre.attrs, "date1904") orelse "0";
                p.antes1904 = std.mem.eql(u8, v, "1") or std.mem.eql(u8, v, "true");
            }
            if (!std.mem.eql(u8, t.abre.nome, "sheet") or abas.items.len >= max_abas) continue;
            var nome: std.ArrayList(u8) = .empty;
            try semEntidade(a, &nome, attr(t.abre.attrs, "name") orelse "");
            const cam = (try alvo(a, rels, attr(t.abre.attrs, "r:id") orelse "")) orelse
                try std.fmt.allocPrint(a, "xl/worksheets/sheet{d}.xml", .{abas.items.len + 1});
            try abas.append(a, .{ .nome = nome.items, .caminho = cam });
        };
        if (abas.items.len == 0) return error.NaoEPlanilha;
        p.abas = abas.items;
        if (try p.parte("xl/sharedStrings.xml")) |s| p.textos = try textosDe(a, s);
        if (try p.parte("xl/styles.xml")) |s| p.datas = try datasDe(a, s);
        return p;
    }

    /// Uma parte do pacote, descomprimida.
    fn parte(p: *const Pasta, nome: []const u8) Erro!?[]const u8 {
        const e = for (p.entradas) |e| {
            if (std.mem.eql(u8, e.name, nome)) break e;
        } else return null;
        if (e.size > max_parte) return error.GrandeDemais;
        if (e.local_offset >= p.dados.len) return error.NaoEPlanilha;
        const daqui = p.dados[e.local_offset..];
        const ini = zip.localDataStart(daqui) orelse return error.NaoEPlanilha;
        if (ini > daqui.len) return error.NaoEPlanilha;
        var junta: Junta = .{ .a = p.a };
        _ = zip.extract(e, daqui[ini..], .{ .ctx = &junta, .write = Junta.write }, max_parte) catch |err| return switch (err) {
            error.TooBig => error.GrandeDemais,
            else => error.NaoEPlanilha,
        };
        return junta.out.items;
    }

    pub fn aba(p: *const Pasta, n: usize) Erro!Tabela {
        if (n >= p.abas.len) return error.NaoEPlanilha;
        const s = (try p.parte(p.abas[n].caminho)) orelse return error.NaoEPlanilha;
        return p.folha(s);
    }

    fn folha(p: *const Pasta, s: []const u8) Erro!Tabela {
        const a = p.a;
        var t: Tabela = .{};
        var linhas: std.ArrayList([]const []const u8) = .empty;
        var linha: std.ArrayList([]const u8) = .empty;
        var x: Xml = .{ .s = s };
        var texto: std.ArrayList(u8) = .empty;
        var tipo: []const u8 = "";
        var estilo: usize = 0;
        var col: usize = 0;
        var prox_linha: usize = 0;
        var lendo = false;
        var fonetico = false;
        while (x.next()) |pc| switch (pc) {
            .abre => |e| {
                if (std.mem.eql(u8, e.nome, "row")) {
                    // Linhas vazias não vêm no arquivo: o número diz onde esta fica.
                    const n = std.fmt.parseInt(usize, attr(e.attrs, "r") orelse "", 10) catch linhas.items.len + 1;
                    prox_linha = if (n > linhas.items.len) n - 1 else linhas.items.len;
                    if (prox_linha >= max_linhas) {
                        t.cortada = true;
                        break;
                    }
                    linha = .empty;
                    col = 0;
                    if (e.vazia) continue;
                } else if (std.mem.eql(u8, e.nome, "c")) {
                    if (coluna(attr(e.attrs, "r") orelse "")) |n| col = n;
                    tipo = attr(e.attrs, "t") orelse "";
                    estilo = std.fmt.parseInt(usize, attr(e.attrs, "s") orelse "0", 10) catch 0;
                    texto = .empty;
                    if (e.vazia) col +|= 1;
                } else if (std.mem.eql(u8, e.nome, "rPh")) {
                    fonetico = !e.vazia;
                } else if (std.mem.eql(u8, e.nome, "v") or std.mem.eql(u8, e.nome, "t")) lendo = !e.vazia and !fonetico;
            },
            .texto => |tx| if (lendo) try semEntidade(a, &texto, tx),
            .fecha => |nome| {
                if (std.mem.eql(u8, nome, "v") or std.mem.eql(u8, nome, "t")) {
                    lendo = false;
                } else if (std.mem.eql(u8, nome, "rPh")) {
                    fonetico = false;
                } else if (std.mem.eql(u8, nome, "c")) {
                    if (col < max_colunas) {
                        while (linha.items.len < col) try linha.append(a, "");
                        const v = try p.valor(tipo, estilo, texto.items);
                        if (linha.items.len == col) try linha.append(a, v);
                    } else t.cortada = true;
                    col +|= 1;
                } else if (std.mem.eql(u8, nome, "row")) {
                    while (linhas.items.len < prox_linha) try linhas.append(a, &.{});
                    try linhas.append(a, linha.items);
                    t.colunas = @max(t.colunas, linha.items.len);
                } else if (std.mem.eql(u8, nome, "sheetData")) break;
            },
        };
        t.linhas = linhas.items;
        return t;
    }

    fn valor(p: *const Pasta, tipo: []const u8, estilo: usize, v: []const u8) Erro![]const u8 {
        if (std.mem.eql(u8, tipo, "s")) {
            const n = std.fmt.parseInt(usize, v, 10) catch return "";
            return if (n < p.textos.len) p.textos[n] else "";
        }
        if (std.mem.eql(u8, tipo, "b")) return if (std.mem.eql(u8, v, "1")) "TRUE" else "FALSE";
        if (tipo.len > 0 and !std.mem.eql(u8, tipo, "n")) return corta(v, max_celula);
        const x = std.fmt.parseFloat(f64, v) catch return corta(v, max_celula);
        if (estilo < p.datas.len and p.datas[estilo]) if (try data(p.a, x, p.antes1904)) |d| return d;
        // "0.30000000000000004" → "0.3", como o Excel mostra.
        if (v.len > 16 and @abs(x) < 1e15) {
            const r = @round(x * 1e10) / 1e10;
            return std.fmt.allocPrint(p.a, "{d}", .{r});
        }
        return corta(v, max_celula);
    }
};

const Junta = struct {
    a: std.mem.Allocator,
    out: std.ArrayList(u8) = .empty,
    fn write(ud: *anyopaque, b: []const u8) bool {
        const j: *Junta = @ptrCast(@alignCast(ud));
        j.out.appendSlice(j.a, b) catch return false;
        return true;
    }
};

/// "BC12" → 54.
fn coluna(r: []const u8) ?usize {
    var n: usize = 0;
    var k: usize = 0;
    while (k < r.len and k < 4 and std.ascii.isUpper(r[k])) : (k += 1) n = n * 26 + (r[k] - 'A' + 1);
    return if (k == 0) null else n - 1;
}

fn alvo(a: std.mem.Allocator, rels: []const u8, id: []const u8) Erro!?[]const u8 {
    if (id.len == 0) return null;
    var x: Xml = .{ .s = rels };
    while (x.next()) |t| if (t == .abre and std.mem.eql(u8, t.abre.nome, "Relationship")) {
        if (!std.mem.eql(u8, attr(t.abre.attrs, "Id") orelse "", id)) continue;
        const v = attr(t.abre.attrs, "Target") orelse return null;
        // Só procura uma entrada deste mesmo zip com esse nome: não há caminho a escapar.
        return if (std.mem.startsWith(u8, v, "/")) v[1..] else try std.fmt.allocPrint(a, "xl/{s}", .{v});
    };
    return null;
}

fn textosDe(a: std.mem.Allocator, s: []const u8) Erro![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var cur: std.ArrayList(u8) = .empty;
    var x: Xml = .{ .s = s };
    var lendo = false;
    var fonetico = false;
    while (x.next()) |t| switch (t) {
        .abre => |e| {
            if (std.mem.eql(u8, e.nome, "si")) {
                cur = .empty;
                if (out.items.len >= max_textos) return error.GrandeDemais;
                if (e.vazia) try out.append(a, "");
            } else if (std.mem.eql(u8, e.nome, "rPh")) fonetico = !e.vazia else if (std.mem.eql(u8, e.nome, "t")) lendo = !e.vazia and !fonetico;
        },
        .texto => |v| if (lendo) try semEntidade(a, &cur, v),
        .fecha => |n| {
            if (std.mem.eql(u8, n, "t")) lendo = false else if (std.mem.eql(u8, n, "rPh")) fonetico = false else if (std.mem.eql(u8, n, "si")) try out.append(a, corta(cur.items, max_celula));
        },
    };
    return out.items;
}

fn datasDe(a: std.mem.Allocator, s: []const u8) Erro![]const bool {
    var out: std.ArrayList(bool) = .empty;
    var fmts: std.ArrayList(u32) = .empty;
    var x: Xml = .{ .s = s };
    var xfs = false;
    while (x.next()) |t| switch (t) {
        .abre => |e| {
            if (std.mem.eql(u8, e.nome, "numFmt")) {
                const id = std.fmt.parseInt(u32, attr(e.attrs, "numFmtId") orelse "", 10) catch continue;
                if (formatoData(attr(e.attrs, "formatCode") orelse "") and fmts.items.len < 1000) try fmts.append(a, id);
            } else if (std.mem.eql(u8, e.nome, "cellXfs")) xfs = !e.vazia else if (xfs and std.mem.eql(u8, e.nome, "xf") and out.items.len < 65536) {
                const id = std.fmt.parseInt(u32, attr(e.attrs, "numFmtId") orelse "0", 10) catch 0;
                try out.append(a, (id >= 14 and id <= 22) or (id >= 45 and id <= 47) or std.mem.indexOfScalar(u32, fmts.items, id) != null);
            }
        },
        .fecha => |n| if (std.mem.eql(u8, n, "cellXfs")) {
            xfs = false;
        },
        .texto => {},
    };
    return out.items;
}

/// "dd/mm/yyyy" é data; "#,##0.00 [Red]" e "\"dias\" 0" não.
fn formatoData(f: []const u8) bool {
    var i: usize = 0;
    while (i < f.len) : (i += 1) switch (f[i]) {
        '"' => i = std.mem.indexOfScalarPos(u8, f, i + 1, '"') orelse return false,
        '&' => i = if (std.mem.startsWith(u8, f[i..], "&quot;")) (std.mem.indexOfPos(u8, f, i + 6, "&quot;") orelse return false) + 5 else i,
        '[' => i = std.mem.indexOfScalarPos(u8, f, i, ']') orelse return false,
        '\\' => i += 1,
        'y', 'd', 'h', 'Y', 'D', 'H' => return true,
        else => {},
    };
    return false;
}

/// O número de dias do Excel como "2026-12-24", "2026-12-24 18:30" ou "18:30".
fn data(a: std.mem.Allocator, v: f64, antes1904: bool) error{OutOfMemory}!?[]const u8 {
    if (!(v >= 0) or v > 2_958_465) return null;
    const minutos: i64 = @intFromFloat(@round(v * 1440));
    const dia = @divFloor(minutos, 1440);
    const m = @mod(minutos, 1440);
    const h: u32 = @intCast(@divFloor(m, 60));
    const mi: u32 = @intCast(@mod(m, 60));
    if (dia == 0 and !antes1904) return try std.fmt.allocPrint(a, "{d:0>2}:{d:0>2}", .{ h, mi });
    // Dias desde 1970 (o Excel acha que 1900 foi bissexto: antes de março de 1900 erra um dia).
    const z = dia + 719468 - @as(i64, if (antes1904) 24107 else 25569);
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d: u32 = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1);
    const mes: u32 = @intCast(if (mp < 10) mp + 3 else mp - 9);
    const ano: u32 = @intCast(yoe + era * 400 + @as(i64, if (mes <= 2) 1 else 0));
    if (m == 0) return try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}", .{ ano, mes, d });
    return try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{ ano, mes, d, h, mi });
}

/// A tabela como o Excel cola: colunas com Tab, e aspas só onde a célula tem Tab, aspas ou
/// quebra de linha. Uma célula que o Excel leria como fórmula ("=CMD|…", "@SUM(…)") ganha um
/// apóstrofo e cola como texto: o arquivo é de outra pessoa, e a fórmula rodaria no Excel de
/// quem colou. Número com sinal continua número.
pub fn tsv(a: std.mem.Allocator, t: Tabela) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    for (t.linhas) |l| {
        for (l, 0..) |cel, i| {
            if (i > 0) try out.append(a, '\t');
            const f = formula(cel);
            if (std.mem.indexOfAny(u8, cel, "\t\"\n\r") == null) {
                if (f) try out.append(a, '\'');
                try out.appendSlice(a, cel);
                continue;
            }
            try out.append(a, '"');
            if (f) try out.append(a, '\'');
            for (cel) |ch| {
                if (ch == '"') try out.append(a, '"');
                try out.append(a, ch);
            }
            try out.append(a, '"');
        }
        try out.append(a, '\n');
    }
    return out.toOwnedSlice(a);
}

/// O Excel leria como fórmula? (Os espaços e controles do começo não disfarçam.)
pub fn formula(cel: []const u8) bool {
    var i: usize = 0;
    while (i < cel.len and cel[i] <= ' ') i += 1;
    // O "=" largo dos teclados japoneses também conta.
    for ([_][]const u8{ "\u{FF1D}", "\u{FF0B}", "\u{FF0D}", "\u{FF20}" }) |l| if (std.mem.startsWith(u8, cel[i..], l)) return true;
    if (i == cel.len or std.mem.indexOfScalar(u8, "=+-@", cel[i]) == null) return false;
    if (cel[i] == '=' or cel[i] == '@') return true;
    return std.mem.indexOfNone(u8, cel[i + 1 ..], "0123456789.,% ") != null;
}

const T = std.testing;

test "planilha: fórmula de outra pessoa cola no Excel como texto" {
    const linha = [_][]const u8{ "=1+1", "@SUM(A1)", "+cmd|' /C calc'!A0", "-1,50", "+12%", " =1", "-2+3", "oi", "=\"a\"", "\t=1", "\u{FF1D}1" };
    const t = try tsv(T.allocator, .{ .linhas = &.{&linha}, .colunas = linha.len });
    defer T.allocator.free(t);
    try T.expectEqualStrings("'=1+1\t'@SUM(A1)\t'+cmd|' /C calc'!A0\t-1,50\t+12%\t' =1\t'-2+3\toi\t\"'=\"\"a\"\"\"\t\"'\t=1\"\t'\u{FF1D}1\n", t);
}

fn esperaLinhas(t: Tabela, quer: []const []const []const u8) !void {
    try T.expectEqual(quer.len, t.linhas.len);
    for (quer, t.linhas) |q, l| {
        try T.expectEqual(q.len, l.len);
        for (q, l) |x, y| try T.expectEqualStrings(x, y);
    }
}

test "planilha: csv com aspas, ponto e vírgula, Latin-1 e UTF-16" {
    var ar = std.heap.ArenaAllocator.init(T.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try esperaLinhas(try csv(a, "a,b\r\n\"x, \"\"y\"\"\nz\",2\r\n"), &.{ &.{ "a", "b" }, &.{ "x, \"y\"\nz", "2" } });
    try esperaLinhas(try csv(a, "nome;pre\xE7o\nma\xE7\xE3;1,50"), &.{ &.{ "nome", "preço" }, &.{ "maçã", "1,50" } });
    try esperaLinhas(try csv(a, "\xFF\xFEa\x00\t\x00\xE7\x00"), &.{&.{ "a", "ç" }});
    try esperaLinhas(try csv(a, "\xEF\xBB\xBFa,b,"), &.{&.{ "a", "b", "" }});
    try T.expectError(error.NaoEPlanilha, csv(a, ""));
    const volta = try tsv(a, try csv(a, "a,\"b\tc\"\nd,\"e\"\"f\""));
    try T.expectEqualStrings("a\t\"b\tc\"\nd\t\"e\"\"f\"\n", volta);
}

fn pastaTeste(a: std.mem.Allocator) Pasta {
    return .{ .a = a, .dados = "", .entradas = &.{}, .abas = &.{}, .textos = &.{ "oi", "R$ & cia" }, .datas = &.{ false, true }, .antes1904 = false };
}

test "planilha: a folha do xlsx com buracos, data, booleano e fórmula" {
    var ar = std.heap.ArenaAllocator.init(T.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const p = pastaTeste(a);
    const t = try p.folha(
        \\<?xml version="1.0"?><worksheet xmlns:x="u"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>
        \\<row r="3"><c r="A3" s="1"><v>46380</v></c><c r="B3" t="b"><v>1</v></c><c r="C3"><f>SUM(A1:A2)</f><v>0.30000000000000004</v></c><c r="D3" t="inlineStr"><is><t>a&lt;b&#233;</t></is></c><c r="E3" s="1"><v>0.75</v></c></row></sheetData></worksheet>
    );
    try esperaLinhas(t, &.{ &.{ "oi", "", "R$ & cia" }, &.{}, &.{ "2026-12-24", "TRUE", "0.3", "a<bé", "18:00" } });
    try T.expect(formatoData("dd/mm/yyyy") and formatoData("h:mm") and !formatoData("#,##0.00\\ \"dias\"") and !formatoData("[Red]0"));
    // Uma linha lá longe não reserva memória até ela.
    const longe = try p.folha("<sheetData><row r=\"999999999\"><c r=\"A1\"><v>1</v></c></row></sheetData>");
    try T.expect(longe.cortada and longe.linhas.len == 0);
    const larga = try p.folha("<sheetData><row><c r=\"ZZZZ1\"><v>1</v></c></row></sheetData>");
    try T.expect(larga.cortada);
}

test "planilha: lixo não derruba nem trava" {
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    const base = "<sst><si><t>a</t></si><row r=\"2\"><c r=\"B2\" t=\"s\" s=\"1\"><v>1&#x;&amp;</v></c></row><!-- --><numFmt numFmtId=\"9\" formatCode=\"&quot;d\"/><cellXfs><xf/></cellXfs>";
    for (0..4000) |_| {
        var ar = std.heap.ArenaAllocator.init(T.allocator);
        defer ar.deinit();
        const a = ar.allocator();
        var b: [base.len]u8 = base.*;
        for (0..r.uintLessThan(usize, 12)) |_| b[r.uintLessThan(usize, b.len)] = if (r.boolean()) r.int(u8) else "<>&\"/=;,\n"[r.uintLessThan(usize, 9)];
        const s = b[0..r.uintAtMost(usize, b.len)];
        _ = csv(a, s) catch {};
        _ = try pastaTeste(a).folha(s);
        _ = try textosDe(a, s);
        _ = try datasDe(a, s);
        _ = Pasta.abrir(a, s) catch {};
    }
}

test "planilha: um .xlsx inteiro, com as abas pela ordem do livro" {
    const hex =
        "504b0304140000000800db92985d3773a8ed520000007e0000000f000000786c2f776f726b626f6f6b2e786d6cb329cf2fca4ecacfcfb6b329ce484d" ++
        "2d2986d20a7989b9a9b64a61a9792989c50a6a89b905d60ac999894a0a6059cf145b2543258522ab4c20a3c833c55c491f559f4b7e663192bc11485e" ++
        "1f66813edc4e00504b0304140000000800db92985d7c996d234a000000890000001a000000786c2f5f72656c732f776f726b626f6f6b2e786d6c2e72" ++
        "656c73b3094acd492cc9cccf2bcec82c28b6b341e62a78a6d82a1579a6182929842416a5a796d82ae957e4e897e717651767a4a69614eb27e955e4e6" ++
        "28e963d7668ed086a42511a6451fd56600504b0304140000000800db92985de18d5409300000004d00000014000000786c2f73686172656453747269" ++
        "6e67732e786d6cb3292e2eb1b329ceb4b329b10b28ca4f292dc9b7d1078ae8838440b80822930a112d820a1c5e9e0f17002bd507990300504b030414" ++
        "0000000800db92985d004bf1b9490000007700000013000000786c2f776f726b7368656574732f612e786d6cb329cf2fca2ece484d2db1b301532e89" ++
        "2589763645f9e50a45b64a864a7636c92086a3a1924289ad5231905f666760a35f6667a39f0c957342963384cbe903cd00924886ea23ec0200504b03" ++
        "04140000000800db92985d6bd03c643a0000005500000013000000786c2f776f726b7368656574732f622e786d6cb329cf2fca2ece484d2db1b30153" ++
        "2e892589763645f9e50a45b64a864a7636c9208623885566676ea35f6667a39f0cc440154012498b3ec22400504b01021403140000000800db92985d" ++
        "3773a8ed520000007e0000000f0000000000000000000000800100000000786c2f776f726b626f6f6b2e786d6c504b01021403140000000800db9298" ++
        "5d7c996d234a000000890000001a000000000000000000000080017f000000786c2f5f72656c732f776f726b626f6f6b2e786d6c2e72656c73504b01" ++
        "021403140000000800db92985de18d5409300000004d000000140000000000000000000000800101010000786c2f736861726564537472696e67732e" ++
        "786d6c504b01021403140000000800db92985d004bf1b94900000077000000130000000000000000000000800163010000786c2f776f726b73686565" ++
        "74732f612e786d6c504b01021403140000000800db92985d6bd03c643a000000550000001300000000000000000000008001dd010000786c2f776f72" ++
        "6b7368656574732f622e786d6c504b0506000000000500050049010000480200000000";
    var dados: [hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&dados, hex);
    var ar = std.heap.ArenaAllocator.init(T.allocator);
    defer ar.deinit();
    const p = try Pasta.abrir(ar.allocator(), &dados);
    try T.expectEqual(@as(usize, 2), p.abas.len);
    try T.expectEqualStrings("Vendas & cia", p.abas[0].nome);
    try esperaLinhas(try p.aba(0), &.{&.{ "Produto", "Preço" }});
    try esperaLinhas(try p.aba(1), &.{&.{"7"}});
    // Cada byte trocado: ou abre, ou diz que não é planilha.
    var prng = std.Random.DefaultPrng.init(3);
    for (0..dados.len) |i| {
        var ruim = dados;
        ruim[i] = prng.random().int(u8);
        var ar2 = std.heap.ArenaAllocator.init(T.allocator);
        defer ar2.deinit();
        const q = Pasta.abrir(ar2.allocator(), &ruim) catch continue;
        for (0..q.abas.len) |k| _ = q.aba(k) catch {};
    }
}
