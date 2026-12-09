//! O retorno que a recepção de vídeo (net/video_recebe.zig) manda para o servidor, além do
//! PLI e do relatório de recepção de core/video_rtp.zig. Sem rede nem relógio (testável).
//!
//!  - NACK genérico (RFC 4585 6.2.1, RTCP 205 com FMT 1): os números de sequência que
//!    faltam num vídeo. O servidor manda de novo cada um pelo RTX do vídeo (RFC 4588), que a
//!    recepção já desembrulha. `Faltas` guarda o que falta: espera um pouco antes do
//!    primeiro pedido (o pacote pode só ter vindo fora de ordem), pede de novo algumas
//!    vezes e desiste; aí o buraco vira perda no montador e o PLI pede um quadro-chave,
//!    como antes.
//!  - O retorno do controle de congestionamento de transporte (draft-holmer-rmcat-
//!    transport-wide-cc-extensions-01, RTCP 205 com FMT 15): quando os pacotes trazem o
//!    número de sequência de transporte (a extensão de cabeçalho 5 do Discord), diz ao
//!    servidor quais chegaram e quando, para ele medir a banda até aqui. `Tcc` guarda as
//!    chegadas e monta o pacote.
//!
//! Nos dois, os 8 primeiros bytes (o cabeçalho e o SSRC de quem manda) vão em claro e o
//! resto vai cifrado, como no PLI.
const std = @import("std");

// --- NACK --------------------------------------------------------------------------

/// Quanto um número que falta espera antes do primeiro pedido (fora de ordem).
pub const nack_espera_ms: i64 = 10;
/// Entre um pedido e outro do mesmo número.
pub const nack_repete_ms: i64 = 80;
/// Quantas vezes cada número é pedido antes de desistir.
pub const nack_tentativas: u8 = 3;
/// Quanto um buraco no montador espera quando o vídeo tem RTX: as tentativas e uma folga
/// para a última resposta chegar. Sem RTX, o montador espera o de sempre.
pub const espera_com_nack_ms: i64 = nack_espera_ms + nack_repete_ms * nack_tentativas + 60;
/// Números que faltam acompanhados de uma vez (mais que isso é perda grande: vai pelo PLI).
pub const max_faltas = 128;
/// Num NACK que sai: cada FCI cobre até 17 números; 60 cabem no corpo de 256 bytes.
pub const max_fci = 60;

/// Um salto para a frente maior que isso, ou para trás maior que `max_atraso`, é a
/// sequência recomeçando (os mesmos limites do montador).
const max_salto: i16 = 3000;
const max_atraso: i16 = 512;

