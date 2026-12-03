//! Vídeo que chega numa call ou numa transmissão: do pacote RTP ao quadro inteiro, sem
//! rede nem SDL (testável). A thread de voz (net/voice.zig, por net/video_recebe.zig)
//! entrega aqui cada pacote de vídeo já tirado do transporte e recebe de volta os quadros
//! completos, ainda com o DAVE por cima. Decifrar o DAVE e decodificar é com quem chama.
//!
//!  - H.264 (RFC 6184, modo 1): NAL único, STAP-A e FU-A. O quadro sai em Annex B com o
//!    código de início de 4 bytes antes de cada NAL: é o que o DAVE cifrou do outro lado.
//!  - VP8 (RFC 7741): o descritor sai, o resto é o quadro.
//!  - AV1 (a especificação RTP do AOM): o cabeçalho de agregação sai e cada OBU volta com
//!    o tamanho (LEB128), menos o último do quadro, que vai sem: o DAVE do outro lado
//!    tirou o tamanho dele para pendurar o rodapé no fim.
//!
//! A ordem: o pacote que chega antes da hora espera um pouco (`espera_buraco_ms`) numa
//! fila pequena. Buraco que não fecha é perda: o quadro do meio vai fora, quem chama pede
//! um quadro-chave (PLI) e só volta a decodificar a partir dele. Nesta fase não há NACK.
const std = @import("std");

pub const Codec = enum(u8) {
    h264,
    vp8,
    av1,

    pub fn dave(c: Codec) u8 {
        // Os números do libdave (DAVE_CODEC_*): VP8 2, H264 4, AV1 6.
        return switch (c) {
            .vp8 => 2,
            .h264 => 4,
            .av1 => 6,
        };
    }
};

/// Os números de payload que anunciamos no Select Protocol. São nossos: o Discord manda o
/// vídeo de cada um com o número que quem recebe escolheu. A ordem é a preferência
/// (`priority` 1000, 2000…), a mesma da documentação: AV1, depois H264, depois VP8.
pub const Tipo = struct { codec: Codec, nome: []const u8, pt: u7, rtx: u7 };
pub const tipos = [_]Tipo{
    .{ .codec = .av1, .nome = "AV1", .pt = 105, .rtx = 106 },
    .{ .codec = .h264, .nome = "H264", .pt = 101, .rtx = 102 },
    .{ .codec = .vp8, .nome = "VP8", .pt = 103, .rtx = 104 },
};

pub const Pt = struct { codec: Codec, rtx: bool };

/// De quem é este número de payload (null: não é vídeo nosso; o Opus é 120).
pub fn doPt(pt: u8) ?Pt {
    for (tipos) |tp| {
        if (pt == tp.pt) return .{ .codec = tp.codec, .rtx = false };
        if (pt == tp.rtx) return .{ .codec = tp.codec, .rtx = true };
    }
    return null;
}

/// Teto de um quadro montado (um quadro-chave de 1080p fica bem abaixo).
pub const max_quadro: usize = 4 << 20;
/// Quanto um buraco na sequência espera o pacote que falta antes de virar perda.
pub const espera_buraco_ms: i64 = 60;
/// Pacotes adiantados guardados enquanto o buraco não fecha (encheu: perda).
pub const max_fila = 96;
/// Mais atrasado que isso não é fora de ordem: a sequência recomeçou.
const max_atraso: i16 = 512;
/// Mais adiantado que isso também: recomeça do pacote que chegou.
const max_salto: i16 = 3000;

pub const Pacote = struct { seq: u16, ts: u32, marker: bool, dados: []const u8 };

pub const Erro = error{ Quebrado, NaoSuportado, Grande, OutOfMemory };

/// O que a montagem contou desde a última leitura (LARPER_VOICE_DEBUG).
pub const Stats = struct {
    quadros: u32 = 0,
    perdas: u32 = 0,
    atrasados: u32 = 0,
    descartados: u32 = 0,
    recomecos: u32 = 0,
};

const Guardado = struct { seq: u16, ts: u32, marker: bool, dados: []u8 };

