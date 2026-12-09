//! O pacote de sons num arquivo só (Configurações → Notificações → Sons → Exportar e
//! Importar): um .zip comum, que abre em qualquer programa, com `pack.kdl` (o que cada
//! som usa: um embutido ou um arquivo, e o volume) e os arquivos da pessoa ao lado. Sai
//! guardado, sem compressão (WAV e Opus quase não comprimem); na volta, deflate também
//! vale (um zip refeito em outro programa).
//!
//!     // larperCord: sound pack
//!     sound-pack version=1 name="Meu pacote"
//!     sound "join" variant="pluck" volume=100
//!     sound "ring" file="ring.ogg" volume=80
//!
//! Só a conta, sem disco nem SDL (testado em `zig build test`): quem confere o áudio, lê
//! e grava é ui/sons_pacote.zig.
const std = @import("std");
const sons = @import("sons.zig");
const zip = @import("zip.zig");
const kdl = @import("../theme/kdl.zig");
const filtros = @import("filtros.zig");

pub const manifesto = "pack.kdl";
pub const versao = 1;
/// O maior pacote aceito (um arquivo de 2 MB por som, com folga).
pub const max_pacote = 32 * 1024 * 1024;
const max_manifesto = 64 * 1024;

pub const Som = struct {
    variante: sons.Variant,
    volume: u8 = 100,
    /// Com `variante == .custom`: o nome dentro do zip e os bytes do arquivo.
    arquivo: []const u8 = "",
    dados: []const u8 = &.{},
};

pub const Pacote = struct {
    nome: []const u8 = "",
    /// Por evento (core/sons.zig Event); null: o pacote não diz (fica como está).
    sons: [sons.Event.count]?Som = @splat(null),
};

pub const Erro = error{
    /// Não é um .zip (ou é um que o app não abre: zip64, senha).
    NaoZip,
    /// Não tem o `pack.kdl`, ou ele não é um pacote de sons.
    SemManifesto,
    /// De uma versão mais nova do formato.
    Versao,
    /// Um arquivo que o `pack.kdl` cita não está no zip, ou está estragado.
    Faltando,
    /// Grande demais (o pacote ou um arquivo dele).
    Grande,
};

/// A extensão do arquivo de um som pelo começo dele (WAV ou Ogg); "bin" se não sabe.
pub fn extensao(dados: []const u8) []const u8 {
    if (dados.len >= 12 and std.mem.eql(u8, dados[0..4], "RIFF") and std.mem.eql(u8, dados[8..12], "WAVE")) return "wav";
    if (dados.len >= 4 and std.mem.eql(u8, dados[0..4], "OggS")) return "ogg";
    return "bin";
}

// --- Escrever ---------------------------------------------------------------------

const Central = struct { nome: []const u8, crc: u32, tam: u32, off: u32 };