/// O que falta num vídeo, para o NACK.
pub const Faltas = struct {
    iniciado: bool = false,
    /// O maior número que já chegou.
    maior: u16 = 0,
    itens: [max_faltas]Falta = undefined,
    n: usize = 0,
    /// Números que esgotaram as tentativas sem chegar (desde a última leitura).
    desistencias: u32 = 0,

    const Falta = struct { seq: u16, desde: i64, enviados: u8 = 0, ultimo: i64 = 0 };

    /// Do zero (o vídeo saiu da tela, ou voltou).
    pub fn recomeca(f: *Faltas) void {
        f.iniciado = false;
        f.n = 0;
    }

    /// Chegou `seq` (pelo vídeo ou recuperado pelo RTX). Devolve true se ele estava
    /// faltando (o NACK funcionou, ou só veio fora de ordem).
    pub fn chegou(f: *Faltas, seq: u16, now: i64) bool {
        if (!f.iniciado) {
            f.iniciado = true;
            f.maior = seq;
            return false;
        }
        const d: i16 = @bitCast(seq -% f.maior);
        if (d >= max_salto or d < -max_atraso) {
            f.n = 0;
            f.maior = seq;
            return false;
        }
        if (d > 0) {
            var s = f.maior +% 1;
            while (s != seq) : (s +%= 1) f.poe(s, now);
            f.maior = seq;
            return false;
        }
        for (f.itens[0..f.n], 0..) |x, i| if (x.seq == seq) {
            f.tira(i);
            return true;
        };
        return false;
    }

    fn poe(f: *Faltas, seq: u16, now: i64) void {
        // Cheio: perda grande demais para pedir pacote por pacote; o montador desiste e
        // pede um quadro-chave.
        if (f.n == max_faltas) return;
        f.itens[f.n] = .{ .seq = seq, .desde = now };
        f.n += 1;
    }

    fn tira(f: *Faltas, i: usize) void {
        f.itens[i] = f.itens[f.n - 1];
        f.n -= 1;
    }

    /// O montador já passou de `prox` (desistiu do buraco): o que vem antes não serve mais.
    pub fn esqueceAntes(f: *Faltas, prox: u16) void {
        var i: usize = 0;
        while (i < f.n) {
            if (@as(i16, @bitCast(f.itens[i].seq -% prox)) < 0) f.tira(i) else i += 1;
        }
    }

    /// Os números que vão num NACK agora, em ordem: os que esperaram `nack_espera_ms` e
    /// ainda não foram pedidos, e os pedidos há `nack_repete_ms` sem resposta. Quem já foi
    /// pedido `nack_tentativas` vezes e não chegou sai da lista (conta em `desistencias`).
    pub fn devidos(f: *Faltas, now: i64, out: []u16) usize {
        var k: usize = 0;
        var i: usize = 0;
        while (i < f.n) {
            const x = &f.itens[i];
            if (x.enviados >= nack_tentativas) {
                if (now - x.ultimo >= nack_repete_ms) {
                    f.desistencias += 1;
                    f.tira(i);
                    continue;
                }
            } else if (k < out.len and now - x.desde >= nack_espera_ms and (x.enviados == 0 or now - x.ultimo >= nack_repete_ms)) {
                out[k] = x.seq;
                k += 1;
                x.enviados += 1;
                x.ultimo = now;
            }
            i += 1;
        }
        // Em ordem a partir do maior (todos estão atrás dele): os vizinhos dividem um FCI.
        const Ordem = struct {
            fn menor(maior: u16, a: u16, b: u16) bool {
                return @as(i16, @bitCast(a -% maior)) < @as(i16, @bitCast(b -% maior));
            }
        };
        std.mem.sort(u16, out[0..k], f.maior, Ordem.menor);
        return k;
    }
};

pub const Nack = struct { pacote: []u8, usados: usize };

/// O NACK genérico (RTCP 205, FMT 1) que pede `seqs` (em ordem, como `Faltas.devidos`
/// devolve) a quem manda `media`: um FCI de 4 bytes para cada número (PID) e os até 16
/// seguintes que também faltam (BLP, um bit cada). Os que não cabem em `max_fci` FCIs
/// ficam para outro pacote (`usados` diz quantos entraram). Null se `buf` não comporta nem
/// um FCI ou não há o que pedir.
pub fn nack(buf: []u8, sender: u32, media: u32, seqs: []const u16) ?Nack {
    if (seqs.len == 0 or buf.len < 16) return null;
    buf[0] = 0x81;
    buf[1] = 205;
    std.mem.writeInt(u32, buf[4..8], sender, .big);
    std.mem.writeInt(u32, buf[8..12], media, .big);
    var n: usize = 12;
    var i: usize = 0;
    var fcis: usize = 0;
    while (i < seqs.len and fcis < max_fci and n + 4 <= buf.len) {
        const pid = seqs[i];
        i += 1;
        var blp: u16 = 0;
        while (i < seqs.len) {
            const d = seqs[i] -% pid;
            if (d < 1 or d > 16) break;
            blp |= @as(u16, 1) << @intCast(d - 1);
            i += 1;
        }
        std.mem.writeInt(u16, buf[n..][0..2], pid, .big);
        std.mem.writeInt(u16, buf[n + 2 ..][0..2], blp, .big);
        n += 4;
        fcis += 1;
    }
    std.mem.writeInt(u16, buf[2..4], @intCast(n / 4 - 1), .big);
    return .{ .pacote = buf[0..n], .usados = i };
}