/// Um SSRC de vídeo: monta os quadros dele em ordem. `sink` recebe
/// `quadro(dados: []const u8, ts: u32)` (os bytes valem só durante a chamada) e
/// `perda()` (pedir um quadro-chave).
pub const Montador = struct {
    gpa: std.mem.Allocator,
    codec: Codec,
    estado: Estado = .perdido,
    iniciado: bool = false,
    /// O próximo número de sequência esperado.
    prox: u16 = 0,
    ts_atual: u32 = 0,
    /// O relógio do quadro que se perdeu (o que vier com ele também vai fora).
    ts_perdido: ?u32 = null,
    quadro: std.ArrayList(u8) = .empty,
    d: Desemp = .{},
    fila: [max_fila]Guardado = undefined,
    n_fila: usize = 0,
    /// Desde quando há um buraco esperando (0 = nenhum).
    buraco_desde: i64 = 0,
    stats: Stats = .{},

    const Estado = enum {
        /// O último pacote fechou um quadro: o próximo abre outro.
        livre,
        montando,
        /// Depois de uma perda (ou no começo): espera um começo de quadro.
        perdido,
    };

    pub fn init(gpa: std.mem.Allocator, codec: Codec) Montador {
        return .{ .gpa = gpa, .codec = codec };
    }

    pub fn deinit(m: *Montador) void {
        m.limpaFila();
        m.quadro.deinit(m.gpa);
        m.d.parcial.deinit(m.gpa);
    }

    /// Outro codec no mesmo SSRC (a sessão mudou de codec): tudo do zero.
    pub fn trocaCodec(m: *Montador, codec: Codec) void {
        if (codec == m.codec) return;
        m.codec = codec;
        m.recomeca(m.prox);
    }

    fn limpaFila(m: *Montador) void {
        for (m.fila[0..m.n_fila]) |g| m.gpa.free(g.dados);
        m.n_fila = 0;
        m.buraco_desde = 0;
    }

    fn recomeca(m: *Montador, seq: u16) void {
        m.limpaFila();
        m.quadro.clearRetainingCapacity();
        m.d.reset();
        m.estado = .perdido;
        m.ts_perdido = null;
        m.prox = seq;
        m.stats.recomecos += 1;
    }

    pub fn push(m: *Montador, p: Pacote, now: i64, sink: anytype) void {
        if (!m.iniciado) {
            m.iniciado = true;
            m.prox = p.seq;
        }
        const dist: i16 = @bitCast(p.seq -% m.prox);
        if (dist < -max_atraso or dist >= max_salto) {
            m.recomeca(p.seq);
            sink.perda();
        } else if (dist < 0) {
            m.stats.atrasados += 1;
            return;
        }
        if (p.seq == m.prox) {
            m.consome(p.seq, p.ts, p.marker, p.dados, sink);
            m.drena(sink);
            m.buraco_desde = if (m.n_fila > 0) now else 0;
        } else {
            m.guarda(p) catch {
                m.desiste(now, sink);
                return;
            };
            if (m.buraco_desde == 0) m.buraco_desde = now;
            if (m.n_fila == max_fila) m.desiste(now, sink);
        }
        m.tick(now, sink);
    }

    /// Um buraco velho demais vira perda (chamado também sem pacote novo).
    pub fn tick(m: *Montador, now: i64, sink: anytype) void {
        if (m.n_fila > 0 and m.buraco_desde != 0 and now - m.buraco_desde >= espera_buraco_ms) m.desiste(now, sink);
    }

    fn guarda(m: *Montador, p: Pacote) !void {
        for (m.fila[0..m.n_fila]) |g| if (g.seq == p.seq) return;
        if (m.n_fila == max_fila) return error.Cheia;
        const copia = try m.gpa.dupe(u8, p.dados);
        m.fila[m.n_fila] = .{ .seq = p.seq, .ts = p.ts, .marker = p.marker, .dados = copia };
        m.n_fila += 1;
    }

    /// Os guardados que agora vêm na ordem.
    fn drena(m: *Montador, sink: anytype) void {
        while (m.n_fila > 0) {
            const i = for (m.fila[0..m.n_fila], 0..) |g, k| {
                if (g.seq == m.prox) break k;
            } else return;
            const g = m.fila[i];
            m.fila[i] = m.fila[m.n_fila - 1];
            m.n_fila -= 1;
            m.consome(g.seq, g.ts, g.marker, g.dados, sink);
            m.gpa.free(g.dados);
        }
    }

    /// O buraco não fechou: o que faltava se perdeu. Segue do guardado mais antigo.
    fn desiste(m: *Montador, now: i64, sink: anytype) void {
        sink.perda();
        m.stats.perdas += 1;
        m.ts_perdido = if (m.estado == .montando) m.ts_atual else null;
        m.estado = .perdido;
        m.quadro.clearRetainingCapacity();
        m.d.reset();
        if (m.n_fila == 0) {
            m.buraco_desde = 0;
            return;
        }
        var menor: i16 = std.math.maxInt(i16);
        for (m.fila[0..m.n_fila]) |g| menor = @min(menor, @as(i16, @bitCast(g.seq -% m.prox)));
        m.prox +%= @bitCast(menor);
        m.drena(sink);
        m.buraco_desde = if (m.n_fila > 0) now else 0;
    }

    fn consome(m: *Montador, seq: u16, ts: u32, marker: bool, dados: []const u8, sink: anytype) void {
        m.prox = seq +% 1;
        // Só enchimento (a sonda de banda): conta na sequência e nada mais.
        if (dados.len == 0) return;
        switch (m.estado) {
            .livre => m.comeca(ts),
            .perdido => {
                const novo = m.ts_perdido == null or ts != m.ts_perdido.?;
                if (!novo or !comecaQuadro(m.codec, dados)) {
                    m.stats.descartados += 1;
                    // O fim de um quadro perdido: o próximo pacote abre outro.
                    if (marker) {
                        m.estado = .livre;
                        m.ts_perdido = null;
                    }
                    return;
                }
                m.comeca(ts);
            },
            .montando => if (ts != m.ts_atual) {
                // O quadro de antes acabou sem o marcador.
                m.emite(sink);
                m.comeca(ts);
            },
        }
        m.d.anexa(m.gpa, m.codec, dados, marker, &m.quadro) catch {
            sink.perda();
            m.stats.perdas += 1;
            m.quadro.clearRetainingCapacity();
            m.d.reset();
            m.estado = if (marker) .livre else .perdido;
            m.ts_perdido = if (marker) null else ts;
            return;
        };
        if (marker) {
            m.emite(sink);
            m.estado = .livre;
        }
    }

    fn comeca(m: *Montador, ts: u32) void {
        m.estado = .montando;
        m.ts_atual = ts;
        m.ts_perdido = null;
        m.quadro.clearRetainingCapacity();
        m.d.reset();
    }

    fn emite(m: *Montador, sink: anytype) void {
        defer {
            m.quadro.clearRetainingCapacity();
            m.d.reset();
        }
        if (m.quadro.items.len == 0) return;
        // Um FU-A ou um OBU ainda aberto: faltou o fim (o marcador veio antes).
        if (m.d.fu_aberto or m.d.parcial.items.len > 0) {
            sink.perda();
            m.stats.perdas += 1;
            return;
        }
        m.stats.quadros += 1;
        sink.quadro(m.quadro.items, m.ts_atual);
    }

    pub fn takeStats(m: *Montador) Stats {
        defer m.stats = .{};
        return m.stats;
    }
};

