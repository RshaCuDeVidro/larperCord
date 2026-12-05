//! O vídeo que sai (a nossa câmera numa call), sem rede nem SDL (testável). A thread de
//! voz (net/video_envia.zig) pega cada quadro já codificado e com o DAVE, corta aqui em
//! pacotes RTP e manda; o que volta em RTCP (pedido de quadro-chave, pacotes perdidos,
//! banda e perda) também é lido aqui.
//!
//!  - H.264 (RFC 6184, modo 1): o quadro chega em Annex B. Cada NAL que cabe vai sozinho,
//!    NALs pequenos seguidos vão juntos num STAP-A (o SPS e o PPS antes do IDR) e o NAL
//!    grande vai em FU-A. O DAVE já cifrou: os códigos de início e o cabeçalho de cada NAL
//!    ficaram em claro, e o rodapé dele termina o último NAL.
//!  - VP8 (RFC 7741): o descritor com o PictureID de 15 bits, S no primeiro pacote.
//!  - O cabeçalho RTP leva a extensão de um byte (0xBEDE) que o Discord espera no vídeo:
//!    o número de transporte (id 5, para o controle de banda deles), na tela o tipo de
//!    conteúdo (id 7, 1 = tela) e o RID (id 11; no RTX, o RID reparado, id 12). O atraso de
//!    exibição (id 6) não vai: com ele, um dos apps oficiais mostra a transmissão preta.
//!    Nos modos "rtpsize", só o cabeçalho fixo e os 4 bytes do preâmbulo vão em claro; os
//!    elementos vão cifrados junto com a carga.
//!  - RTX (RFC 4588): o histórico dos últimos pacotes; um NACK manda de novo no SSRC do RTX,
//!    com a sequência original na frente da carga.
//!  - RTCP: PLI e FIR (quadro-chave), NACK genérico, REMB (teto de banda), o retorno de
//!    transporte (quantos chegaram e quantos se perderam) e a perda dos relatórios de
//!    recepção; e o relatório de quem manda (SR), a cada segundo.
const std = @import("std");
const rtp = @import("video_rtp.zig");

/// A carga máxima de um pacote: com o cabeçalho, a extensão, a etiqueta e o nonce do
/// transporte, o pacote fica perto de 1150 bytes, abaixo de qualquer MTU de verdade (o
/// mesmo tamanho que os pacotes da demonstração usam).
pub const max_carga: usize = 1100;
/// Bytes da extensão que vão cifrados junto com a carga (os elementos, já com o enchimento:
/// sempre três palavras, a câmera com mais enchimento no fim).
pub const ext_bytes: usize = 12;

pub const Erro = error{ Quebrado, Grande, OutOfMemory };

// --- Empacotar -------------------------------------------------------------------

/// Um pedaço (a carga de um pacote RTP) dentro de `Pedacos.dados`.
pub const Pedaco = struct { ini: u32, len: u32, marker: bool };

/// As cargas dos pacotes de um quadro, em sequência num buffer só (reaproveitado).
pub const Pedacos = struct {
    dados: std.ArrayList(u8) = .empty,
    lista: std.ArrayList(Pedaco) = .empty,

    pub fn limpa(p: *Pedacos) void {
        p.dados.clearRetainingCapacity();
        p.lista.clearRetainingCapacity();
    }

    pub fn deinit(p: *Pedacos, gpa: std.mem.Allocator) void {
        p.dados.deinit(gpa);
        p.lista.deinit(gpa);
    }

    pub fn carga(p: *const Pedacos, i: usize) []const u8 {
        const x = p.lista.items[i];
        return p.dados.items[x.ini..][0..x.len];
    }

    fn abre(p: *Pedacos, gpa: std.mem.Allocator) !void {
        try p.lista.append(gpa, .{ .ini = @intCast(p.dados.items.len), .len = 0, .marker = false });
    }

    fn poe(p: *Pedacos, gpa: std.mem.Allocator, bytes: []const u8) !void {
        try p.dados.appendSlice(gpa, bytes);
        p.lista.items[p.lista.items.len - 1].len += @intCast(bytes.len);
    }

    fn marcaUltimo(p: *Pedacos) void {
        if (p.lista.items.len > 0) p.lista.items[p.lista.items.len - 1].marker = true;
    }
};

const max_nals = 256;