// --- Número de sequência de transporte ---------------------------------------------

/// A extensão de cabeçalho com o número de sequência de transporte
/// (`http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01`): a 5 na
/// numeração do Discord, que não passa por SDP nas conexões UDP.
pub const ext_transporte: u8 = 5;

/// O número de sequência de transporte que vem nos elementos da extensão de um pacote
/// (`perfil`: os 2 primeiros bytes do preâmbulo; `ext`: os elementos, já decifrados).
/// Entende o formato de um byte (0xBEDE) e o de dois (0x100X).
pub fn seqTransporte(perfil: u16, ext: []const u8) ?u16 {
    var i: usize = 0;
    if (perfil == 0xBEDE) {
        while (i < ext.len) {
            const b = ext[i];
            i += 1;
            // Enchimento entre os elementos.
            if (b == 0) continue;
            const id = b >> 4;
            // O 15 é reservado: daqui em diante não há mais elementos.
            if (id == 15) return null;
            const len = @as(usize, b & 0x0F) + 1;
            if (i + len > ext.len) return null;
            if (id == ext_transporte and len >= 2) return std.mem.readInt(u16, ext[i..][0..2], .big);
            i += len;
        }
        return null;
    }
    if (perfil & 0xFFF0 == 0x1000) {
        while (i < ext.len) {
            const id = ext[i];
            i += 1;
            if (id == 0) continue;
            if (i >= ext.len) return null;
            const len: usize = ext[i];
            i += 1;
            if (i + len > ext.len) return null;
            if (id == ext_transporte and len >= 2) return std.mem.readInt(u16, ext[i..][0..2], .big);
            i += len;
        }
    }
    return null;
}

// --- Retorno de transporte (TCC) ---------------------------------------------------

/// Chegadas guardadas até o próximo retorno (os números de transporte, em janela).
pub const janela_tcc = 1024;
/// Números num retorno só (o pacote fica bem abaixo de 1 KB).
pub const max_status = 256;
/// O maior pacote de retorno: o cabeçalho, os blocos de 2 bytes e até 2 bytes por chegada.
pub const max_pacote_tcc = 20 + (max_status / 7 + 1) * 2 + max_status * 2 + 3;

const sem_chegada: i64 = std.math.minInt(i64);
/// O relógio de referência anda em passos de 64 ms; cada diferença, em 250 µs.
const ref_us: i64 = 64_000;
const delta_us: i64 = 250;

/// O estado de cada número no retorno: não chegou, chegou com diferença pequena (1 byte,
/// 0 a 63,75 ms) ou chegou com diferença grande ou negativa (2 bytes com sinal).
const Simbolo = enum(u2) { nao_chegou = 0, pequeno = 1, grande = 2 };