/// O que precisa passar de um pacote para o outro dentro de um quadro.
const Desemp = struct {
    /// H.264: um FU-A começou e não terminou.
    fu_aberto: bool = false,
    /// O próximo pacote é o primeiro do quadro.
    primeiro: bool = true,
    /// AV1: o pedaço do OBU que continua no próximo pacote.
    parcial: std.ArrayList(u8) = .empty,

    fn reset(d: *Desemp) void {
        d.fu_aberto = false;
        d.primeiro = true;
        d.parcial.clearRetainingCapacity();
    }

    fn anexa(d: *Desemp, gpa: std.mem.Allocator, codec: Codec, dados: []const u8, marker: bool, out: *std.ArrayList(u8)) Erro!void {
        if (out.items.len + dados.len + 64 > max_quadro) return error.Grande;
        defer d.primeiro = false;
        switch (codec) {
            .h264 => try h264(d, gpa, dados, out),
            .vp8 => try vp8(d, gpa, dados, out),
            .av1 => try av1(d, gpa, dados, marker, out),
        }
    }
};

const inicio4 = [_]u8{ 0, 0, 0, 1 };

fn h264(d: *Desemp, gpa: std.mem.Allocator, p: []const u8, out: *std.ArrayList(u8)) Erro!void {
    if (p.len < 1 or p[0] & 0x80 != 0) return error.Quebrado;
    const tipo = p[0] & 0x1F;
    switch (tipo) {
        1...23 => {
            if (d.fu_aberto) return error.Quebrado;
            try out.appendSlice(gpa, &inicio4);
            try out.appendSlice(gpa, p);
        },
        // STAP-A: [tamanho u16][NAL] repetidos.
        24 => {
            if (d.fu_aberto) return error.Quebrado;
            var i: usize = 1;
            var n: usize = 0;
            while (i < p.len) {
                if (i + 2 > p.len) return error.Quebrado;
                const len = std.mem.readInt(u16, p[i..][0..2], .big);
                i += 2;
                if (len == 0 or i + len > p.len) return error.Quebrado;
                try out.appendSlice(gpa, &inicio4);
                try out.appendSlice(gpa, p[i .. i + len]);
                i += len;
                n += 1;
            }
            if (n == 0) return error.Quebrado;
        },
        // FU-A: o indicador e o cabeçalho do pedaço (S, E, o tipo do NAL de verdade).
        28 => {
            if (p.len < 3) return error.Quebrado;
            const fuh = p[1];
            const s = fuh & 0x80 != 0;
            const e = fuh & 0x40 != 0;
            if (s) {
                if (d.fu_aberto) return error.Quebrado;
                try out.appendSlice(gpa, &inicio4);
                try out.append(gpa, (p[0] & 0xE0) | (fuh & 0x1F));
                d.fu_aberto = true;
            } else if (!d.fu_aberto) return error.Quebrado;
            try out.appendSlice(gpa, p[2..]);
            if (e) d.fu_aberto = false;
        },
        // STAP-B, MTAP e FU-B são do modo intercalado, que o Discord não usa.
        else => return error.NaoSuportado,
    }
}

/// Onde começa o quadro VP8 dentro do pacote (depois do descritor).
fn vp8Corpo(p: []const u8) ?struct { inicio: usize, s: bool, pid: u3 } {
    if (p.len < 1) return null;
    const b0 = p[0];
    var i: usize = 1;
    if (b0 & 0x80 != 0) {
        if (i >= p.len) return null;
        const b1 = p[i];
        i += 1;
        if (b1 & 0x80 != 0) {
            if (i >= p.len) return null;
            i += if (p[i] & 0x80 != 0) @as(usize, 2) else 1;
        }
        if (b1 & 0x40 != 0) i += 1;
        if (b1 & 0x30 != 0) i += 1;
    }
    if (i > p.len) return null;
    return .{ .inicio = i, .s = b0 & 0x10 != 0, .pid = @intCast(b0 & 0x07) };
}

fn vp8(d: *Desemp, gpa: std.mem.Allocator, p: []const u8, out: *std.ArrayList(u8)) Erro!void {
    const v = vp8Corpo(p) orelse return error.Quebrado;
    // O quadro começa no começo da partição 0.
    if (d.primeiro and !(v.s and v.pid == 0)) return error.Quebrado;
    try out.appendSlice(gpa, p[v.inicio..]);
}