/// Um quadro H.264 em Annex B em pacotes de até `max` bytes de carga. O último leva o marcador.
pub fn empacotaH264(gpa: std.mem.Allocator, quadro: []const u8, max: usize, out: *Pedacos) Erro!void {
    out.limpa();
    if (max < 16 or quadro.len > rtp.max_quadro) return error.Grande;
    var nals: [max_nals][]const u8 = undefined;
    var n: usize = 0;
    var it = rtp.NalIter{ .q = quadro };
    while (it.next()) |nal| {
        if (n == max_nals) return error.Quebrado;
        if (nal[0] & 0x80 != 0) return error.Quebrado;
        nals[n] = nal;
        n += 1;
    }
    if (n == 0) return error.Quebrado;
    var i: usize = 0;
    while (i < n) {
        const nal = nals[i];
        if (nal.len > max) {
            // FU-A: o indicador (F e NRI do NAL, tipo 28) e o cabeçalho do pedaço (S, E, o tipo).
            const ind = (nal[0] & 0xE0) | 28;
            const tipo = nal[0] & 0x1F;
            const resto = nal[1..];
            const passo = max - 2;
            var off: usize = 0;
            while (off < resto.len) {
                const take = @min(passo, resto.len - off);
                var fuh: u8 = tipo;
                if (off == 0) fuh |= 0x80;
                if (off + take == resto.len) fuh |= 0x40;
                try out.abre(gpa);
                try out.poe(gpa, &.{ ind, fuh });
                try out.poe(gpa, resto[off .. off + take]);
                off += take;
            }
            i += 1;
            continue;
        }
        // Os pequenos que vêm em seguida e cabem juntos vão num STAP-A.
        var total: usize = 1 + 2 + nal.len;
        var j = i + 1;
        while (j < n and total + 2 + nals[j].len <= max) : (j += 1) total += 2 + nals[j].len;
        try out.abre(gpa);
        if (j - i >= 2) {
            var nri: u8 = 0;
            for (nals[i..j]) |x| nri = @max(nri, x[0] & 0x60);
            try out.poe(gpa, &.{nri | 24});
            for (nals[i..j]) |x| {
                var len: [2]u8 = undefined;
                std.mem.writeInt(u16, &len, @intCast(x.len), .big);
                try out.poe(gpa, &len);
                try out.poe(gpa, x);
            }
        } else try out.poe(gpa, nal);
        i = j;
    }
    out.marcaUltimo();
}

/// O descritor de VP8 que vai na frente de cada pacote: X, S no primeiro, PID 0, I e o
/// PictureID de 15 bits (M).
pub const vp8_descritor = 4;

/// Um quadro VP8 em pacotes de até `max` bytes de carga (o descritor incluso).
pub fn empacotaVp8(gpa: std.mem.Allocator, quadro: []const u8, max: usize, picture_id: u15, out: *Pedacos) Erro!void {
    out.limpa();
    if (max <= vp8_descritor + 1 or quadro.len > rtp.max_quadro) return error.Grande;
    if (quadro.len == 0) return error.Quebrado;
    const passo = max - vp8_descritor;
    var off: usize = 0;
    while (off < quadro.len) {
        const take = @min(passo, quadro.len - off);
        const pid: u16 = picture_id;
        try out.abre(gpa);
        try out.poe(gpa, &.{ 0x80 | (if (off == 0) @as(u8, 0x10) else 0), 0x80, 0x80 | @as(u8, @intCast(pid >> 8)), @truncate(pid) });
        try out.poe(gpa, quadro[off .. off + take]);
        off += take;
    }
    out.marcaUltimo();
}

pub fn empacota(gpa: std.mem.Allocator, codec: rtp.Codec, quadro: []const u8, max: usize, picture_id: u15, out: *Pedacos) Erro!void {
    return switch (codec) {
        .h264 => empacotaH264(gpa, quadro, max, out),
        .vp8 => empacotaVp8(gpa, quadro, max, picture_id, out),
        // Não codificamos AV1 (o Select Protocol diz `encode` false).
        .av1 => error.Quebrado,
    };
}

// --- Cabeçalho RTP -----------------------------------------------------------------

/// O RID da nossa única camada (o IDENTIFY pede essa, com qualidade 100).
pub const rid = "100";

pub const Ext = struct {
    /// O número de sequência de transporte (id 5).
    transporte: u16,
    /// Pacote de RTX: o RID vai como reparado (id 12).
    reparo: bool = false,
    /// A nossa tela (Go Live): o tipo de conteúdo (id 7) diz tela.
    tela: bool = false,
};

/// O começo do pacote: o cabeçalho fixo e o preâmbulo da extensão em `cab` (vão em claro,
/// como dados autenticados), os elementos da extensão em `elems` (vão cifrados na frente da
/// carga).
pub fn cabecalho(cab: *[16]u8, elems: *[ext_bytes]u8, pt: u7, marker: bool, seq: u16, ts: u32, ssrc: u32, ext: Ext) void {
    cab[0] = 0x90; // versão 2, com extensão
    cab[1] = @as(u8, pt) | (if (marker) @as(u8, 0x80) else 0);
    std.mem.writeInt(u16, cab[2..4], seq, .big);
    std.mem.writeInt(u32, cab[4..8], ts, .big);
    std.mem.writeInt(u32, cab[8..12], ssrc, .big);
    cab[12] = 0xBE;
    cab[13] = 0xDE;
    std.mem.writeInt(u16, cab[14..16], ext_bytes / 4, .big);
    // Cada elemento: o id e o tamanho menos um num byte, depois o valor. id 5, 2 bytes; na
    // tela, id 7 com 1; id 11 ou 12, "100"; o resto é enchimento (zeros).
    elems.* = @splat(0);
    elems[0] = 0x51;
    std.mem.writeInt(u16, elems[1..3], ext.transporte, .big);
    var i: usize = 3;
    if (ext.tela) {
        elems[3] = 0x70;
        elems[4] = 1;
        i = 5;
    }
    elems[i] = if (ext.reparo) 0xC2 else 0xB2;
    @memcpy(elems[i + 1 ..][0..3], rid);
}