/// O .zip inteiro em `out`.
pub fn escrever(gpa: std.mem.Allocator, out: *std.ArrayList(u8), p: Pacote) !void {
    var man: std.ArrayList(u8) = .empty;
    defer man.deinit(gpa);
    try man.appendSlice(gpa, "// larperCord: sound pack\n");
    try man.print(gpa, "sound-pack version={d} name=", .{versao});
    try filtros.quoted(&man, gpa, p.nome);
    try man.append(gpa, '\n');
    var nomes: [sons.Event.count][24]u8 = undefined;
    var arquivos: [sons.Event.count]?[]const u8 = @splat(null);
    for (std.enums.values(sons.Event), 0..) |e, i| {
        const s = p.sons[i] orelse continue;
        try man.print(gpa, "sound \"{s}\"", .{@tagName(e)});
        if (s.variante == .custom and s.dados.len > 0) {
            const nm = std.fmt.bufPrint(&nomes[i], "{s}.{s}", .{ @tagName(e), extensao(s.dados) }) catch unreachable;
            arquivos[i] = nm;
            try man.print(gpa, " file=\"{s}\"", .{nm});
        } else {
            // Um "arquivo" sem arquivo vai como o embutido de começo.
            const v = if (s.variante == .custom) sons.padrao else s.variante;
            try man.print(gpa, " variant=\"{s}\"", .{v.nome()});
        }
        try man.print(gpa, " volume={d}\n", .{s.volume});
    }
    var central: std.ArrayList(Central) = .empty;
    defer central.deinit(gpa);
    try local(gpa, out, &central, manifesto, man.items);
    for (arquivos, 0..) |nm, i| if (nm) |x| try local(gpa, out, &central, x, p.sons[i].?.dados);
    if (out.items.len > max_pacote) return error.Grande;
    const cd_off: u32 = @intCast(out.items.len);
    for (central.items) |e| {
        try int(gpa, out, u32, 0x02014b50);
        try int(gpa, out, u16, 20); // feito por: 2.0
        try int(gpa, out, u16, 20); // precisa de: 2.0
        try int(gpa, out, u16, 0x0800); // nomes em UTF-8
        try int(gpa, out, u16, 0); // guardado
        try int(gpa, out, u16, 0); // hora
        try int(gpa, out, u16, 0x0021); // 1980-01-01
        try int(gpa, out, u32, e.crc);
        try int(gpa, out, u32, e.tam);
        try int(gpa, out, u32, e.tam);
        try int(gpa, out, u16, @intCast(e.nome.len));
        try int(gpa, out, u16, 0);
        try int(gpa, out, u16, 0);
        try int(gpa, out, u16, 0);
        try int(gpa, out, u16, 0);
        try int(gpa, out, u32, 0);
        try int(gpa, out, u32, e.off);
        try out.appendSlice(gpa, e.nome);
    }
    const cd_tam: u32 = @intCast(out.items.len - cd_off);
    try int(gpa, out, u32, 0x06054b50);
    try int(gpa, out, u16, 0);
    try int(gpa, out, u16, 0);
    try int(gpa, out, u16, @intCast(central.items.len));
    try int(gpa, out, u16, @intCast(central.items.len));
    try int(gpa, out, u32, cd_tam);
    try int(gpa, out, u32, cd_off);
    try int(gpa, out, u16, 0);
}

fn local(gpa: std.mem.Allocator, out: *std.ArrayList(u8), central: *std.ArrayList(Central), nome: []const u8, dados: []const u8) !void {
    if (dados.len > max_pacote) return error.Grande;
    const off: u32 = @intCast(out.items.len);
    const crc = std.hash.Crc32.hash(dados);
    try int(gpa, out, u32, 0x04034b50);
    try int(gpa, out, u16, 20);
    try int(gpa, out, u16, 0x0800);
    try int(gpa, out, u16, 0);
    try int(gpa, out, u16, 0);
    try int(gpa, out, u16, 0x0021);
    try int(gpa, out, u32, crc);
    try int(gpa, out, u32, @intCast(dados.len));
    try int(gpa, out, u32, @intCast(dados.len));
    try int(gpa, out, u16, @intCast(nome.len));
    try int(gpa, out, u16, 0);
    try out.appendSlice(gpa, nome);
    try out.appendSlice(gpa, dados);
    try central.append(gpa, .{ .nome = nome, .crc = crc, .tam = @intCast(dados.len), .off = off });
}

fn int(gpa: std.mem.Allocator, out: *std.ArrayList(u8), comptime T: type, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try out.appendSlice(gpa, &b);
}

// --- Ler ----------------------------------------------------------------------------