/// Um número LEB128 (até 8 bytes, valor até 32 bits): o valor e quantos bytes usou.
pub fn leb128(p: []const u8) ?struct { v: usize, n: usize } {
    var v: u64 = 0;
    for (p[0..@min(p.len, 8)], 0..) |b, i| {
        v |= @as(u64, b & 0x7F) << @intCast(i * 7);
        if (b & 0x80 == 0) {
            if (v > std.math.maxInt(u32)) return null;
            return .{ .v = @intCast(v), .n = i + 1 };
        }
    }
    return null;
}

fn putLeb128(gpa: std.mem.Allocator, out: *std.ArrayList(u8), value: usize) !void {
    var v = value;
    while (v >= 0x80) {
        try out.append(gpa, @as(u8, @truncate(v)) | 0x80);
        v >>= 7;
    }
    try out.append(gpa, @truncate(v));
}

/// As partes de um OBU: o tamanho do cabeçalho (1 ou 2 bytes) e o conteúdo.
const Obu = struct { cab: usize, corpo: []const u8, tipo: u4, h0: u8, h1: u8 = 0 };

/// Um OBU que vai até o fim de `p` (o tamanho dentro dele, se tiver, tem que bater).
fn obuInteiro(p: []const u8) ?Obu {
    if (p.len < 1) return null;
    const h = p[0];
    if (h & 0x80 != 0) return null;
    const cab: usize = if (h & 0x04 != 0) 2 else 1;
    if (p.len < cab) return null;
    const tipo: u4 = @intCast((h >> 3) & 0x0F);
    if (tipo == 0) return null;
    const h1: u8 = if (cab == 2) p[1] else 0;
    if (h & 0x02 == 0) return .{ .cab = cab, .corpo = p[cab..], .tipo = tipo, .h0 = h, .h1 = h1 };
    const l = leb128(p[cab..]) orelse return null;
    if (cab + l.n + l.v != p.len) return null;
    return .{ .cab = cab, .corpo = p[cab + l.n ..], .tipo = tipo, .h0 = h, .h1 = h1 };
}

fn escreveObu(gpa: std.mem.Allocator, p: []const u8, sem_tamanho: bool, out: *std.ArrayList(u8)) Erro!void {
    const o = obuInteiro(p) orelse return error.Quebrado;
    if (out.items.len + o.cab + 8 + o.corpo.len > max_quadro) return error.Grande;
    try out.append(gpa, if (sem_tamanho) o.h0 & ~@as(u8, 0x02) else o.h0 | 0x02);
    if (o.cab == 2) try out.append(gpa, o.h1);
    if (!sem_tamanho) try putLeb128(gpa, out, o.corpo.len);
    try out.appendSlice(gpa, o.corpo);
}

fn av1(d: *Desemp, gpa: std.mem.Allocator, p: []const u8, marker: bool, out: *std.ArrayList(u8)) Erro!void {
    if (p.len < 2) return error.Quebrado;
    const h = p[0];
    const z = h & 0x80 != 0;
    const y = h & 0x40 != 0;
    const w: usize = (h >> 4) & 0x03;
    // Continuação sem o começo (ou começo com um pedaço ainda aberto): quebrado.
    if (z != (d.parcial.items.len > 0)) return error.Quebrado;
    if (d.primeiro and z) return error.Quebrado;
    var i: usize = 1;
    var n: usize = 0;
    while (i < p.len) {
        n += 1;
        if (n > 64) return error.Quebrado;
        const len = if (w == 0 or n < w) blk: {
            const l = leb128(p[i..]) orelse return error.Quebrado;
            i += l.n;
            break :blk l.v;
        } else p.len - i;
        if (len == 0 or i + len > p.len) return error.Quebrado;
        const elem = p[i .. i + len];
        i += len;
        // O primeiro elemento continua o OBU do pacote anterior; os outros começam um novo.
        if (n > 1 and d.parcial.items.len > 0) return error.Quebrado;
        if (d.parcial.items.len + elem.len > max_quadro) return error.Grande;
        try d.parcial.appendSlice(gpa, elem);
        const ultimo = i == p.len;
        if (ultimo and y) break;
        try escreveObu(gpa, d.parcial.items, marker and ultimo, out);
        d.parcial.clearRetainingCapacity();
    }
    if (n == 0 or (w != 0 and n != w)) return error.Quebrado;
}

/// Este pacote pode ser o primeiro de um quadro? (Depois de uma perda, quando o pacote
/// de antes não chegou.)
pub fn comecaQuadro(codec: Codec, p: []const u8) bool {
    switch (codec) {
        .h264 => {
            if (p.len < 2) return false;
            var tipo = p[0] & 0x1F;
            var prox: ?u8 = p[1];
            if (tipo == 24) {
                if (p.len < 5) return false;
                tipo = p[3] & 0x1F;
                prox = p[4];
            } else if (tipo == 28) {
                if (p.len < 3 or p[1] & 0x80 == 0) return false;
                tipo = p[1] & 0x1F;
                prox = p[2];
            }
            return switch (tipo) {
                // SPS, PPS, delimitador e SEI vêm antes da imagem.
                6, 7, 8, 9 => true,
                // A primeira fatia da imagem: first_mb_in_slice = 0 (um bit 1 em ue(v)).
                1, 5 => if (prox) |b| b & 0x80 != 0 else false,
                else => false,
            };
        },
        .vp8 => {
            const v = vp8Corpo(p) orelse return false;
            return v.s and v.pid == 0;
        },
        .av1 => return p.len >= 2 and p[0] & 0x80 == 0,
    }
}