/// As chegadas de cada número de sequência de transporte, para o retorno.
pub const Tcc = struct {
    iniciado: bool = false,
    /// O próximo número ainda não relatado e o maior que chegou, com as voltas.
    base: i64 = 0,
    maior: i64 = 0,
    /// A chegada (µs) de cada número da janela, no lugar `número % janela_tcc`.
    chegadas: [janela_tcc]i64 = @splat(sem_chegada),
    /// Conta os retornos que saíram (o "feedback packet count", 8 bits).
    contagem: u8 = 0,

    /// Chegou o número de transporte `seq` em `us` (um relógio que só anda para a frente).
    pub fn chegou(c: *Tcc, seq: u16, us: i64) void {
        if (!c.iniciado) {
            c.iniciado = true;
            c.base = seq;
            c.maior = seq;
        }
        const d: i16 = @bitCast(seq -% @as(u16, @truncate(@as(u64, @bitCast(c.maior)))));
        const ext = c.maior + d;
        // Já relatado (chegou atrasado demais): fica de fora.
        if (ext < c.base) return;
        if (ext >= c.base + janela_tcc) {
            // Passou da janela sem retorno nenhum (o retorno não está saindo): o mais velho
            // sai sem ser relatado.
            const nova = ext - janela_tcc + 1;
            var s = c.base;
            while (s < @min(nova, c.base + janela_tcc)) : (s += 1) c.chegadas[lugar(s)] = sem_chegada;
            c.base = nova;
        }
        c.chegadas[lugar(ext)] = us;
        if (ext > c.maior) c.maior = ext;
    }

    fn lugar(s: i64) usize {
        return @intCast(@mod(s, janela_tcc));
    }

    /// Há algo para relatar.
    pub fn temNovo(c: *const Tcc) bool {
        return c.iniciado and c.base <= c.maior;
    }

    /// O próximo retorno (RTCP 205, FMT 15) em `buf`, do próximo número não relatado até o
    /// maior que chegou (no máximo `max_status`): o número base, quantos, o relógio de
    /// referência (a primeira chegada, em passos de 64 ms), a contagem, os blocos de estado
    /// e a diferença de cada chegada para a anterior. Null sem nada novo.
    pub fn retorno(c: *Tcc, buf: *[max_pacote_tcc]u8, sender: u32, media: u32) ?[]u8 {
        if (!c.temNovo()) return null;
        var quantos: usize = @intCast(@min(c.maior - c.base + 1, max_status));
        // A referência: a primeira chegada do trecho (a última do trecho sempre chegou).
        var primeira: i64 = sem_chegada;
        for (0..quantos) |k| {
            const us = c.chegadas[lugar(c.base + @as(i64, @intCast(k)))];
            if (us != sem_chegada) {
                primeira = us;
                break;
            }
        }
        if (primeira == sem_chegada) return null;
        const ref = @divFloor(primeira, ref_us);
        var simbolos: [max_status]Simbolo = undefined;
        var deltas: [max_status]i16 = undefined;
        var nd: usize = 0;
        var antes = ref * ref_us;
        for (0..quantos) |k| {
            const us = c.chegadas[lugar(c.base + @as(i64, @intCast(k)))];
            if (us == sem_chegada) {
                simbolos[k] = .nao_chegou;
                continue;
            }
            const dif = arredonda(us - antes);
            if (dif < std.math.minInt(i16) or dif > std.math.maxInt(i16)) {
                // Longe demais da anterior para 16 bits: o resto fica para o próximo.
                quantos = k;
                break;
            }
            simbolos[k] = if (dif >= 0 and dif <= 255) .pequeno else .grande;
            deltas[nd] = @intCast(dif);
            nd += 1;
            antes = us;
        }
        if (quantos == 0) return null;

        buf[0] = 0x80 | 15;
        buf[1] = 205;
        std.mem.writeInt(u32, buf[4..8], sender, .big);
        std.mem.writeInt(u32, buf[8..12], media, .big);
        std.mem.writeInt(u16, buf[12..14], @truncate(@as(u64, @bitCast(c.base))), .big);
        std.mem.writeInt(u16, buf[14..16], @intCast(quantos), .big);
        // A referência: 24 bits com sinal (aqui sempre positiva, dá a volta).
        const r24: u32 = @truncate(@as(u64, @bitCast(ref)));
        buf[16] = @truncate(r24 >> 16);
        buf[17] = @truncate(r24 >> 8);
        buf[18] = @truncate(r24);
        buf[19] = c.contagem;
        var n: usize = 20;
        n += escreveBlocos(simbolos[0..quantos], buf[n..]);
        var di: usize = 0;
        for (simbolos[0..quantos]) |s| switch (s) {
            .nao_chegou => {},
            .pequeno => {
                buf[n] = @intCast(deltas[di]);
                n += 1;
                di += 1;
            },
            .grande => {
                std.mem.writeInt(i16, buf[n..][0..2], deltas[di], .big);
                n += 2;
                di += 1;
            },
        };
        while (n % 4 != 0) : (n += 1) buf[n] = 0;
        std.mem.writeInt(u16, buf[2..4], @intCast(n / 4 - 1), .big);

        // O que foi relatado sai da janela.
        for (0..quantos) |k| c.chegadas[lugar(c.base + @as(i64, @intCast(k)))] = sem_chegada;
        c.base += @intCast(quantos);
        c.contagem +%= 1;
        return buf[0..n];
    }
};

