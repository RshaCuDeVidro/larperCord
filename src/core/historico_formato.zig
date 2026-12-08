//! O formato dos históricos em disco (core/historico_perfis.zig, core/historico_calls.zig):
//! binário simples e little-endian, como o cache de mensagens (core/cache_format.zig), mas
//! feito para crescer só no fim. Sem dependência nenhuma.
//!
//!   assinatura (4 bytes, com a versão: "LPH1", "LCH1")
//!   registros, um atrás do outro:
//!     u32 tamanho do conteúdo
//!     u32 CRC-32 do conteúdo
//!     conteúdo (quem usa decide; texto = u8 tamanho + bytes)
//!
//! A leitura confere cada tamanho contra o que sobrou do arquivo e o CRC de cada
//! registro. O último registro cortado no meio (o app caiu gravando) é ignorado; um
//! tamanho absurdo ou um CRC errado param a leitura ali (`Leitor.estragado`). O que vem
//! antes disso é o pedaço bom (`Leitor.bom`): antes de gravar de novo no fim, quem grava
//! corta o arquivo nesse ponto, senão o registro novo ficaria grudado no pedaço quebrado.
const std = @import("std");

/// Um registro não passa disso (bem acima do maior que os históricos gravam).
pub const max_registro: u32 = 4096;
pub const cab_registro = 8;

pub fn crc(b: []const u8) u32 {
    return std.hash.Crc32.hash(b);
}

/// Põe um registro no fim de `out` (o conteúdo já montado).
pub fn registro(out: *std.ArrayList(u8), gpa: std.mem.Allocator, conteudo: []const u8) !void {
    std.debug.assert(conteudo.len <= max_registro);
    var cab: [cab_registro]u8 = undefined;
    std.mem.writeInt(u32, cab[0..4], @intCast(conteudo.len), .little);
    std.mem.writeInt(u32, cab[4..8], crc(conteudo), .little);
    try out.appendSlice(gpa, &cab);
    try out.appendSlice(gpa, conteudo);
}

/// Monta o conteúdo de um registro num buffer fixo (sem alocar): quem chama confere `ok`
/// no fim (passou do buffer = não grava).
pub const Escrita = struct {
    buf: []u8,
    n: usize = 0,
    ok: bool = true,

    pub fn int(e: *Escrita, comptime T: type, v: T) void {
        if (!e.ok or e.buf.len - e.n < @sizeOf(T)) {
            e.ok = false;
            return;
        }
        std.mem.writeInt(T, e.buf[e.n..][0..@sizeOf(T)], v, .little);
        e.n += @sizeOf(T);
    }

    /// Texto curto: u8 tamanho + bytes, cortado em 255 bytes sem partir um caractere.
    pub fn str(e: *Escrita, s_in: []const u8) void {
        const s = cortar(s_in, 255);
        if (!e.ok or e.buf.len - e.n < 1 + s.len) {
            e.ok = false;
            return;
        }
        e.buf[e.n] = @intCast(s.len);
        @memcpy(e.buf[e.n + 1 ..][0..s.len], s);
        e.n += 1 + s.len;
    }

    pub fn bytes(e: *const Escrita) ?[]const u8 {
        return if (e.ok) e.buf[0..e.n] else null;
    }
};

/// Até `max` bytes, sem cortar um caractere UTF-8 pela metade.
pub fn cortar(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var n = max;
    while (n > 0 and s[n] & 0xC0 == 0x80) n -= 1;
    return s[0..n];
}

/// Lê o conteúdo de um registro. Cada leitura confere o que sobrou: erro = registro
/// estragado (quem lê pula ele).
pub const Leitura = struct {
    b: []const u8,
    i: usize = 0,

    fn need(r: *Leitura, n: usize) ![]const u8 {
        if (n > r.b.len - r.i) return error.Estragado;
        const s = r.b[r.i .. r.i + n];
        r.i += n;
        return s;
    }

    pub fn int(r: *Leitura, comptime T: type) !T {
        const s = try r.need(@sizeOf(T));
        return std.mem.readInt(T, s[0..@sizeOf(T)], .little);
    }

    /// Fatia do próprio buffer (sem copiar).
    pub fn str(r: *Leitura) ![]const u8 {
        const n = (try r.need(1))[0];
        return r.need(n);
    }
};

/// Anda pelos registros de um arquivo inteiro na memória.
pub const Leitor = struct {
    b: []const u8,
    i: usize,
    /// Onde termina o último registro inteiro e conferido (o arquivo pode ser cortado aqui).
    bom: usize,
    /// Um tamanho impossível ou um CRC errado parou a leitura antes do fim.
    estragado: bool = false,
    /// O último registro estava cortado no meio (gravação interrompida).
    cortado: bool = false,

    /// null: a assinatura não é esta (arquivo de outra coisa, ou de outra versão).
    pub fn abrir(b: []const u8, magic: *const [4]u8) ?Leitor {
        if (b.len < 4 or !std.mem.eql(u8, b[0..4], magic)) return null;
        return .{ .b = b, .i = 4, .bom = 4 };
    }

    /// O conteúdo do próximo registro, ou null no fim (ou no estrago).
    pub fn proximo(l: *Leitor) ?[]const u8 {
        if (l.estragado) return null;
        const resta = l.b.len - l.i;
        if (resta == 0) return null;
        if (resta < cab_registro) {
            l.cortado = true;
            return null;
        }
        const n = std.mem.readInt(u32, l.b[l.i..][0..4], .little);
        const sum = std.mem.readInt(u32, l.b[l.i + 4 ..][0..4], .little);
        if (n > max_registro) {
            l.estragado = true;
            return null;
        }
        if (n > resta - cab_registro) {
            l.cortado = true;
            return null;
        }
        const c = l.b[l.i + cab_registro ..][0..n];
        if (crc(c) != sum) {
            l.estragado = true;
            return null;
        }
        l.i += cab_registro + n;
        l.bom = l.i;
        return c;
    }

    /// Lê até o fim (ou até o estrago) só para saber onde o pedaço bom termina.
    pub fn ateOFim(l: *Leitor) void {
        while (l.proximo()) |_| {}
    }
};

