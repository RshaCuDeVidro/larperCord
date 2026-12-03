//! Testes do DAVE na nossa câmera: um quadro de H.264 e um de VP8 vão pelo encryptor do
//! libdave (com o codec do SSRC, como net/voice.zig faz), pelo empacotador
//! (core/video_envio.zig) e pelo montador (core/video_rtp.zig), e voltam pelo decryptor
//! iguais. No caminho, as partes que o codec deixa em claro conferem: os códigos de início
//! e os NALs de parâmetros inteiros no H.264, o cabeçalho do quadro no VP8.
//!
//! O libdave entra só nos testes do Linux com a OpenSSL do sistema (build.zig,
//! `dave_teste`); fora disso, os testes são pulados.
const std = @import("std");
const opts = @import("dave_teste");
const rtp = @import("../core/video_rtp.zig");
const envio = @import("../core/video_envio.zig");

extern fn larper_dave_teste_abre(ssrc: u32, codec: c_int) ?*anyopaque;
extern fn larper_dave_teste_fecha(par: ?*anyopaque) void;
extern fn larper_dave_teste_cifra(par: ?*anyopaque, ssrc: u32, q: [*]const u8, n: usize, out: [*]u8, cap: usize, escrito: *usize) c_int;
extern fn larper_dave_teste_decifra(par: ?*anyopaque, q: [*]const u8, n: usize, out: [*]u8, cap: usize, escrito: *usize) c_int;
extern fn larper_dave_teste_max(par: ?*anyopaque, n: usize) usize;

const t = std.testing;

const Coleta = struct {
    gpa: std.mem.Allocator,
    montado: ?[]u8 = null,
    perdas: u32 = 0,

    pub fn quadro(c: *Coleta, q: []const u8, _: u32) void {
        c.montado = c.gpa.dupe(u8, q) catch @panic("oom");
    }
    pub fn perda(c: *Coleta) void {
        c.perdas += 1;
    }
};

/// Cifra, empacota, monta e decifra. Devolve o quadro cifrado (para conferir as partes em
/// claro) e confere que voltou igual.
fn idaEVolta(gpa: std.mem.Allocator, codec: rtp.Codec, q: []const u8) ![]u8 {
    if (!opts.dave) return error.SkipZigTest;
    const ssrc: u32 = 0x00C0FFEE;
    const par = larper_dave_teste_abre(ssrc, codec.dave()) orelse return error.TestUnexpectedResult;
    defer larper_dave_teste_fecha(par);
    const cap = larper_dave_teste_max(par, q.len);
    const cif = try gpa.alloc(u8, cap);
    errdefer gpa.free(cif);
    var n: usize = 0;
    try t.expectEqual(@as(c_int, 0), larper_dave_teste_cifra(par, ssrc, q.ptr, q.len, cif.ptr, cif.len, &n));
    const cifrado = cif[0..n];
    // O rodapé do DAVE termina com o marcador 0xFAFA (o lado que recebe procura por ele).
    try t.expect(n > q.len and cifrado[n - 1] == 0xFA and cifrado[n - 2] == 0xFA);
    var p: envio.Pedacos = .{};
    defer p.deinit(gpa);
    try envio.empacota(gpa, codec, cifrado, envio.max_carga, 77, &p);
    var col: Coleta = .{ .gpa = gpa };
    defer if (col.montado) |x| gpa.free(x);
    var m = rtp.Montador.init(gpa, codec);
    defer m.deinit();
    for (0..p.lista.items.len) |i| m.push(.{ .seq = 900 +% @as(u16, @intCast(i)), .ts = 3000, .marker = p.lista.items[i].marker, .dados = p.carga(i) }, 0, &col);
    try t.expectEqual(@as(u32, 0), col.perdas);
    const montado = col.montado orelse return error.TestUnexpectedResult;
    // Montado volta byte a byte (códigos de início de 4 bytes dos dois lados).
    try t.expectEqualSlices(u8, cifrado, montado);
    const claro = try gpa.alloc(u8, montado.len);
    defer gpa.free(claro);
    var m2: usize = 0;
    try t.expectEqual(@as(c_int, 0), larper_dave_teste_decifra(par, montado.ptr, montado.len, claro.ptr, claro.len, &m2));
    try t.expectEqualSlices(u8, q, claro[0..m2]);
    const out = try gpa.dupe(u8, cifrado);
    gpa.free(cif);
    return out;
}

test "DAVE da câmera: H.264 vai e volta pelo empacotador, com os NALs no lugar" {
    const gpa = t.allocator;
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(gpa);
    const sps = [_]u8{ 0x67, 0x42, 0xc0, 0x1e, 0xda, 0x02, 0x80, 0xbf, 0xe5, 0x84 };
    const pps = [_]u8{ 0x68, 0xce, 0x3c, 0x80 };
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1 });
    try q.appendSlice(gpa, &sps);
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1 });
    try q.appendSlice(gpa, &pps);
    // Um IDR grande (vai em FU-A) com o começo de um cabeçalho de fatia de verdade.
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x65, 0x88, 0x84, 0x00 });
    var prng = std.Random.DefaultPrng.init(42);
    for (0..4000) |_| try q.append(gpa, prng.random().intRangeAtMost(u8, 4, 255));
    const cif = try idaEVolta(gpa, .h264, q.items);
    defer gpa.free(cif);
    // O SPS e o PPS ficam em claro inteiros; o IDR, só o cabeçalho.
    var it = rtp.NalIter{ .q = cif };
    try t.expectEqualSlices(u8, &sps, it.next().?);
    try t.expectEqualSlices(u8, &pps, it.next().?);
    const idr = it.next().?;
    try t.expectEqual(@as(u8, 0x65), idr[0]);
    try t.expect(!std.mem.eql(u8, idr[8..64], q.items[q.items.len - 4000 + 4 ..][0..56]));
}

test "DAVE da câmera: VP8 deixa o cabeçalho do quadro-chave em claro e volta igual" {
    const gpa = t.allocator;
    var q: [3000]u8 = undefined;
    q[0..10].* = .{ 0x10, 0x02, 0x00, 0x9d, 0x01, 0x2a, 0x40, 0x01, 0xf0, 0x00 };
    var prng = std.Random.DefaultPrng.init(7);
    prng.random().bytes(q[10..]);
    const cif = try idaEVolta(gpa, .vp8, &q);
    defer gpa.free(cif);
    // Os 10 bytes do quadro-chave (o tamanho da imagem) em claro: quem recebe ainda vê que é chave.
    try t.expectEqualSlices(u8, q[0..10], cif[0..10]);
    try t.expect(rtp.ehChave(.vp8, cif));
    try t.expect(!std.mem.eql(u8, q[10..200], cif[10..200]));
    // Um quadro que não é chave: só o primeiro byte fica.
    var delta: [1500]u8 = undefined;
    delta[0] = 0x31;
    prng.random().bytes(delta[1..]);
    const cd = try idaEVolta(gpa, .vp8, &delta);
    defer gpa.free(cd);
    try t.expectEqual(delta[0], cd[0]);
    try t.expect(!rtp.ehChave(.vp8, cd));
}
