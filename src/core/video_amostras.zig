//! Três vídeos minúsculos feitos com o ffmpeg (padrões de teste, sem gente nem som) e o
//! caminho de volta para o RTP: os testes de platform/ffmpeg_video.zig e a demonstração
//! (a câmera de uma pessoa e uma transmissão na call de mentira) cortam cada um em quadros
//! e montam os pacotes à mão, como um cliente mandaria, para passar pelo mesmo montador
//! (core/video_rtp.zig) e pelo mesmo decodificador da call de verdade.
//!
//!  - camera.h264: 320×180, 20 quadros a 10 qps, H.264 baseline, quadro-chave no começo
//!    (ffmpeg testsrc, libx264 crf 36, repeat-headers);
//!  - tela.ivf: 640×360, 20 quadros, VP8 (smptehdbars, libvpx 150k);
//!  - teste.obu: 160×90, 6 quadros, AV1 em OBUs (testsrc, libaom tempo real).
const std = @import("std");
const rtp = @import("video_rtp.zig");

pub const camera_h264 = @embedFile("video_amostras/camera.h264");
pub const tela_vp8 = @embedFile("video_amostras/tela.ivf");
pub const teste_av1 = @embedFile("video_amostras/teste.obu");

/// Os quadros de uma amostra, um de cada vez (de volta ao começo no fim).
pub const Quadros = struct {
    codec: rtp.Codec,
    dados: []const u8,
    pos: usize = 0,

    pub fn init(codec: rtp.Codec, dados: []const u8) Quadros {
        // IVF: o cabeçalho do arquivo (o tamanho dele nos bytes 6 e 7) fica de fora.
        const pos: usize = if (codec == .vp8 and dados.len >= 32 and std.mem.eql(u8, dados[0..4], "DKIF")) std.mem.readInt(u16, dados[6..8], .little) else 0;
        return .{ .codec = codec, .dados = dados, .pos = pos };
    }

    pub fn next(q: *Quadros) ?[]const u8 {
        if (q.pos >= q.dados.len) return null;
        return switch (q.codec) {
            .h264 => q.nextH264(),
            .vp8 => q.nextIvf(),
            .av1 => q.nextAv1(),
        };
    }

    /// Uma imagem em Annex B: corta antes do próximo SPS, SEI ou delimitador, ou da primeira
    /// fatia de outra imagem, depois que esta já tem uma fatia.
    fn nextH264(q: *Quadros) ?[]const u8 {
        const ini = q.pos;
        var it = rtp.NalIter{ .q = q.dados, .at = q.pos };
        var tem_fatia = false;
        var fim = q.dados.len;
        while (true) {
            const antes = it.at;
            const nal = it.next() orelse break;
            const tipo = nal[0] & 0x1F;
            const abre = switch (tipo) {
                6, 7, 8, 9 => true,
                1, 5 => nal.len > 1 and nal[1] & 0x80 != 0,
                else => false,
            };
            if (tem_fatia and abre) {
                // Volta até o começo do código de início deste NAL.
                var s = @intFromPtr(nal.ptr) - @intFromPtr(q.dados.ptr);
                while (s > antes and q.dados[s - 1] == 0) s -= 1;
                if (s > 0 and q.dados[s - 1] == 1) s -= 1;
                while (s > antes and q.dados[s - 1] == 0) s -= 1;
                fim = s;
                break;
            }
            if (tipo == 1 or tipo == 5) tem_fatia = true;
        }
        q.pos = fim;
        return q.dados[ini..fim];
    }

    fn nextIvf(q: *Quadros) ?[]const u8 {
        if (q.pos + 12 > q.dados.len) return null;
        const n = std.mem.readInt(u32, q.dados[q.pos..][0..4], .little);
        const ini = q.pos + 12;
        if (ini + n > q.dados.len) return null;
        q.pos = ini + n;
        return q.dados[ini .. ini + n];
    }

    /// Uma unidade temporal: do delimitador (OBU tipo 2) até o próximo, sem ele.
    fn nextAv1(q: *Quadros) ?[]const u8 {
        var it = rtp.ObuIter{ .q = q.dados, .at = q.pos };
        var ini: ?usize = null;
        while (true) {
            const antes = it.at;
            const o = it.next() orelse break;
            if (o.tipo == 2) {
                if (ini != null) {
                    q.pos = antes;
                    return q.dados[ini.?..antes];
                }
                ini = it.at;
                continue;
            }
            if (ini == null) ini = antes;
        }
        q.pos = q.dados.len;
        const i = ini orelse return null;
        return if (i < q.dados.len) q.dados[i..] else null;
    }
};