/// A carga de um RTX: a sequência original e a carga original.
pub fn cargaRtx(buf: []u8, seq_original: u16, carga: []const u8) ?[]const u8 {
    if (buf.len < carga.len + 2) return null;
    std.mem.writeInt(u16, buf[0..2], seq_original, .big);
    @memcpy(buf[2..][0..carga.len], carga);
    return buf[0 .. carga.len + 2];
}

// --- Histórico para o RTX ----------------------------------------------------------

/// Os últimos pacotes que saíram (só a carga), para mandar de novo quando um NACK pede. Com
/// 2,5 Mbps são uns 1,8 s; alocado só enquanto a câmera manda.
pub const Historico = struct {
    pub const n = 512;
    const vaga = max_carga + 8;

    buf: []u8,
    meta: []Meta,

    const Meta = struct { seq: u16 = 0, ts: u32 = 0, len: u16 = 0, marker: bool = false, valido: bool = false, reenviado_ms: i64 = 0 };

    pub fn init(gpa: std.mem.Allocator) !Historico {
        const buf = try gpa.alloc(u8, n * vaga);
        errdefer gpa.free(buf);
        const meta = try gpa.alloc(Meta, n);
        @memset(meta, .{});
        return .{ .buf = buf, .meta = meta };
    }

    pub fn deinit(h: *Historico, gpa: std.mem.Allocator) void {
        gpa.free(h.buf);
        gpa.free(h.meta);
    }

    /// Esquece tudo (a câmera recomeçou, o DAVE trocou de chave).
    pub fn limpa(h: *Historico) void {
        @memset(h.meta, .{});
    }

    pub fn guarda(h: *Historico, seq: u16, ts: u32, marker: bool, carga: []const u8) void {
        if (carga.len > max_carga + 8) return;
        const i = seq % n;
        @memcpy(h.buf[i * vaga ..][0..carga.len], carga);
        h.meta[i] = .{ .seq = seq, .ts = ts, .len = @intCast(carga.len), .marker = marker, .valido = true };
    }

    pub const Guardado = struct { ts: u32, marker: bool, carga: []const u8 };

    /// O pacote `seq`, se ainda está aqui e não foi mandado de novo há menos de `intervalo_ms`.
    pub fn reenviar(h: *Historico, seq: u16, now: i64, intervalo_ms: i64) ?Guardado {
        const i = seq % n;
        const m = &h.meta[i];
        if (!m.valido or m.seq != seq) return null;
        if (m.reenviado_ms != 0 and now - m.reenviado_ms < intervalo_ms) return null;
        m.reenviado_ms = now;
        return .{ .ts = m.ts, .marker = m.marker, .carga = h.buf[i * vaga ..][0..m.len] };
    }
};

// --- RTCP que chega ----------------------------------------------------------------

pub const max_nacks = 128;

/// O que o RTCP disse sobre o nosso vídeo.
pub const Retorno = struct {
    /// PLI ou FIR para o nosso SSRC: mandar um quadro-chave.
    chave: bool = false,
    nacks: [max_nacks]u16 = undefined,
    n_nacks: usize = 0,
    /// REMB: o teto de banda que o servidor estima para nós (bps).
    remb: ?u32 = null,
    /// A fração perdida (0..255) dos relatórios de recepção do nosso SSRC.
    perda_rr: ?u8 = null,
    /// O retorno de transporte (transport-cc): quantos chegaram e quantos não.
    tcc_chegaram: u32 = 0,
    tcc_perdidos: u32 = 0,

    pub fn nackSlice(r: *const Retorno) []const u16 {
        return r.nacks[0..r.n_nacks];
    }

    fn addNack(r: *Retorno, seq: u16) void {
        if (r.n_nacks == max_nacks) return;
        for (r.nacks[0..r.n_nacks]) |x| if (x == seq) return;
        r.nacks[r.n_nacks] = seq;
        r.n_nacks += 1;
    }
};