/// Lê o pacote: textos e bytes na `arena` (quem chama solta tudo junto). `max_arquivo`:
/// o maior arquivo de som aceito.
pub fn ler(arena: std.mem.Allocator, bytes: []const u8, max_arquivo: usize) (Erro || error{OutOfMemory})!Pacote {
    if (bytes.len > max_pacote) return error.Grande;
    const fim = zip.findEocd(bytes) catch return error.NaoZip;
    if (@as(u64, fim.cd_offset) + fim.cd_size > bytes.len) return error.NaoZip;
    const cd = bytes[fim.cd_offset..][0..fim.cd_size];
    const entradas = zip.parseCentral(arena, cd, fim.entries) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NaoZip;
    const man = extrair(arena, bytes, entradas, manifesto, max_manifesto) catch |e| return switch (e) {
        error.Faltando => error.SemManifesto,
        else => e,
    };
    const nos = kdl.parse(arena, man, null) catch return error.SemManifesto;
    var p: Pacote = .{};
    var achou = false;
    for (nos) |*n| {
        if (std.mem.eql(u8, n.name, "sound-pack")) {
            achou = true;
            const v = n.num("version") orelse 1;
            if (v > versao) return error.Versao;
            p.nome = n.str("name") orelse "";
        } else if (std.mem.eql(u8, n.name, "sound")) {
            const nome = (n.arg(0) orelse continue).asString() orelse continue;
            const e = std.meta.stringToEnum(sons.Event, nome) orelse continue;
            var s: Som = .{ .variante = sons.padrao, .volume = @intFromFloat(std.math.clamp(n.num("volume") orelse 100, 0, 200)) };
            if (n.str("file")) |arq| {
                s.variante = .custom;
                s.arquivo = arq;
                s.dados = try extrair(arena, bytes, entradas, arq, max_arquivo);
            } else if (n.str("variant")) |vn| {
                // De uma versão mais nova, com um embutido que esta não tem: o de começo.
                s.variante = sons.Variant.deNome(vn) orelse sons.padrao;
                if (s.variante == .custom) s.variante = sons.padrao;
            }
            p.sons[@backingInt(e)] = s;
        }
    }
    if (!achou) return error.SemManifesto;
    return p;
}

fn extrair(arena: std.mem.Allocator, bytes: []const u8, entradas: []const zip.Entry, nome: []const u8, max: usize) (Erro || error{OutOfMemory})![]const u8 {
    const e = for (entradas) |x| {
        if (std.mem.eql(u8, x.name, nome)) break x;
    } else return error.Faltando;
    if (e.problem() != .none) return error.NaoZip;
    if (e.size > max) return error.Grande;
    if (@as(u64, e.local_offset) + 30 > bytes.len) return error.Faltando;
    const ini = zip.localDataStart(bytes[e.local_offset..]) orelse return error.Faltando;
    if (@as(u64, e.local_offset) + ini + e.comp > bytes.len) return error.Faltando;
    const dados = bytes[e.local_offset + ini ..][0..e.comp];
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(arena, e.size);
    var ctx: Coletor = .{ .gpa = arena, .out = &out };
    _ = zip.extract(e, dados, .{ .ctx = &ctx, .write = Coletor.write }, max) catch |err| return switch (err) {
        error.TooBig => error.Grande,
        else => error.Faltando,
    };
    if (ctx.falhou) return error.OutOfMemory;
    return out.items;
}

const Coletor = struct {
    gpa: std.mem.Allocator,
    out: *std.ArrayList(u8),
    falhou: bool = false,

    fn write(p: *anyopaque, b: []const u8) bool {
        const self: *Coletor = @ptrCast(@alignCast(p));
        self.out.appendSlice(self.gpa, b) catch {
            self.falhou = true;
            return false;
        };
        return true;
    }
};

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

test "pacote de sons: ida e volta pelo .zip" {
    const gpa = t.allocator;
    const wav = "RIFF\x24\x00\x00\x00WAVEfmt " ++ "dados de mentira";
    const ogg: [44]u8 = "OggS".* ++ @as([40]u8, @splat(0));
    var p: Pacote = .{ .nome = "Meu \"pacote\" ç" };
    p.sons[@backingInt(sons.Event.join)] = .{ .variante = .chip, .volume = 80 };
    p.sons[@backingInt(sons.Event.mute)] = .{ .variante = .off };
    p.sons[@backingInt(sons.Event.ring)] = .{ .variante = .custom, .volume = 150, .dados = &ogg };
    p.sons[@backingInt(sons.Event.message)] = .{ .variante = .custom, .dados = wav };
    // "Arquivo" sem os bytes vai como o de começo.
    p.sons[@backingInt(sons.Event.trigger)] = .{ .variante = .custom };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try escrever(gpa, &out, p);

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const back = try ler(arena.allocator(), out.items, 2 * 1024 * 1024);
    try t.expectEqualStrings("Meu \"pacote\" ç", back.nome);
    const j = back.sons[@backingInt(sons.Event.join)].?;
    try t.expectEqual(sons.Variant.chip, j.variante);
    try t.expectEqual(@as(u8, 80), j.volume);
    try t.expectEqual(sons.Variant.off, back.sons[@backingInt(sons.Event.mute)].?.variante);
    const r = back.sons[@backingInt(sons.Event.ring)].?;
    try t.expectEqual(sons.Variant.custom, r.variante);
    try t.expectEqualStrings("ring.ogg", r.arquivo);
    try t.expectEqualSlices(u8, &ogg, r.dados);
    try t.expectEqual(@as(u8, 150), r.volume);
    const m = back.sons[@backingInt(sons.Event.message)].?;
    try t.expectEqualStrings("message.wav", m.arquivo);
    try t.expectEqualSlices(u8, wav, m.dados);
    try t.expectEqual(sons.padrao, back.sons[@backingInt(sons.Event.trigger)].?.variante);
    // O que o pacote não diz fica como está.
    try t.expect(back.sons[@backingInt(sons.Event.leave)] == null);

    // O mesmo zip passa pelo leitor de .zip do app (o que "Ver dentro" usa).
    const fim = try zip.findEocd(out.items);
    try t.expectEqual(@as(u32, 3), fim.entries);
}