/// O quadro (já sem o DAVE) é um quadro-chave? Daqui a decodificação pode recomeçar.
pub fn ehChave(codec: Codec, q: []const u8) bool {
    switch (codec) {
        .h264 => {
            var it = NalIter{ .q = q };
            while (it.next()) |nal| if (nal[0] & 0x1F == 5) return true;
            return false;
        },
        // O bit P (o primeiro do cabeçalho) é 0 num quadro-chave, e o código 9d 01 2a vem depois.
        .vp8 => return q.len >= 10 and q[0] & 1 == 0 and q[3] == 0x9d and q[4] == 0x01 and q[5] == 0x2a,
        .av1 => {
            var it = ObuIter{ .q = q };
            while (it.next()) |o| {
                if (o.tipo == 1) return true;
                // Cabeçalho do quadro: show_existing_frame = 0 e frame_type = KEY_FRAME.
                if ((o.tipo == 3 or o.tipo == 6) and o.corpo.len > 0) return o.corpo[0] & 0xE0 == 0;
            }
            return false;
        },
    }
}

/// Os NALs de um quadro em Annex B (códigos de início de 3 ou 4 bytes).
pub const NalIter = struct {
    q: []const u8,
    at: usize = 0,

    fn inicio(q: []const u8, from: usize) ?struct { pos: usize, len: usize } {
        var i = from;
        while (i + 3 <= q.len) : (i += 1) {
            if (q[i] == 0 and q[i + 1] == 0) {
                if (q[i + 2] == 1) return .{ .pos = i, .len = 3 };
                if (q[i + 2] == 0 and i + 4 <= q.len and q[i + 3] == 1) return .{ .pos = i, .len = 4 };
            }
        }
        return null;
    }

    pub fn next(it: *NalIter) ?[]const u8 {
        while (inicio(it.q, it.at)) |s| {
            const nal = s.pos + s.len;
            const fim = if (inicio(it.q, nal)) |e| e.pos else it.q.len;
            it.at = fim;
            if (fim > nal) return it.q[nal..fim];
        }
        return null;
    }
};

/// Os OBUs de um quadro AV1 (o último pode vir sem tamanho).
pub const ObuIter = struct {
    q: []const u8,
    at: usize = 0,
    ruim: bool = false,

    pub fn next(it: *ObuIter) ?Obu {
        if (it.ruim or it.at >= it.q.len) return null;
        const p = it.q[it.at..];
        const h = p[0];
        const cab: usize = if (h & 0x04 != 0) 2 else 1;
        if (h & 0x80 != 0 or p.len < cab) {
            it.ruim = true;
            return null;
        }
        const tipo: u4 = @intCast((h >> 3) & 0x0F);
        const h1: u8 = if (cab == 2) p[1] else 0;
        if (h & 0x02 == 0) {
            it.at = it.q.len;
            return .{ .cab = cab, .corpo = p[cab..], .tipo = tipo, .h0 = h, .h1 = h1 };
        }
        const l = leb128(p[cab..]) orelse {
            it.ruim = true;
            return null;
        };
        const fim = cab + l.n + l.v;
        if (fim > p.len) {
            it.ruim = true;
            return null;
        }
        it.at += fim;
        return .{ .cab = cab, .corpo = p[cab + l.n .. fim], .tipo = tipo, .h0 = h, .h1 = h1 };
    }
};

/// O quadro AV1 como o decodificador gosta: o delimitador temporal na frente (o RTP não
/// leva) e todo OBU com o tamanho, inclusive o último. Só depois do DAVE.
pub fn av1ParaDecodificar(gpa: std.mem.Allocator, q: []const u8, out: *std.ArrayList(u8)) Erro!void {
    out.clearRetainingCapacity();
    try out.appendSlice(gpa, &.{ 0x12, 0x00 });
    var it = ObuIter{ .q = q };
    var n: usize = 0;
    while (it.next()) |o| {
        n += 1;
        // Um delimitador que veio junto: o da frente já basta.
        if (o.tipo == 2) continue;
        try out.append(gpa, o.h0 | 0x02);
        if (o.cab == 2) try out.append(gpa, o.h1);
        try putLeb128(gpa, out, o.corpo.len);
        try out.appendSlice(gpa, o.corpo);
    }
    if (it.ruim or n == 0) return error.Quebrado;
}

/// RTX (RFC 4588): os 2 primeiros bytes são a sequência original; o resto, o pacote.
pub fn rtxOriginal(p: []const u8) ?struct { seq: u16, dados: []const u8 } {
    if (p.len < 2) return null;
    return .{ .seq = std.mem.readInt(u16, p[0..2], .big), .dados = p[2..] };
}

/// RTCP PSFB PLI (RFC 4585, FMT 1, PT 206): pede um quadro-chave a quem manda `media`. Os 8
/// primeiros bytes vão em claro (o cabeçalho e o SSRC de quem pede, o nosso de áudio) e os
/// 4 do SSRC da mídia vão cifrados, como o corpo de um pacote RTP nos modos "rtpsize".
pub const Pli = struct { cab: [8]u8, corpo: [4]u8 };