/// Um pacote RTP de vídeo, só o que importa para o montador (os dados são do chamador).
pub const Pacote = struct { seq: u16, ts: u32, marker: bool, dados: []u8 };

/// Os pacotes de um quadro, de no máximo `mtu` bytes de carga cada, em `out` (os dados
/// alocados em `gpa`): H.264 junta NALs pequenos em STAP-A e corta os grandes em FU-A; VP8
/// põe o descritor de um byte; AV1 manda os OBUs sem o tamanho, cortados com Z e Y.
pub fn empacota(gpa: std.mem.Allocator, codec: rtp.Codec, quadro: []const u8, mtu: usize, seq: *u16, ts: u32, out: *std.ArrayList(Pacote)) !void {
    const primeiro = out.items.len;
    switch (codec) {
        .h264 => try empacotaH264(gpa, quadro, mtu, seq, ts, out),
        .vp8 => {
            var i: usize = 0;
            while (i < quadro.len) {
                const n = @min(mtu - 1, quadro.len - i);
                const p = try gpa.alloc(u8, n + 1);
                p[0] = if (i == 0) 0x10 else 0x00;
                @memcpy(p[1..], quadro[i .. i + n]);
                try out.append(gpa, .{ .seq = seq.*, .ts = ts, .marker = false, .dados = p });
                seq.* +%= 1;
                i += n;
            }
        },
        .av1 => try empacotaAv1(gpa, quadro, mtu, seq, ts, out),
    }
    if (out.items.len > primeiro) out.items[out.items.len - 1].marker = true;
}

fn empacotaH264(gpa: std.mem.Allocator, quadro: []const u8, mtu: usize, seq: *u16, ts: u32, out: *std.ArrayList(Pacote)) !void {
    var it = rtp.NalIter{ .q = quadro };
    var stap: std.ArrayList(u8) = .empty;
    defer stap.deinit(gpa);
    var n_stap: usize = 0;
    while (it.next()) |nal| {
        if (nal.len + 3 <= mtu - stap.items.len and nal.len < 256) {
            if (stap.items.len == 0) try stap.append(gpa, 24);
            try stap.append(gpa, @intCast(nal.len >> 8));
            try stap.append(gpa, @intCast(nal.len & 0xFF));
            try stap.appendSlice(gpa, nal);
            n_stap += 1;
            continue;
        }
        try fechaStap(gpa, &stap, &n_stap, seq, ts, out);
        if (nal.len <= mtu) {
            try out.append(gpa, .{ .seq = seq.*, .ts = ts, .marker = false, .dados = try gpa.dupe(u8, nal) });
            seq.* +%= 1;
            continue;
        }
        // FU-A: o cabeçalho do NAL vira o indicador e o cabeçalho do pedaço.
        var i: usize = 1;
        while (i < nal.len) {
            const n = @min(mtu - 2, nal.len - i);
            const p = try gpa.alloc(u8, n + 2);
            p[0] = (nal[0] & 0xE0) | 28;
            p[1] = (nal[0] & 0x1F) | (if (i == 1) @as(u8, 0x80) else 0) | (if (i + n == nal.len) @as(u8, 0x40) else 0);
            @memcpy(p[2..], nal[i .. i + n]);
            try out.append(gpa, .{ .seq = seq.*, .ts = ts, .marker = false, .dados = p });
            seq.* +%= 1;
            i += n;
        }
    }
    try fechaStap(gpa, &stap, &n_stap, seq, ts, out);
}