/// Lê um RTCP composto (já sem a criptografia do transporte). `ssrc`: o nosso de vídeo.
/// false: malformado (nada do que veio vale).
pub fn leRtcp(pacote: []const u8, ssrc: u32, out: *Retorno) bool {
    var r: Retorno = .{};
    var p = pacote;
    if (p.len < 4) return false;
    while (p.len > 0) {
        if (p.len < 4 or p[0] >> 6 != 2) return false;
        const tam = (@as(usize, std.mem.readInt(u16, p[2..4], .big)) + 1) * 4;
        if (tam > p.len) return false;
        var x = p[0..tam];
        if (x[0] & 0x20 != 0) {
            // Enchimento: só no último do composto.
            const pad = x[tam - 1];
            if (tam != p.len or pad == 0 or pad > tam - 4) return false;
            x = x[0 .. tam - pad];
        }
        const contagem = x[0] & 0x1F;
        switch (x[1]) {
            200, 201 => {
                const ini: usize = if (x[1] == 200) 28 else 8;
                if (x.len < ini + @as(usize, contagem) * 24) return false;
                for (0..contagem) |k| {
                    const b = x[ini + k * 24 ..][0..24];
                    if (std.mem.readInt(u32, b[0..4], .big) == ssrc) r.perda_rr = @max(r.perda_rr orelse 0, b[4]);
                }
            },
            205 => {
                if (x.len < 12) return false;
                const media = std.mem.readInt(u32, x[8..12], .big);
                switch (contagem) {
                    // NACK genérico: PID e a máscara dos 16 seguintes.
                    1 => if (media == ssrc) {
                        var i: usize = 12;
                        while (i + 4 <= x.len) : (i += 4) {
                            const pid = std.mem.readInt(u16, x[i..][0..2], .big);
                            const blp = std.mem.readInt(u16, x[i + 2 ..][0..2], .big);
                            r.addNack(pid);
                            for (0..16) |b| if (blp & (@as(u16, 1) << @intCast(b)) != 0) r.addNack(pid +% @as(u16, @intCast(b + 1)));
                        }
                    },
                    15 => if (!leTcc(x, &r)) return false,
                    else => {},
                }
            },
            206 => {
                if (x.len < 12) return false;
                const media = std.mem.readInt(u32, x[8..12], .big);
                switch (contagem) {
                    1 => if (media == ssrc) {
                        r.chave = true;
                    },
                    // FIR: cada entrada é o SSRC e o número do pedido.
                    4 => {
                        var i: usize = 12;
                        while (i + 8 <= x.len) : (i += 8) if (std.mem.readInt(u32, x[i..][0..4], .big) == ssrc) {
                            r.chave = true;
                        };
                    },
                    15 => if (x.len >= 20 and std.mem.eql(u8, x[12..16], "REMB")) {
                        const n_ssrc: usize = x[16];
                        if (x.len < 20 + n_ssrc * 4) return false;
                        const exp: u5 = @intCast(x[17] >> 2);
                        const mant: u32 = (@as(u32, x[17] & 3) << 16) | (@as(u32, x[18]) << 8) | x[19];
                        const bps: u64 = @as(u64, mant) << exp;
                        for (0..n_ssrc) |k| if (std.mem.readInt(u32, x[20 + k * 4 ..][0..4], .big) == ssrc) {
                            const v: u32 = @intCast(@min(bps, std.math.maxInt(u32)));
                            r.remb = @min(r.remb orelse v, v);
                        };
                    },
                    else => {},
                }
            },
            else => {},
        }
        p = p[tam..];
    }
    out.* = r;
    return true;
}

/// O retorno de transporte (o rascunho do transport-cc): o estado de cada pacote, em
/// pedaços de 2 bytes (sequência de iguais, ou um vetor de 14 bits de 1 ou 7 de 2).
fn leTcc(x: []const u8, r: *Retorno) bool {
    if (x.len < 20) return false;
    var restam: u32 = std.mem.readInt(u16, x[14..16], .big);
    var i: usize = 20;
    while (restam > 0) {
        if (i + 2 > x.len) return false;
        const ch = std.mem.readInt(u16, x[i..][0..2], .big);
        i += 2;
        if (ch & 0x8000 == 0) {
            const simbolo = (ch >> 13) & 3;
            const n = @min(@as(u32, ch & 0x1FFF), restam);
            if (n == 0) return false;
            if (simbolo == 0) r.tcc_perdidos += n else r.tcc_chegaram += n;
            restam -= n;
        } else if (ch & 0x4000 == 0) {
            var k: u4 = 0;
            while (k < 14 and restam > 0) : (k += 1) {
                if ((ch >> (13 - k)) & 1 == 0) r.tcc_perdidos += 1 else r.tcc_chegaram += 1;
                restam -= 1;
            }
        } else {
            var k: u4 = 0;
            while (k < 7 and restam > 0) : (k += 1) {
                if ((ch >> (12 - 2 * @as(u4, k))) & 3 == 0) r.tcc_perdidos += 1 else r.tcc_chegaram += 1;
                restam -= 1;
            }
        }
    }
    return true;
}

// --- RTCP que sai ------------------------------------------------------------------

/// Relatório de quem manda (SR, RFC 3550): os 8 primeiros bytes vão em claro, os 20 do
/// relógio e das contagens vão cifrados (como o PLI de net/voice.zig).
pub const Sr = struct { cab: [8]u8, corpo: [20]u8 };