pub fn pli(sender: u32, media: u32) Pli {
    var out: Pli = .{ .cab = .{ 0x81, 206, 0, 2, 0, 0, 0, 0 }, .corpo = undefined };
    std.mem.writeInt(u32, out.cab[4..8], sender, .big);
    std.mem.writeInt(u32, &out.corpo, media, .big);
    return out;
}

/// O cabeçalho RTP de um pacote de vídeo (o transporte já tirou a criptografia e a extensão).
pub fn parseRtp(buf: []const u8) ?struct { pt: u7, marker: bool, seq: u16, ts: u32, ssrc: u32 } {
    if (buf.len < 12 or buf[0] >> 6 != 2) return null;
    return .{
        .pt = @intCast(buf[1] & 0x7F),
        .marker = buf[1] & 0x80 != 0,
        .seq = std.mem.readInt(u16, buf[2..4], .big),
        .ts = std.mem.readInt(u32, buf[4..8], .big),
        .ssrc = std.mem.readInt(u32, buf[8..12], .big),
    };
}

// --- Testes ------------------------------------------------------------------------

const t = std.testing;

/// Junta o que o montador entregou (o pacote RTP é montado à mão nos testes).
const Coleta = struct {
    gpa: std.mem.Allocator,
    quadros: std.ArrayList([]u8) = .empty,
    tss: std.ArrayList(u32) = .empty,
    perdas: usize = 0,

    pub fn quadro(c: *Coleta, q: []const u8, ts: u32) void {
        c.quadros.append(c.gpa, c.gpa.dupe(u8, q) catch @panic("oom")) catch @panic("oom");
        c.tss.append(c.gpa, ts) catch @panic("oom");
    }

    pub fn perda(c: *Coleta) void {
        c.perdas += 1;
    }

    fn deinit(c: *Coleta) void {
        for (c.quadros.items) |q| c.gpa.free(q);
        c.quadros.deinit(c.gpa);
        c.tss.deinit(c.gpa);
    }
};

/// O quadro H.264 dos testes: SPS e PPS num STAP-A e o IDR em três FU-A, depois um P num
/// NAL único. `seq0` escolhe onde a sequência começa (para passar da volta do u16).
fn quadrosH264(seq0: u16) [5]Pacote {
    return .{
        .{ .seq = seq0, .ts = 3000, .marker = false, .dados = &.{ 24, 0, 4, 0x67, 0x42, 0x00, 0x1f, 0, 4, 0x68, 0xce, 0x3c, 0x80 } },
        .{ .seq = seq0 +% 1, .ts = 3000, .marker = false, .dados = &.{ 0x7C, 0x85, 0x88, 0x84, 0x00 } },
        .{ .seq = seq0 +% 2, .ts = 3000, .marker = false, .dados = &.{ 0x7C, 0x05, 0x11, 0x22 } },
        .{ .seq = seq0 +% 3, .ts = 3000, .marker = true, .dados = &.{ 0x7C, 0x45, 0x33 } },
        .{ .seq = seq0 +% 4, .ts = 6000, .marker = true, .dados = &.{ 0x41, 0x9a, 0x01 } },
    };
}

const idr_esperado = [_]u8{ 0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1f, 0, 0, 0, 1, 0x68, 0xce, 0x3c, 0x80, 0, 0, 0, 1, 0x65, 0x88, 0x84, 0x00, 0x11, 0x22, 0x33 };
const p_esperado = [_]u8{ 0, 0, 0, 1, 0x41, 0x9a, 0x01 };

test "vídeo RTP: H.264 com STAP-A, FU-A e NAL único vira Annex B, passando da volta da sequência" {
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .h264);
    defer m.deinit();
    for (quadrosH264(65533)) |p| m.push(p, 1000, &col);
    try t.expectEqual(@as(usize, 0), col.perdas);
    try t.expectEqual(@as(usize, 2), col.quadros.items.len);
    try t.expectEqualSlices(u8, &idr_esperado, col.quadros.items[0]);
    try t.expectEqualSlices(u8, &p_esperado, col.quadros.items[1]);
    try t.expectEqual(@as(u32, 3000), col.tss.items[0]);
    try t.expect(ehChave(.h264, col.quadros.items[0]));
    try t.expect(!ehChave(.h264, col.quadros.items[1]));
}

test "vídeo RTP: fora de ordem espera o buraco fechar e sai igual" {
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .h264);
    defer m.deinit();
    const ps = quadrosH264(100);
    for ([_]usize{ 0, 2, 1, 4, 3 }) |i| m.push(ps[i], 1000, &col);
    try t.expectEqual(@as(usize, 0), col.perdas);
    try t.expectEqual(@as(usize, 2), col.quadros.items.len);
    try t.expectEqualSlices(u8, &idr_esperado, col.quadros.items[0]);
    try t.expectEqualSlices(u8, &p_esperado, col.quadros.items[1]);
    // Atrasado de novo (duplicado): nada muda.
    m.push(ps[2], 1001, &col);
    try t.expectEqual(@as(usize, 2), col.quadros.items.len);
}