/// Microssegundos em passos de 250 µs, arredondando para o mais perto.
fn arredonda(us: i64) i64 {
    return if (us >= 0) @divTrunc(us + delta_us / 2, delta_us) else -@divTrunc(-us + delta_us / 2, delta_us);
}

/// Os blocos de estado (2 bytes cada): uma sequência longa do mesmo estado vai num bloco
/// de repetição (até 8191); o resto, em vetores de 14 estados de 1 bit (só "não chegou" e
/// "pequeno") ou de 7 estados de 2 bits. Devolve quantos bytes escreveu.
fn escreveBlocos(s: []const Simbolo, out: []u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        var r: usize = 1;
        while (i + r < s.len and s[i + r] == s[i] and r < 8191) r += 1;
        var bloco: u16 = 0;
        if (r >= 14 or (r >= 7 and s[i] == .grande)) {
            bloco = (@as(u16, @intFromEnum(s[i])) << 13) | @as(u16, @intCast(r));
            i += r;
        } else {
            const k14 = @min(14, s.len - i);
            const um_bit = for (s[i .. i + k14]) |x| {
                if (x == .grande) break false;
            } else true;
            if (um_bit and k14 > 7) {
                bloco = 0x8000;
                for (s[i .. i + k14], 0..) |x, j| bloco |= @as(u16, @intFromEnum(x)) << @intCast(13 - j);
                i += k14;
            } else {
                const k7 = @min(7, s.len - i);
                bloco = 0xC000;
                for (s[i .. i + k7], 0..) |x, j| bloco |= @as(u16, @intFromEnum(x)) << @intCast(12 - 2 * j);
                i += k7;
            }
        }
        std.mem.writeInt(u16, out[n..][0..2], bloco, .big);
        n += 2;
    }
    return n;
}

// --- Testes ------------------------------------------------------------------------

const t = std.testing;

test "retorno RTCP: NACK junta os vizinhos num FCI (PID e BLP) e começa um novo depois de 16" {
    var b: [256]u8 = undefined;
    const n1 = nack(&b, 7, 42, &.{ 1000, 1001, 1003, 1020 }).?;
    try t.expectEqual(@as(usize, 4), n1.usados);
    const p = n1.pacote;
    try t.expectEqual(@as(usize, 20), p.len);
    // V=2, FMT 1, PT 205, 4 palavras depois da primeira.
    try t.expectEqualSlices(u8, &.{ 0x81, 205, 0, 4 }, p[0..4]);
    try t.expectEqual(@as(u32, 7), std.mem.readInt(u32, p[4..8], .big));
    try t.expectEqual(@as(u32, 42), std.mem.readInt(u32, p[8..12], .big));
    // 1000 com 1001 (bit 0) e 1003 (bit 2); o 1020 está a 20 do 1000: outro FCI.
    try t.expectEqualSlices(u8, &.{ 0x03, 0xE8, 0x00, 0x05 }, p[12..16]);
    try t.expectEqualSlices(u8, &.{ 0x03, 0xFC, 0x00, 0x00 }, p[16..20]);
    // O 16º vizinho ainda cabe no mesmo (bit 15); passando da volta do u16.
    const q = nack(&b, 1, 2, &.{ 65530, 65535, 10 }).?.pacote;
    try t.expectEqual(@as(usize, 16), q.len);
    try t.expectEqualSlices(u8, &.{ 0xFF, 0xFA, 0x80, 0x10 }, q[12..16]);
    try t.expect(nack(&b, 1, 2, &.{}) == null);
    // Muitos números espalhados: no máximo `max_fci` FCIs.
    var muitos: [100]u16 = undefined;
    for (&muitos, 0..) |*s, i| s.* = @intCast(i * 20);
    const nr = nack(&b, 1, 2, &muitos).?;
    const r = nr.pacote;
    try t.expectEqual(@as(usize, 12 + max_fci * 4), r.len);
    try t.expectEqual(@as(u16, @intCast(r.len / 4 - 1)), std.mem.readInt(u16, r[2..4], .big));
    // O resto vai no próximo, a partir do primeiro que não entrou.
    try t.expectEqual(@as(usize, max_fci), nr.usados);
    const nr2 = nack(&b, 1, 2, muitos[nr.usados..]).?;
    try t.expectEqual(@as(usize, 100 - max_fci), nr2.usados);
    try t.expectEqual(@as(u16, max_fci * 20), std.mem.readInt(u16, nr2.pacote[12..14], .big));
}