/// O STAP-A juntado até aqui sai (com um NAL só, vai como NAL único).
fn fechaStap(gpa: std.mem.Allocator, stap: *std.ArrayList(u8), n: *usize, seq: *u16, ts: u32, out: *std.ArrayList(Pacote)) !void {
    if (stap.items.len == 0) return;
    const dados = if (n.* == 1) try gpa.dupe(u8, stap.items[3..]) else try gpa.dupe(u8, stap.items);
    try out.append(gpa, .{ .seq = seq.*, .ts = ts, .marker = false, .dados = dados });
    seq.* +%= 1;
    stap.clearRetainingCapacity();
    n.* = 0;
}

fn putLeb(gpa: std.mem.Allocator, out: *std.ArrayList(u8), value: usize) !void {
    var v = value;
    while (v >= 0x80) {
        try out.append(gpa, @as(u8, @truncate(v)) | 0x80);
        v >>= 7;
    }
    try out.append(gpa, @truncate(v));
}

fn empacotaAv1(gpa: std.mem.Allocator, quadro: []const u8, mtu: usize, seq: *u16, ts: u32, out: *std.ArrayList(Pacote)) !void {
    // Os OBUs sem o tamanho (o RTP leva o tamanho do lado de fora) e sem delimitador.
    var obus: std.ArrayList(u8) = .empty;
    defer obus.deinit(gpa);
    var partes: std.ArrayList([2]usize) = .empty;
    defer partes.deinit(gpa);
    var it = rtp.ObuIter{ .q = quadro };
    var chave = false;
    while (it.next()) |o| {
        if (o.tipo == 2) continue;
        if (o.tipo == 1) chave = true;
        const ini = obus.items.len;
        try obus.append(gpa, o.h0 & ~@as(u8, 0x02));
        if (o.cab == 2) try obus.append(gpa, o.h1);
        try obus.appendSlice(gpa, o.corpo);
        try partes.append(gpa, .{ ini, obus.items.len });
    }
    var pkt: std.ArrayList(u8) = .empty;
    defer pkt.deinit(gpa);
    var z = false;
    var k: usize = 0;
    var resto: usize = if (partes.items.len > 0) partes.items[0][0] else 0;
    var novo = true;
    while (k < partes.items.len) {
        pkt.clearRetainingCapacity();
        try pkt.append(gpa, 0); // o cabeçalho de agregação, escrito no fim
        const comeca_z = z;
        var y = false;
        while (k < partes.items.len) {
            const fim = partes.items[k][1];
            const falta = fim - resto;
            const livre = mtu -| (pkt.items.len + 3);
            if (livre == 0) break;
            const n = @min(falta, livre);
            try putLeb(gpa, &pkt, n);
            try pkt.appendSlice(gpa, obus.items[resto .. resto + n]);
            resto += n;
            if (resto < fim) {
                y = true;
                break;
            }
            k += 1;
            if (k < partes.items.len) resto = partes.items[k][0];
        }
        pkt.items[0] = (if (comeca_z) @as(u8, 0x80) else 0) | (if (y) @as(u8, 0x40) else 0) | (if (novo and chave) @as(u8, 0x08) else 0);
        novo = false;
        z = y;
        try out.append(gpa, .{ .seq = seq.*, .ts = ts, .marker = false, .dados = try gpa.dupe(u8, pkt.items) });
        seq.* +%= 1;
    }
}

/// A amostra inteira em pacotes (relógio de 90 kHz a 10 qps), começando em `seq0`.
pub fn empacotaTudo(gpa: std.mem.Allocator, codec: rtp.Codec, dados: []const u8, mtu: usize, seq0: u16, out: *std.ArrayList(Pacote)) !void {
    var q = Quadros.init(codec, dados);
    var seq = seq0;
    var ts: u32 = 9000;
    while (q.next()) |quadro| {
        try empacota(gpa, codec, quadro, mtu, &seq, ts, out);
        ts +%= 9000;
    }
}