test "pacote de sons: o que não é pacote, estragado ou grande demais" {
    const gpa = t.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.NaoZip, ler(a, "isto não é um zip", 1024));
    var p: Pacote = .{ .nome = "x" };
    p.sons[@backingInt(sons.Event.ring)] = .{ .variante = .custom, .dados = "OggS1234567890" };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try escrever(gpa, &out, p);
    // O arquivo do som maior que o aceito.
    try t.expectError(error.Grande, ler(a, out.items, 4));
    // Um byte do som trocado: o CRC não bate.
    const at = std.mem.indexOf(u8, out.items, "OggS1234").?;
    out.items[at + 5] ^= 0xFF;
    try t.expectError(error.Faltando, ler(a, out.items, 1024));
    out.items[at + 5] ^= 0xFF;
    _ = try ler(a, out.items, 1024);
    // Sem o pack.kdl (o nome trocado no diretório central e no cabeçalho local).
    var sem = try gpa.dupe(u8, out.items);
    defer gpa.free(sem);
    var k: usize = 0;
    while (std.mem.indexOfPos(u8, sem, k, manifesto)) |i| : (k = i + 1) sem[i] = 'X';
    try t.expectError(error.SemManifesto, ler(a, sem, 1024));
    // Versão mais nova do formato.
    var z2: std.ArrayList(u8) = .empty;
    defer z2.deinit(gpa);
    var cent: std.ArrayList(Central) = .empty;
    defer cent.deinit(gpa);
    try local(gpa, &z2, &cent, manifesto, "sound-pack version=9\n");
    const cd_off: u32 = @intCast(z2.items.len);
    // O diretório central à mão, como `escrever` faz.
    const e = cent.items[0];
    for ([_]u32{0x02014b50}) |sig| try int(gpa, &z2, u32, sig);
    for ([_]u16{ 20, 20, 0x0800, 0, 0, 0x0021 }) |x| try int(gpa, &z2, u16, x);
    for ([_]u32{ e.crc, e.tam, e.tam }) |x| try int(gpa, &z2, u32, x);
    for ([_]u16{ @intCast(e.nome.len), 0, 0, 0, 0 }) |x| try int(gpa, &z2, u16, x);
    try int(gpa, &z2, u32, 0);
    try int(gpa, &z2, u32, e.off);
    try z2.appendSlice(gpa, e.nome);
    const cd_tam: u32 = @intCast(z2.items.len - cd_off);
    try int(gpa, &z2, u32, 0x06054b50);
    for ([_]u16{ 0, 0, 1, 1 }) |x| try int(gpa, &z2, u16, x);
    try int(gpa, &z2, u32, cd_tam);
    try int(gpa, &z2, u32, cd_off);
    try int(gpa, &z2, u16, 0);
    try t.expectError(error.Versao, ler(a, z2.items, 1024));
    try t.expectEqualStrings("wav", extensao("RIFF0000WAVEfmt "));
    try t.expectEqualStrings("ogg", extensao("OggS"));
    try t.expectEqualStrings("bin", extensao("ID3"));
}