test "retorno RTCP: faltas esperam o fora de ordem, pedem de novo, desistem e passam da volta" {
    var f: Faltas = .{};
    try t.expect(!f.chegou(65533, 0));
    // 65534 e 65535 faltam; o 0 chegou (a sequência deu a volta); o 1 também.
    try t.expect(!f.chegou(0, 0));
    try t.expect(!f.chegou(1, 0));
    try t.expectEqual(@as(usize, 2), f.n);
    var out: [16]u16 = undefined;
    // Antes da espera do fora de ordem: nada.
    try t.expectEqual(@as(usize, 0), f.devidos(nack_espera_ms - 1, &out));
    // O 65535 chega atrasado: sai da lista, e conta como recuperado.
    try t.expect(f.chegou(65535, 5));
    try t.expect(!f.chegou(65535, 6));
    try t.expectEqual(@as(usize, 1), f.devidos(nack_espera_ms, &out));
    try t.expectEqual(@as(u16, 65534), out[0]);
    // Pedido agora: só de novo depois de `nack_repete_ms`.
    try t.expectEqual(@as(usize, 0), f.devidos(nack_espera_ms + 1, &out));
    try t.expectEqual(@as(usize, 1), f.devidos(nack_espera_ms + nack_repete_ms, &out));
    try t.expectEqual(@as(usize, 1), f.devidos(nack_espera_ms + 2 * nack_repete_ms, &out));
    // Três vezes: não vai uma quarta, e depois de mais uma espera desiste.
    try t.expectEqual(@as(usize, 0), f.devidos(nack_espera_ms + 2 * nack_repete_ms + 10, &out));
    try t.expectEqual(@as(usize, 1), f.n);
    try t.expectEqual(@as(usize, 0), f.devidos(nack_espera_ms + 3 * nack_repete_ms, &out));
    try t.expectEqual(@as(usize, 0), f.n);
    try t.expectEqual(@as(u32, 1), f.desistencias);
    // Vários de uma vez saem em ordem a partir do mais velho, passando da volta.
    var g: Faltas = .{};
    _ = g.chegou(65530, 0);
    _ = g.chegou(65532, 0);
    _ = g.chegou(2, 0);
    const k = g.devidos(100, &out);
    try t.expectEqualSlices(u16, &.{ 65531, 65533, 65534, 65535, 0, 1 }, out[0..k]);
    // O montador passou do 65534: os de antes não servem mais.
    g.esqueceAntes(65534);
    try t.expectEqual(@as(usize, 4), g.n);
    // Um salto enorme é a sequência recomeçando: nada de pedir 3000 números.
    _ = g.chegou(2 +% 5000, 200);
    try t.expectEqual(@as(usize, 0), g.n);
    // A lista cheia não cresce mais (perda grande vai pelo PLI).
    var h: Faltas = .{};
    _ = h.chegou(0, 0);
    _ = h.chegou(1000, 0);
    try t.expectEqual(@as(usize, max_faltas), h.n);
}