test "vídeo RTP: perda no meio do FU-A joga o quadro fora e o próximo sai" {
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .h264);
    defer m.deinit();
    const ps = quadrosH264(500);
    m.push(ps[0], 1000, &col);
    m.push(ps[1], 1001, &col);
    // ps[2] não chega.
    m.push(ps[3], 1002, &col);
    m.push(ps[4], 1010, &col);
    try t.expectEqual(@as(usize, 0), col.quadros.items.len);
    // Passou a espera: o buraco vira perda.
    m.tick(1000 + espera_buraco_ms + 5, &col);
    try t.expectEqual(@as(usize, 1), col.perdas);
    try t.expectEqual(@as(usize, 1), col.quadros.items.len);
    try t.expectEqualSlices(u8, &p_esperado, col.quadros.items[0]);
    try t.expectEqual(@as(u32, 6000), col.tss.items[0]);
}

test "vídeo RTP: a fila cheia também desiste, e um salto grande recomeça" {
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .h264);
    defer m.deinit();
    m.push(.{ .seq = 10, .ts = 90, .marker = true, .dados = &.{ 0x41, 0x9a } }, 0, &col);
    try t.expectEqual(@as(usize, 1), col.quadros.items.len);
    // O 11 nunca chega; 96 adiantados enchem a fila.
    for (0..max_fila) |i| m.push(.{ .seq = @intCast(12 + i), .ts = @intCast(180 + 90 * i), .marker = true, .dados = &.{ 0x41, 0x9a } }, 1, &col);
    try t.expectEqual(@as(usize, 1), col.perdas);
    try t.expectEqual(@as(usize, 1 + max_fila), col.quadros.items.len);
    // A sequência pula para longe (quem manda recomeçou): perda, e segue de lá.
    m.push(.{ .seq = 40000, .ts = 999, .marker = true, .dados = &.{ 0x41, 0x9a } }, 2, &col);
    try t.expectEqual(@as(usize, 2), col.perdas);
    try t.expectEqual(@as(usize, 2 + max_fila), col.quadros.items.len);
}

test "vídeo RTP: pacote só de enchimento conta na sequência sem virar perda" {
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .h264);
    defer m.deinit();
    m.push(.{ .seq = 1, .ts = 90, .marker = true, .dados = &.{ 0x65, 0x88 } }, 0, &col);
    m.push(.{ .seq = 2, .ts = 90, .marker = false, .dados = &.{} }, 0, &col);
    m.push(.{ .seq = 3, .ts = 180, .marker = true, .dados = &.{ 0x41, 0x9a } }, 0, &col);
    try t.expectEqual(@as(usize, 0), col.perdas);
    try t.expectEqual(@as(usize, 2), col.quadros.items.len);
}

test "vídeo RTP: depois de perder, só recomeça num começo de quadro" {
    // Fatia do meio da imagem (first_mb_in_slice != 0): não abre quadro.
    try t.expect(!comecaQuadro(.h264, &.{ 0x41, 0x40 }));
    try t.expect(comecaQuadro(.h264, &.{ 0x41, 0x9a }));
    try t.expect(comecaQuadro(.h264, &.{ 0x67, 0x42 }));
    // FU-A: só o pedaço com S, e olhando o NAL de dentro.
    try t.expect(comecaQuadro(.h264, &.{ 0x7C, 0x85, 0x88 }));
    try t.expect(!comecaQuadro(.h264, &.{ 0x7C, 0x05, 0x88 }));
    // STAP-A: o primeiro NAL agregado.
    try t.expect(comecaQuadro(.h264, &.{ 24, 0, 2, 0x67, 0x42 }));
    try t.expect(comecaQuadro(.vp8, &.{ 0x10, 0x00 }));
    try t.expect(!comecaQuadro(.vp8, &.{ 0x00, 0x00 }));
    try t.expect(!comecaQuadro(.vp8, &.{ 0x11, 0x00 }));
    try t.expect(comecaQuadro(.av1, &.{ 0x10, 0x00 }));
    try t.expect(!comecaQuadro(.av1, &.{ 0x90, 0x00 }));
    // Entrando no meio de um quadro: os pedaços até o marcador ficam de fora.
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .h264);
    defer m.deinit();
    m.push(.{ .seq = 7, .ts = 90, .marker = false, .dados = &.{ 0x7C, 0x05, 0x01 } }, 0, &col);
    m.push(.{ .seq = 8, .ts = 90, .marker = true, .dados = &.{ 0x7C, 0x45, 0x02 } }, 0, &col);
    m.push(.{ .seq = 9, .ts = 180, .marker = true, .dados = &.{ 0x41, 0x40 } }, 0, &col);
    try t.expectEqual(@as(usize, 1), col.quadros.items.len);
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 1, 0x41, 0x40 }, col.quadros.items[0]);
}