/// `unix_ms`: o relógio de parede agora; `ts`: o relógio RTP do vídeo agora (90 kHz).
pub fn sr(ssrc: u32, unix_ms: i64, ts: u32, pacotes: u32, octetos: u32) Sr {
    var out: Sr = .{ .cab = .{ 0x80, 200, 0, 6, 0, 0, 0, 0 }, .corpo = undefined };
    std.mem.writeInt(u32, out.cab[4..8], ssrc, .big);
    const ms: u64 = @intCast(@max(unix_ms, 0));
    // O NTP conta desde 1900.
    const segundos: u32 = @truncate(ms / 1000 + 2_208_988_800);
    const fracao: u32 = @truncate(((ms % 1000) << 32) / 1000);
    std.mem.writeInt(u32, out.corpo[0..4], segundos, .big);
    std.mem.writeInt(u32, out.corpo[4..8], fracao, .big);
    std.mem.writeInt(u32, out.corpo[8..12], ts, .big);
    std.mem.writeInt(u32, out.corpo[12..16], pacotes, .big);
    std.mem.writeInt(u32, out.corpo[16..20], octetos, .big);
    return out;
}

// --- Banda e quadros-chave ---------------------------------------------------------

/// A taxa do codificador: começa no alvo da resolução, desce com perda ou com o teto do REMB
/// e volta a subir devagar quando a rede limpa.
pub const Taxa = struct {
    alvo: u32,
    atual: u32,
    teto: u32 = std.math.maxInt(u32),
    min: u32 = 150_000,
    subiu_ms: i64 = 0,

    pub fn init(alvo: u32) Taxa {
        return .{ .alvo = alvo, .atual = alvo };
    }

    pub fn remb(tx: *Taxa, bps: u32) void {
        tx.teto = @max(bps, tx.min);
        if (tx.atual > tx.teto) tx.atual = tx.teto;
    }

    /// `fracao`: quanto se perdeu (0..1) desde o último relatório.
    pub fn perda(tx: *Taxa, fracao: f32, now: i64) void {
        if (fracao > 0.10) {
            const novo: f32 = @as(f32, @floatFromInt(tx.atual)) * (1 - 0.5 * fracao);
            tx.atual = @max(tx.min, @as(u32, @intFromFloat(novo)));
            tx.subiu_ms = now;
        } else if (fracao < 0.02 and now - tx.subiu_ms >= 1000) {
            const novo = @as(u64, tx.atual) * 108 / 100;
            tx.atual = @intCast(@min(novo, @min(tx.alvo, tx.teto)));
            tx.subiu_ms = now;
        }
    }

    pub fn valor(tx: *const Taxa) u32 {
        return std.math.clamp(tx.atual, tx.min, @max(tx.min, @min(tx.alvo, tx.teto)));
    }
};

/// No máximo uma vez a cada `ms` (pedir quadro-chave ao codificador).
pub const Limite = struct {
    ms: i64,
    ultimo: i64 = std.math.minInt(i64) / 2,

    pub fn pode(l: *Limite, now: i64) bool {
        if (now - l.ultimo < l.ms) return false;
        l.ultimo = now;
        return true;
    }

    pub fn zera(l: *Limite) void {
        l.ultimo = std.math.minInt(i64) / 2;
    }
};

/// A corrente de quadros: um quadro que não é chave depende do anterior. Se algum ficou
/// para trás (fila cheia, troca de chave do DAVE), só um quadro-chave recomeça.
pub const Corrente = struct {
    proximo: ?u64 = null,

    pub fn aceita(c: *Corrente, numero: u64, chave: bool) bool {
        if (chave or (c.proximo != null and c.proximo.? == numero)) {
            c.proximo = numero +% 1;
            return true;
        }
        c.proximo = null;
        return false;
    }

    pub fn quebra(c: *Corrente) void {
        c.proximo = null;
    }
};