test "retorno RTCP: número de sequência de transporte nos dois formatos da extensão" {
    // Um byte: o 1 (nível de áudio, 1 byte), enchimento, o 5 (2 bytes) e o 7.
    const um = [_]u8{ 0x10, 0x80, 0x00, 0x51, 0x12, 0x34, 0x70, 0x01 };
    try t.expectEqual(@as(u16, 0x1234), seqTransporte(0xBEDE, &um).?);
    // Sem o 5, ou com o 15 antes dele: nada.
    try t.expect(seqTransporte(0xBEDE, &.{ 0x10, 0x80, 0x00, 0x00 }) == null);
    try t.expect(seqTransporte(0xBEDE, &.{ 0xF0, 0x51, 0x12, 0x34 }) == null);
    // Cortado no meio do elemento.
    try t.expect(seqTransporte(0xBEDE, &.{ 0x51, 0x12 }) == null);
    // Dois bytes: id, tamanho e o valor.
    try t.expectEqual(@as(u16, 0xABCD), seqTransporte(0x1000, &.{ 0x01, 0x01, 0x80, 0x05, 0x02, 0xAB, 0xCD, 0x00 }).?);
    // Outro perfil: não é nosso.
    try t.expect(seqTransporte(0x1234, &um) == null);
}

/// Lê um retorno de volta (o que o servidor faria), para os testes.
const Lido = struct {
    base: u16,
    ref: i64,
    contagem: u8,
    simbolos: [max_status]Simbolo = undefined,
    deltas: [max_status]i16 = undefined,
    n: usize = 0,
    nd: usize = 0,
};

fn leRetorno(p: []const u8) !Lido {
    try t.expectEqual(@as(u8, 0x8F), p[0]);
    try t.expectEqual(@as(u8, 205), p[1]);
    try t.expectEqual(p.len, (@as(usize, std.mem.readInt(u16, p[2..4], .big)) + 1) * 4);
    var l: Lido = .{ .base = std.mem.readInt(u16, p[12..14], .big), .ref = (@as(i64, p[16]) << 16) | (@as(i64, p[17]) << 8) | p[18], .contagem = p[19] };
    const quantos = std.mem.readInt(u16, p[14..16], .big);
    var i: usize = 20;
    while (l.n < quantos) {
        const b = std.mem.readInt(u16, p[i..][0..2], .big);
        i += 2;
        if (b & 0x8000 == 0) {
            const s: Simbolo = @enumFromInt((b >> 13) & 3);
            const r = b & 0x1FFF;
            for (0..r) |_| {
                l.simbolos[l.n] = s;
                l.n += 1;
            }
        } else if (b & 0x4000 == 0) {
            var j: usize = 0;
            while (j < 14 and l.n < quantos) : (j += 1) {
                l.simbolos[l.n] = @enumFromInt((b >> @intCast(13 - j)) & 1);
                l.n += 1;
            }
        } else {
            var j: usize = 0;
            while (j < 7 and l.n < quantos) : (j += 1) {
                l.simbolos[l.n] = @enumFromInt((b >> @intCast(12 - 2 * j)) & 3);
                l.n += 1;
            }
        }
    }
    try t.expectEqual(@as(usize, quantos), l.n);
    for (l.simbolos[0..l.n]) |s| switch (s) {
        .nao_chegou => {},
        .pequeno => {
            l.deltas[l.nd] = p[i];
            i += 1;
            l.nd += 1;
        },
        .grande => {
            l.deltas[l.nd] = std.mem.readInt(i16, p[i..][0..2], .big);
            i += 2;
            l.nd += 1;
        },
    };
    // Só o enchimento até a palavra.
    try t.expect(p.len - i < 4);
    return l;
}