pub fn liberaPacotes(gpa: std.mem.Allocator, list: *std.ArrayList(Pacote)) void {
    for (list.items) |p| gpa.free(p.dados);
    list.deinit(gpa);
}

// --- Testes ------------------------------------------------------------------------

const t = std.testing;

fn conta(codec: rtp.Codec, dados: []const u8) usize {
    var q = Quadros.init(codec, dados);
    var n: usize = 0;
    while (q.next()) |_| n += 1;
    return n;
}

test "amostras de vídeo: cada uma tem os quadros que o ffprobe conta" {
    try t.expectEqual(@as(usize, 20), conta(.h264, camera_h264));
    try t.expectEqual(@as(usize, 20), conta(.vp8, tela_vp8));
    try t.expectEqual(@as(usize, 6), conta(.av1, teste_av1));
    var q = Quadros.init(.h264, camera_h264);
    try t.expect(rtp.ehChave(.h264, q.next().?));
    try t.expect(!rtp.ehChave(.h264, q.next().?));
    var v = Quadros.init(.vp8, tela_vp8);
    try t.expect(rtp.ehChave(.vp8, v.next().?));
    var a = Quadros.init(.av1, teste_av1);
    try t.expect(rtp.ehChave(.av1, a.next().?));
}

/// Empacota e monta de volta: o mesmo quadro (H.264 e VP8 byte a byte; AV1 com o último OBU sem tamanho).
const Igual = struct {
    gpa: std.mem.Allocator,
    quadros: std.ArrayList([]u8) = .empty,
    perdas: usize = 0,

    pub fn quadro(s: *Igual, q: []const u8, ts: u32) void {
        _ = ts;
        s.quadros.append(s.gpa, s.gpa.dupe(u8, q) catch @panic("oom")) catch @panic("oom");
    }
    pub fn perda(s: *Igual) void {
        s.perdas += 1;
    }
};

test "amostras de vídeo: empacotar e montar devolve o mesmo quadro" {
    const gpa = t.allocator;
    for ([_]rtp.Codec{ .h264, .vp8, .av1 }, [_][]const u8{ camera_h264, tela_vp8, teste_av1 }) |codec, dados| {
        var pk: std.ArrayList(Pacote) = .empty;
        defer liberaPacotes(gpa, &pk);
        try empacotaTudo(gpa, codec, dados, 300, 65530, &pk);
        var s: Igual = .{ .gpa = gpa };
        defer {
            for (s.quadros.items) |x| gpa.free(x);
            s.quadros.deinit(gpa);
        }
        var m = rtp.Montador.init(gpa, codec);
        defer m.deinit();
        for (pk.items) |p| m.push(.{ .seq = p.seq, .ts = p.ts, .marker = p.marker, .dados = p.dados }, 0, &s);
        try t.expectEqual(@as(usize, 0), s.perdas);
        var q = Quadros.init(codec, dados);
        var i: usize = 0;
        while (q.next()) |orig| : (i += 1) {
            const volta = s.quadros.items[i];
            switch (codec) {
                // O H.264 volta sempre com o código de início de 4 bytes.
                .h264 => {
                    var a = rtp.NalIter{ .q = orig };
                    var b = rtp.NalIter{ .q = volta };
                    while (a.next()) |na| try t.expectEqualSlices(u8, na, b.next().?);
                    try t.expect(b.next() == null);
                },
                .vp8 => try t.expectEqualSlices(u8, orig, volta),
                .av1 => {
                    var a = rtp.ObuIter{ .q = orig };
                    var b = rtp.ObuIter{ .q = volta };
                    while (a.next()) |oa| {
                        if (oa.tipo == 2) continue;
                        const ob = b.next().?;
                        try t.expectEqual(oa.tipo, ob.tipo);
                        try t.expectEqualSlices(u8, oa.corpo, ob.corpo);
                    }
                    try t.expect(b.next() == null);
                },
            }
        }
        try t.expectEqual(s.quadros.items.len, i);
    }
}