/// O relógio RTP do vídeo (90 kHz) de um instante em ms.
pub fn ts90(ms: i64) u32 {
    return @truncate(@as(u64, @bitCast(ms)) *% 90);
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

/// Recebe o que o montador de core/video_rtp.zig entregou.
const Coleta = struct {
    gpa: std.mem.Allocator,
    quadros: std.ArrayList([]u8) = .empty,
    perdas: usize = 0,

    pub fn quadro(c: *Coleta, q: []const u8, ts: u32) void {
        _ = ts;
        c.quadros.append(c.gpa, c.gpa.dupe(u8, q) catch @panic("oom")) catch @panic("oom");
    }
    pub fn perda(c: *Coleta) void {
        c.perdas += 1;
    }
    fn deinit(c: *Coleta) void {
        for (c.quadros.items) |q| c.gpa.free(q);
        c.quadros.deinit(c.gpa);
    }
};

fn volta(codec: rtp.Codec, p: *const Pedacos, col: *Coleta, seq0: u16) void {
    var m = rtp.Montador.init(t.allocator, codec);
    defer m.deinit();
    for (0..p.lista.items.len) |i| m.push(.{ .seq = seq0 +% @as(u16, @intCast(i)), .ts = 9000, .marker = p.lista.items[i].marker, .dados = p.carga(i) }, 0, col);
}

test "vídeo envio: H.264 em NAL único, STAP-A e FU-A volta igual pelo montador" {
    const gpa = t.allocator;
    // SPS, PPS e SEI pequenos, um IDR de 3000 bytes e um NAL de 500.
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(gpa);
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x67, 0x42, 0xc0, 0x1f, 0xda });
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x68, 0xce, 0x3c, 0x80 });
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x06, 0x05, 0x01, 0x80 });
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x65 });
    for (0..3000) |i| try q.append(gpa, @intCast(i % 251 + 2));
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x41 });
    for (0..500) |i| try q.append(gpa, @intCast(i % 200 + 3));
    var p: Pedacos = .{};
    defer p.deinit(gpa);
    try empacotaH264(gpa, q.items, max_carga, &p);
    // Um STAP-A com os três pequenos, três FU-A do IDR e o NAL de 500 sozinho.
    try t.expectEqual(@as(usize, 5), p.lista.items.len);
    try t.expectEqual(@as(u8, 24), p.carga(0)[0] & 0x1F);
    try t.expectEqual(@as(u8, 0x60), p.carga(0)[0] & 0x60);
    try t.expectEqual(@as(u8, 28), p.carga(1)[0] & 0x1F);
    try t.expectEqual(@as(u8, 0x85), p.carga(1)[1]);
    try t.expectEqual(@as(u8, 0x05), p.carga(2)[1]);
    try t.expectEqual(@as(u8, 0x45), p.carga(3)[1]);
    try t.expectEqual(@as(u8, 0x41), p.carga(4)[0]);
    for (p.lista.items, 0..) |x, i| {
        try t.expect(x.len <= max_carga);
        try t.expectEqual(i == 4, x.marker);
    }
    var col: Coleta = .{ .gpa = gpa };
    defer col.deinit();
    volta(.h264, &p, &col, 65534);
    try t.expectEqual(@as(usize, 0), col.perdas);
    try t.expectEqual(@as(usize, 1), col.quadros.items.len);
    try t.expectEqualSlices(u8, q.items, col.quadros.items[0]);
    try t.expect(rtp.ehChave(.h264, col.quadros.items[0]));
}

test "vídeo envio: códigos de início de 3 bytes também, e quadro sem NAL é erro" {
    const gpa = t.allocator;
    var p: Pedacos = .{};
    defer p.deinit(gpa);
    try empacotaH264(gpa, &.{ 0, 0, 1, 0x41, 0x9a, 0x02 }, max_carga, &p);
    try t.expectEqual(@as(usize, 1), p.lista.items.len);
    try t.expectEqualSlices(u8, &.{ 0x41, 0x9a, 0x02 }, p.carga(0));
    try t.expectError(error.Quebrado, empacotaH264(gpa, &.{ 1, 2, 3, 4 }, max_carga, &p));
    try t.expectError(error.Quebrado, empacotaH264(gpa, &.{ 0, 0, 1, 0x81, 1 }, max_carga, &p));
}

test "vídeo envio: VP8 com o descritor e o PictureID volta igual e é quadro-chave" {
    const gpa = t.allocator;
    var q: [2500]u8 = undefined;
    // Cabeçalho de quadro-chave (P = 0) com o código 9d 01 2a.
    q[0..10].* = .{ 0x10, 0x02, 0x00, 0x9d, 0x01, 0x2a, 0x40, 0x01, 0xf0, 0x00 };
    for (q[10..], 0..) |*b, i| b.* = @intCast(i % 255);
    var p: Pedacos = .{};
    defer p.deinit(gpa);
    try empacotaVp8(gpa, &q, max_carga, 0x1234, &p);
    try t.expectEqual(@as(usize, 3), p.lista.items.len);
    try t.expectEqualSlices(u8, &.{ 0x90, 0x80, 0x92, 0x34 }, p.carga(0)[0..4]);
    try t.expectEqualSlices(u8, &.{ 0x80, 0x80, 0x92, 0x34 }, p.carga(1)[0..4]);
    try t.expect(p.lista.items[2].marker and !p.lista.items[1].marker);
    var col: Coleta = .{ .gpa = gpa };
    defer col.deinit();
    volta(.vp8, &p, &col, 10);
    try t.expectEqual(@as(usize, 1), col.quadros.items.len);
    try t.expectEqualSlices(u8, &q, col.quadros.items[0]);
    try t.expect(rtp.ehChave(.vp8, col.quadros.items[0]));
}

/// Os ids dos elementos de uma extensão de um byte (para ver o que foi e o que não foi).
fn idsDaExtensao(el: []const u8, out: *[8]u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < el.len) {
        if (el[i] == 0) {
            i += 1;
            continue;
        }
        const id = el[i] >> 4;
        const len: usize = (el[i] & 0x0F) + 1;
        if (id == 15 or i + 1 + len > el.len) break;
        out[n] = id;
        n += 1;
        i += 1 + len;
    }
    return out[0..n];
}