test "retorno RTCP: TCC relata perdas, diferenças pequenas e negativas, e passa da volta" {
    var c: Tcc = .{};
    var b: [max_pacote_tcc]u8 = undefined;
    try t.expect(c.retorno(&b, 1, 2) == null);
    // 65534 em 1 000 000 µs, 65535 250 µs depois, o 0 se perde, o 1 chega 1 ms depois e o
    // 2 chega antes do 1 (fora de ordem: diferença negativa).
    c.chegou(65534, 1_000_000);
    c.chegou(65535, 1_000_250);
    c.chegou(2, 1_001_000);
    c.chegou(1, 1_001_250);
    const p = c.retorno(&b, 0x11, 0x22).?;
    try t.expectEqual(@as(u32, 0x11), std.mem.readInt(u32, p[4..8], .big));
    try t.expectEqual(@as(u32, 0x22), std.mem.readInt(u32, p[8..12], .big));
    const l = try leRetorno(p);
    try t.expectEqual(@as(u16, 65534), l.base);
    try t.expectEqual(@as(u8, 0), l.contagem);
    // A referência: 1 000 000 µs em passos de 64 ms = 15 (960 000 µs).
    try t.expectEqual(@as(i64, 15), l.ref);
    try t.expectEqualSlices(Simbolo, &.{ .pequeno, .pequeno, .nao_chegou, .pequeno, .grande }, l.simbolos[0..l.n]);
    // 40 000 µs depois da referência = 160; 250 µs = 1; o 1 em 1 001 250 (+1000 µs desde
    // o 65535 = 4); o 2 em 1 001 000 (-250 µs desde o 1 = -1).
    try t.expectEqualSlices(i16, &.{ 160, 1, 4, -1 }, l.deltas[0..l.nd]);
    // Relatado: sai, e a contagem anda.
    try t.expect(c.retorno(&b, 1, 2) == null);
    c.chegou(3, 1_100_000);
    const l2 = try leRetorno(c.retorno(&b, 1, 2).?);
    try t.expectEqual(@as(u16, 3), l2.base);
    try t.expectEqual(@as(u8, 1), l2.contagem);
    // Atrasado demais (já relatado): fica de fora.
    c.chegou(0, 1_200_000);
    try t.expect(c.retorno(&b, 1, 2) == null);
}

test "retorno RTCP: TCC com muitos pacotes usa repetição, corta em max_status e continua" {
    var c: Tcc = .{};
    var b: [max_pacote_tcc]u8 = undefined;
    // 300 pacotes a cada 1 ms, menos do 100 ao 139 (40 perdidos seguidos).
    var s: u16 = 500;
    for (0..300) |i| {
        if (i < 100 or i >= 140) c.chegou(s, 5_000_000 + @as(i64, @intCast(i)) * 1000);
        s +%= 1;
    }
    const p = c.retorno(&b, 1, 2).?;
    try t.expect(p.len <= max_pacote_tcc);
    const l = try leRetorno(p);
    try t.expectEqual(@as(u16, 500), l.base);
    try t.expectEqual(@as(usize, max_status), l.n);
    for (l.simbolos[0..l.n], 0..) |x, i| try t.expectEqual(if (i >= 100 and i < 140) Simbolo.nao_chegou else Simbolo.pequeno, x);
    // A sequência de 40 perdidos foi num bloco de repetição: bem menos que 2 bits cada.
    try t.expect(p.len < 20 + 256 / 7 * 2 + 216 + 4);
    // O resto no próximo, a partir de onde parou.
    const l2 = try leRetorno(c.retorno(&b, 1, 2).?);
    try t.expectEqual(@as(u16, 500 + max_status), l2.base);
    try t.expectEqual(@as(usize, 300 - max_status), l2.n);
    // A primeira diferença do segundo conta da referência dele.
    try t.expectEqual(@as(i64, @divFloor(5_000_000 + 256 * 1000, 64_000)), l2.ref);
    // Sem retorno saindo, a janela anda sozinha em vez de crescer.
    var d: Tcc = .{};
    for (0..3000) |i| d.chegou(@intCast(i), @as(i64, @intCast(i)) * 100);
    try t.expectEqual(@as(i64, 3000 - janela_tcc), d.base);
}