test "vídeo RTP: VP8 tira o descritor (X, I com M, L, T) e reconhece o quadro-chave" {
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .vp8);
    defer m.deinit();
    const chave = [_]u8{ 0x10, 0x02, 0x00, 0x9d, 0x01, 0x2a, 0x40, 0x01, 0xF0, 0x00, 0xAA };
    m.push(.{ .seq = 1, .ts = 90, .marker = false, .dados = &([_]u8{ 0x90, 0x80, 0x81, 0x23 } ++ chave) }, 0, &col);
    m.push(.{ .seq = 2, .ts = 90, .marker = true, .dados = &.{ 0x80, 0x80, 0x81, 0x23, 0xBB, 0xCC } }, 0, &col);
    // L e T: um byte de TL0PICIDX e um de TID.
    m.push(.{ .seq = 3, .ts = 180, .marker = true, .dados = &.{ 0x90, 0x60, 0x05, 0x40, 0x31, 0x02 } }, 0, &col);
    try t.expectEqual(@as(usize, 0), col.perdas);
    try t.expectEqual(@as(usize, 2), col.quadros.items.len);
    try t.expectEqualSlices(u8, &(chave ++ [_]u8{ 0xBB, 0xCC }), col.quadros.items[0]);
    try t.expectEqualSlices(u8, &.{ 0x31, 0x02 }, col.quadros.items[1]);
    try t.expect(ehChave(.vp8, col.quadros.items[0]));
    try t.expect(!ehChave(.vp8, col.quadros.items[1]));
}

test "vídeo RTP: AV1 junta os pedaços (W, Y, Z) e o último OBU do quadro fica sem tamanho" {
    var col: Coleta = .{ .gpa = t.allocator };
    defer col.deinit();
    var m = Montador.init(t.allocator, .av1);
    defer m.deinit();
    // Pacote 1: W=2, Y=1, N=1. O cabeçalho de sequência (5 bytes, com o tamanho na frente)
    // e o começo do OBU do quadro, que continua no próximo.
    m.push(.{ .seq = 20, .ts = 90, .marker = false, .dados = &.{ 0x68, 0x05, 0x08, 0, 0, 0, 2, 0x30, 0x10, 0xAB } }, 0, &col);
    // Pacote 2: Z=1, W=1, o fim do quadro.
    m.push(.{ .seq = 21, .ts = 90, .marker = true, .dados = &.{ 0x90, 0xCD, 0xEF } }, 0, &col);
    // Pacote 3: W=0 (cada elemento com o tamanho), um OBU que veio com o tamanho dentro.
    m.push(.{ .seq = 22, .ts = 180, .marker = true, .dados = &.{ 0x00, 0x04, 0x32, 0x02, 0x50, 0x01 } }, 0, &col);
    try t.expectEqual(@as(usize, 0), col.perdas);
    try t.expectEqual(@as(usize, 2), col.quadros.items.len);
    const q1 = col.quadros.items[0];
    try t.expectEqualSlices(u8, &.{ 0x0A, 0x04, 0, 0, 0, 2, 0x30, 0x10, 0xAB, 0xCD, 0xEF }, q1);
    try t.expectEqualSlices(u8, &.{ 0x30, 0x50, 0x01 }, col.quadros.items[1]);
    try t.expect(ehChave(.av1, q1));
    try t.expect(!ehChave(.av1, col.quadros.items[1]));
    var dec: std.ArrayList(u8) = .empty;
    defer dec.deinit(t.allocator);
    try av1ParaDecodificar(t.allocator, q1, &dec);
    try t.expectEqualSlices(u8, &.{ 0x12, 0x00, 0x0A, 0x04, 0, 0, 0, 2, 0x32, 0x04, 0x10, 0xAB, 0xCD, 0xEF }, dec.items);
    // Continuação sem o começo: quebrado.
    var m2 = Montador.init(t.allocator, .av1);
    defer m2.deinit();
    m2.push(.{ .seq = 1, .ts = 90, .marker = true, .dados = &.{ 0x90, 0xCD } }, 0, &col);
    try t.expectEqual(@as(usize, 2), col.quadros.items.len);
}

test "vídeo RTP: números de payload, RTX, PLI e o cabeçalho" {
    try t.expectEqual(Codec.h264, doPt(101).?.codec);
    try t.expect(doPt(102).?.rtx);
    try t.expectEqual(Codec.av1, doPt(106).?.codec);
    try t.expect(doPt(120) == null);
    try t.expect(doPt(96) == null);
    const r = rtxOriginal(&.{ 0x12, 0x34, 0xAA }).?;
    try t.expectEqual(@as(u16, 0x1234), r.seq);
    try t.expectEqualSlices(u8, &.{0xAA}, r.dados);
    try t.expect(rtxOriginal(&.{0x12}) == null);
    const p = pli(0x01020304, 0x0A0B0C0D);
    try t.expectEqualSlices(u8, &.{ 0x81, 206, 0, 2, 1, 2, 3, 4 }, &p.cab);
    try t.expectEqualSlices(u8, &.{ 0x0A, 0x0B, 0x0C, 0x0D }, &p.corpo);
    const h = parseRtp(&.{ 0x80, 0x80 | 101, 0xFF, 0xFE, 0, 0, 0x0B, 0xB8, 0, 0, 0x30, 0x39 }).?;
    try t.expectEqual(@as(u7, 101), h.pt);
    try t.expect(h.marker);
    try t.expectEqual(@as(u16, 0xFFFE), h.seq);
    try t.expectEqual(@as(u32, 3000), h.ts);
    try t.expectEqual(@as(u32, 12345), h.ssrc);
    try t.expect(leb128(&.{ 0x80, 0x80 }) == null);
    try t.expectEqual(@as(usize, 300), leb128(&.{ 0xAC, 0x02 }).?.v);
}