test "vídeo envio: cabeçalho com a extensão do vídeo (transporte, tipo de conteúdo, RID) e o RTX" {
    var cab: [16]u8 = undefined;
    var el: [ext_bytes]u8 = undefined;
    var ids: [8]u8 = undefined;
    // A câmera: transporte e RID, sem o atraso de exibição (id 6) e sem o tipo de conteúdo.
    cabecalho(&cab, &el, 101, true, 0xABCD, 0x01020304, 0xDEADBEEF, .{ .transporte = 0x0102 });
    try t.expectEqualSlices(u8, &.{ 0x90, 0x80 | 101, 0xAB, 0xCD, 1, 2, 3, 4, 0xDE, 0xAD, 0xBE, 0xEF, 0xBE, 0xDE, 0, 3 }, &cab);
    try t.expectEqualSlices(u8, &.{ 0x51, 1, 2, 0xB2, '1', '0', '0', 0, 0, 0, 0, 0 }, &el);
    try t.expectEqualSlices(u8, &.{ 5, 11 }, idsDaExtensao(&el, &ids));
    // A tela: o tipo de conteúdo (id 7) com 1 entre o transporte e o RID.
    cabecalho(&cab, &el, 101, false, 1, 2, 3, .{ .transporte = 0x0304, .tela = true });
    try t.expectEqualSlices(u8, &.{ 0x51, 3, 4, 0x70, 1, 0xB2, '1', '0', '0', 0, 0, 0 }, &el);
    try t.expectEqualSlices(u8, &.{ 5, 7, 11 }, idsDaExtensao(&el, &ids));
    // O RTX: o RID reparado (id 12), na tela também com o tipo de conteúdo.
    cabecalho(&cab, &el, 102, false, 1, 2, 3, .{ .transporte = 7, .reparo = true });
    try t.expectEqual(@as(u8, 102), cab[1]);
    try t.expectEqualSlices(u8, &.{ 5, 12 }, idsDaExtensao(&el, &ids));
    cabecalho(&cab, &el, 102, false, 1, 2, 3, .{ .transporte = 7, .reparo = true, .tela = true });
    try t.expectEqualSlices(u8, &.{ 5, 7, 12 }, idsDaExtensao(&el, &ids));
    try t.expectEqualSlices(u8, "100", el[6..9]);
    // O RTX leva a sequência original na frente; o lado que recebe (core/video_rtp.zig) tira.
    var b: [16]u8 = undefined;
    const r = cargaRtx(&b, 0x7788, &.{ 9, 8, 7 }).?;
    const o = rtp.rtxOriginal(r).?;
    try t.expectEqual(@as(u16, 0x7788), o.seq);
    try t.expectEqualSlices(u8, &.{ 9, 8, 7 }, o.dados);
    try t.expect(cargaRtx(b[0..3], 1, &.{ 1, 2 }) == null);
}

/// Um RTCP composto montado à mão para os testes.
fn rtcpPacote(buf: *std.ArrayList(u8), pt: u8, fmt: u5, corpo: []const u8) !void {
    const palavras: u16 = @intCast((4 + corpo.len) / 4 - 1);
    try buf.appendSlice(t.allocator, &.{ 0x80 | @as(u8, fmt), pt });
    var l: [2]u8 = undefined;
    std.mem.writeInt(u16, &l, palavras, .big);
    try buf.appendSlice(t.allocator, &l);
    try buf.appendSlice(t.allocator, corpo);
}

test "vídeo envio: NACK manda de novo pelo RTX, PLI e FIR pedem quadro-chave" {
    const gpa = t.allocator;
    const nosso: u32 = 0x1111;
    var h = try Historico.init(gpa);
    defer h.deinit(gpa);
    for (0..20) |i| {
        const seq: u16 = @truncate(65530 + i);
        var c: [3]u8 = .{ @intCast(i), 0xAA, 0xBB };
        h.guarda(seq, 3000, i == 19, &c);
    }
    var comp: std.ArrayList(u8) = .empty;
    defer comp.deinit(gpa);
    // NACK: 65535 e a máscara com o 2º e o 4º seguintes (1 e 3).
    try rtcpPacote(&comp, 205, 1, &.{ 0, 0, 0, 9, 0, 0, 0x11, 0x11, 0xFF, 0xFF, 0x00, 0x0A });
    // PLI para outro SSRC (não é conosco) e um FIR para o nosso.
    try rtcpPacote(&comp, 206, 1, &.{ 0, 0, 0, 9, 0, 0, 0x22, 0x22 });
    try rtcpPacote(&comp, 206, 4, &.{ 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0x11, 0x11, 5, 0, 0, 0 });
    var r: Retorno = .{};
    try t.expect(leRtcp(comp.items, nosso, &r));
    try t.expect(r.chave);
    try t.expectEqualSlices(u16, &.{ 65535, 1, 3 }, r.nackSlice());
    // O que pediram está no histórico e vira RTX; mandado agora, não vai de novo em 100 ms.
    const g = h.reenviar(65535, 1000, 100).?;
    try t.expectEqual(@as(u8, 5), g.carga[0]);
    try t.expect(h.reenviar(65535, 1050, 100) == null);
    try t.expect(h.reenviar(65535, 1101, 100) != null);
    try t.expect(h.reenviar(3, 1000, 100) != null);
    // Velho demais (já sobrescrito) ou nunca mandado: nada.
    try t.expect(h.reenviar(100, 1000, 100) == null);
    // PLI para o nosso.
    comp.clearRetainingCapacity();
    try rtcpPacote(&comp, 206, 1, &.{ 0, 0, 0, 9, 0, 0, 0x11, 0x11 });
    r = .{};
    try t.expect(leRtcp(comp.items, nosso, &r));
    try t.expect(r.chave and r.n_nacks == 0);
    // Malformado (tamanho maior que o pacote): nada vale.
    r = .{};
    try t.expect(!leRtcp(&.{ 0x81, 206, 0, 9, 0, 0, 0, 1 }, nosso, &r));
    try t.expect(!r.chave);
}