/// Onde o arquivo pode ser cortado para crescer de novo sem estrago: o fim do último
/// registro bom. 0 = nem a assinatura é esta (o arquivo começa do zero).
pub fn pedacoBom(b: []const u8, magic: *const [4]u8) usize {
    var l = Leitor.abrir(b, magic) orelse return 0;
    l.ateOFim();
    return l.bom;
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

fn montar(gpa: std.mem.Allocator, magic: *const [4]u8, conteudos: []const []const u8) !std.ArrayList(u8) {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(gpa, magic);
    for (conteudos) |c| try registro(&out, gpa, c);
    return out;
}

test "histórico formato: ida e volta dos registros" {
    const gpa = tt.allocator;
    var out = try montar(gpa, "LPH1", &.{ "abc", "", "um registro maior com acentuação" });
    defer out.deinit(gpa);
    var l = Leitor.abrir(out.items, "LPH1").?;
    try tt.expectEqualStrings("abc", l.proximo().?);
    try tt.expectEqualStrings("", l.proximo().?);
    try tt.expectEqualStrings("um registro maior com acentuação", l.proximo().?);
    try tt.expect(l.proximo() == null);
    try tt.expect(!l.estragado and !l.cortado);
    try tt.expectEqual(out.items.len, l.bom);
    // Outra assinatura (outra versão, outro arquivo): nada.
    try tt.expect(Leitor.abrir(out.items, "LCH1") == null);
    try tt.expect(Leitor.abrir("LP", "LPH1") == null);
}

test "histórico formato: o último registro cortado é ignorado" {
    const gpa = tt.allocator;
    var out = try montar(gpa, "LCH1", &.{ "primeiro", "segundo" });
    defer out.deinit(gpa);
    const inteiro = out.items.len;
    // Cada corte possível do segundo registro: o primeiro continua lá, o resto some.
    const fim_primeiro = 4 + cab_registro + "primeiro".len;
    var corte = fim_primeiro + 1;
    while (corte < inteiro) : (corte += 1) {
        var l = Leitor.abrir(out.items[0..corte], "LCH1").?;
        try tt.expectEqualStrings("primeiro", l.proximo().?);
        try tt.expect(l.proximo() == null);
        try tt.expect(l.cortado and !l.estragado);
        try tt.expectEqual(fim_primeiro, l.bom);
        try tt.expectEqual(fim_primeiro, pedacoBom(out.items[0..corte], "LCH1"));
    }
}

test "histórico formato: tamanho estragado e CRC errado param a leitura" {
    const gpa = tt.allocator;
    var out = try montar(gpa, "LPH1", &.{ "bom", "ruim", "depois" });
    defer out.deinit(gpa);
    const fim_bom = 4 + cab_registro + 3;
    // Um tamanho maior que o permitido no segundo registro.
    {
        const copia = try gpa.dupe(u8, out.items);
        defer gpa.free(copia);
        std.mem.writeInt(u32, copia[fim_bom..][0..4], max_registro + 1, .little);
        var l = Leitor.abrir(copia, "LPH1").?;
        try tt.expectEqualStrings("bom", l.proximo().?);
        try tt.expect(l.proximo() == null);
        try tt.expect(l.estragado);
        try tt.expectEqual(fim_bom, l.bom);
    }
    // Um tamanho que passa do fim do arquivo: o mesmo que cortado (não lê fora).
    {
        const copia = try gpa.dupe(u8, out.items);
        defer gpa.free(copia);
        std.mem.writeInt(u32, copia[fim_bom..][0..4], 4000, .little);
        var l = Leitor.abrir(copia, "LPH1").?;
        _ = l.proximo();
        try tt.expect(l.proximo() == null);
        try tt.expectEqual(fim_bom, l.bom);
    }
    // Um byte trocado no conteúdo: o CRC pega.
    {
        const copia = try gpa.dupe(u8, out.items);
        defer gpa.free(copia);
        copia[fim_bom + cab_registro] ^= 0x20;
        var l = Leitor.abrir(copia, "LPH1").?;
        _ = l.proximo();
        try tt.expect(l.proximo() == null);
        try tt.expect(l.estragado);
        try tt.expectEqual(fim_bom, pedacoBom(copia, "LPH1"));
    }
}

test "histórico formato: escrita e leitura do conteúdo, texto cortado sem partir caractere" {
    var buf: [64]u8 = undefined;
    var e: Escrita = .{ .buf = &buf };
    e.int(u64, 0x1122334455667788);
    e.str("olá");
    e.int(i64, -5);
    var r: Leitura = .{ .b = e.bytes().? };
    try tt.expectEqual(@as(u64, 0x1122334455667788), try r.int(u64));
    try tt.expectEqualStrings("olá", try r.str());
    try tt.expectEqual(@as(i64, -5), try r.int(i64));
    try tt.expectError(error.Estragado, r.int(u8));
    // Não cabe: a escrita inteira vale nada.
    var pouco: [4]u8 = undefined;
    var e2: Escrita = .{ .buf = &pouco };
    e2.int(u64, 1);
    try tt.expect(e2.bytes() == null);
    // 255 bytes no máximo, sem cortar o "é" (2 bytes) no meio.
    var longo: [256]u8 = undefined;
    @memset(longo[0..254], 'a');
    @memcpy(longo[254..256], "é");
    try tt.expectEqual(@as(usize, 254), cortar(&longo, 255).len);
}