test "vídeo envio: REMB, relatório de recepção e transport-cc dão a banda e a perda" {
    const gpa = t.allocator;
    const nosso: u32 = 0x00ABCDEF;
    var comp: std.ArrayList(u8) = .empty;
    defer comp.deinit(gpa);
    // RR com um bloco do nosso SSRC: 64/256 perdidos.
    var rr: [4 + 24]u8 = @splat(0);
    std.mem.writeInt(u32, rr[4..8], nosso, .big);
    rr[8] = 64;
    try rtcpPacote(&comp, 201, 1, &rr);
    // REMB de 1.500.000 bps (mantissa 187500 = 0x2DC6C, expoente 3) para o nosso.
    var remb: [20]u8 = @splat(0);
    @memcpy(remb[8..12], "REMB");
    remb[12] = 1;
    remb[13] = (3 << 2) | 0x02;
    remb[14] = 0xDC;
    remb[15] = 0x6C;
    std.mem.writeInt(u32, remb[16..20], nosso, .big);
    try rtcpPacote(&comp, 206, 15, &remb);
    // transport-cc: 20 pacotes: 10 chegaram (sequência de iguais), depois um vetor de 14
    // com 4 perdidos e um de 2 bits com 6 (2 perdidos).
    var tcc: [8 + 8 + 6]u8 = @splat(0);
    std.mem.writeInt(u16, tcc[10..12], 30, .big);
    std.mem.writeInt(u16, tcc[16..18], (1 << 13) | 10, .big);
    std.mem.writeInt(u16, tcc[18..20], 0x8000 | 0b11_0011_1111_1100, .big);
    std.mem.writeInt(u16, tcc[20..22], 0xC000 | 0b01_00_10_00_01_01_01, .big);
    try rtcpPacote(&comp, 205, 15, &(tcc ++ [2]u8{ 0, 0 }));
    var r: Retorno = .{};
    try t.expect(leRtcp(comp.items, nosso, &r));
    try t.expectEqual(@as(?u32, 1_500_000), r.remb);
    try t.expectEqual(@as(?u8, 64), r.perda_rr);
    try t.expectEqual(@as(u32, 10 + 10 + 4), r.tcc_chegaram);
    try t.expectEqual(@as(u32, 4 + 2), r.tcc_perdidos);
    // A taxa: o REMB vira o teto; perda grande desce; rede limpa sobe devagar até o alvo.
    var tx = Taxa.init(2_500_000);
    tx.remb(r.remb.?);
    try t.expectEqual(@as(u32, 1_500_000), tx.valor());
    tx.perda(0.3, 1000);
    try t.expect(tx.valor() < 1_300_000);
    const baixa = tx.valor();
    tx.perda(0.0, 1500);
    try t.expectEqual(baixa, tx.valor());
    tx.perda(0.0, 2100);
    try t.expect(tx.valor() > baixa);
    for (0..50) |k| tx.perda(0.0, 3000 + @as(i64, @intCast(k)) * 1100);
    try t.expectEqual(@as(u32, 1_500_000), tx.valor());
    tx.remb(10);
    try t.expectEqual(tx.min, tx.valor());
}

test "vídeo envio: SR, quadros-chave no máximo a cada tanto e a corrente dos quadros" {
    const s = sr(0x01020304, 1_700_000_000_500, 90_000, 10, 12_345);
    try t.expectEqualSlices(u8, &.{ 0x80, 200, 0, 6, 1, 2, 3, 4 }, &s.cab);
    try t.expectEqual(@as(u32, 1_700_000_000 + 2_208_988_800), std.mem.readInt(u32, s.corpo[0..4], .big));
    try t.expectEqual(@as(u32, 1 << 31), std.mem.readInt(u32, s.corpo[4..8], .big));
    try t.expectEqual(@as(u32, 12_345), std.mem.readInt(u32, s.corpo[16..20], .big));
    var l: Limite = .{ .ms = 300 };
    try t.expect(l.pode(0));
    try t.expect(!l.pode(299));
    try t.expect(l.pode(300));
    l.zera();
    try t.expect(l.pode(301));
    var c: Corrente = .{};
    try t.expect(!c.aceita(0, false));
    try t.expect(c.aceita(1, true));
    try t.expect(c.aceita(2, false));
    try t.expect(!c.aceita(4, false));
    try t.expect(!c.aceita(5, false));
    try t.expect(c.aceita(6, true));
    c.quebra();
    try t.expect(!c.aceita(7, false));
    try t.expectEqual(@as(u32, 90), ts90(1));
}
