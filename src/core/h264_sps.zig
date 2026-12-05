//! O SPS do H.264 que sai na nossa câmera, arrumado antes do DAVE (testável, sem rede).
//!
//! O cliente oficial recebe pelo WebRTC, que reescreve o VUI de todo SPS que chega sem a
//! "restrição do fluxo" (bitstream_restriction) ou com reordenação: ele põe
//! max_num_reorder_frames 0 e max_dec_frame_buffering igual ao número de referências, para
//! decodificar sem esperar. O SPS vai em claro no DAVE, mas autenticado: reescrito do outro
//! lado, a autenticação falha e o quadro inteiro vai fora. Então o SPS já sai assim daqui.
//! O libx264 sem quadros B já faz isso; codificadores de placa de vídeo nem sempre.
//!
//! H.264, seções 7.3.2.1 (seq_parameter_set_data) e E.1 (vui_parameters).
const std = @import("std");
const rtp = @import("video_rtp.zig");

pub const Erro = error{ Quebrado, OutOfMemory };

const max_sps = 1024;

// --- Bits --------------------------------------------------------------------------

/// O RBSP sem os bytes de prevenção (0x03 depois de dois zeros).
fn semPrevencao(src: []const u8, out: []u8) ?[]u8 {
    var n: usize = 0;
    var zeros: u8 = 0;
    for (src, 0..) |b, i| {
        if (zeros == 2 and b == 3) {
            // Um 03 que não é prevenção (no fim, ou antes de algo maior que 3) é erro.
            if (i + 1 < src.len and src[i + 1] > 3) return null;
            zeros = 0;
            continue;
        }
        if (n == out.len) return null;
        out[n] = b;
        n += 1;
        zeros = if (b == 0) zeros + 1 else 0;
    }
    return out[0..n];
}

const Leitor = struct {
    b: []const u8,
    /// Bits que valem (até o bit de parada, sem ele).
    fim: usize,
    at: usize = 0,

    fn init(rbsp: []const u8) ?Leitor {
        // O último bit 1 é o rbsp_stop_one_bit.
        var i = rbsp.len;
        while (i > 0) {
            i -= 1;
            const byte = rbsp[i];
            if (byte != 0) return .{ .b = rbsp, .fim = i * 8 + (7 - @ctz(byte)) };
        }
        return null;
    }

    fn bit(l: *Leitor) Erro!u1 {
        if (l.at >= l.fim) return error.Quebrado;
        const v: u1 = @intCast((l.b[l.at / 8] >> @intCast(7 - l.at % 8)) & 1);
        l.at += 1;
        return v;
    }

    fn bits(l: *Leitor, n: u6) Erro!u32 {
        var v: u32 = 0;
        for (0..n) |_| v = (v << 1) | try l.bit();
        return v;
    }

    fn flag(l: *Leitor) Erro!bool {
        return try l.bit() == 1;
    }

    fn ue(l: *Leitor) Erro!u32 {
        var zeros: u6 = 0;
        while (try l.bit() == 0) {
            zeros += 1;
            if (zeros > 31) return error.Quebrado;
        }
        if (zeros == 0) return 0;
        return @intCast((@as(u64, 1) << zeros) - 1 + try l.bits(zeros));
    }

    fn se(l: *Leitor) Erro!i32 {
        const k = try l.ue();
        const m: i32 = @intCast((k + 1) / 2);
        return if (k & 1 == 1) m else -m;
    }

    fn hrd(l: *Leitor) Erro!void {
        const cpb = try l.ue();
        if (cpb > 31) return error.Quebrado;
        _ = try l.bits(8);
        for (0..cpb + 1) |_| {
            _ = try l.ue();
            _ = try l.ue();
            _ = try l.bit();
        }
        _ = try l.bits(20);
    }
};

const Escritor = struct {
    out: std.ArrayList(u1) = .empty,
    gpa: std.mem.Allocator,

    fn bit(e: *Escritor, v: u1) !void {
        try e.out.append(e.gpa, v);
    }

    fn bits(e: *Escritor, v: u32, n: u6) !void {
        var i: u6 = n;
        while (i > 0) {
            i -= 1;
            try e.bit(@intCast((v >> @intCast(i)) & 1));
        }
    }

    fn ue(e: *Escritor, v: u32) !void {
        const x: u64 = @as(u64, v) + 1;
        const largura: u6 = @intCast(64 - @clz(x));
        for (0..largura - 1) |_| try e.bit(0);
        var i: u6 = largura;
        while (i > 0) {
            i -= 1;
            try e.bit(@intCast((x >> @intCast(i)) & 1));
        }
    }
};

// --- O SPS -------------------------------------------------------------------------

/// O que interessa do SPS (para os testes e para decidir).
pub const Info = struct {
    perfil: u8,
    referencias: u32,
    vui: bool,
    restricao: bool,
    reordenacao: u32 = 0,
    buffer_decodificacao: u32 = 0,
};

/// Onde as partes que mudam começam (em bits do RBSP).
const Lido = struct {
    info: Info,
    /// O bit do vui_parameters_present_flag.
    pos_vui: usize,
    /// O bit do bitstream_restriction_flag (com VUI).
    pos_restricao: usize = 0,
    /// O começo do max_num_reorder_frames (com a restrição).
    pos_reordenacao: usize = 0,
};

fn le(rbsp: []const u8) Erro!Lido {
    var l = Leitor.init(rbsp) orelse return error.Quebrado;
    const perfil: u8 = @intCast(try l.bits(8));
    _ = try l.bits(16);
    if (try l.ue() > 31) return error.Quebrado;
    switch (perfil) {
        100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135 => {
            const croma = try l.ue();
            if (croma > 3) return error.Quebrado;
            if (croma == 3) _ = try l.bit();
            if (try l.ue() > 6 or try l.ue() > 6) return error.Quebrado;
            _ = try l.bit();
            if (try l.flag()) {
                const listas: usize = if (croma == 3) 12 else 8;
                for (0..listas) |i| if (try l.flag()) {
                    const tam: usize = if (i < 6) 16 else 64;
                    var ultimo: i32 = 8;
                    var prox: i32 = 8;
                    for (0..tam) |_| {
                        if (prox != 0) prox = @mod(ultimo +% try l.se(), 256);
                        if (prox != 0) ultimo = prox;
                    }
                };
            }
        },
        66, 77, 88 => {},
        else => return error.Quebrado,
    }
    if (try l.ue() > 12) return error.Quebrado;
    switch (try l.ue()) {
        0 => if (try l.ue() > 12) return error.Quebrado,
        1 => {
            _ = try l.bit();
            _ = try l.se();
            _ = try l.se();
            const ciclo = try l.ue();
            if (ciclo > 255) return error.Quebrado;
            for (0..ciclo) |_| _ = try l.se();
        },
        2 => {},
        else => return error.Quebrado,
    }
    const refs = try l.ue();
    if (refs > 16) return error.Quebrado;
    _ = try l.bit();
    _ = try l.ue();
    _ = try l.ue();
    if (!try l.flag()) _ = try l.bit();
    _ = try l.bit();
    if (try l.flag()) for (0..4) |_| {
        _ = try l.ue();
    };
    var r: Lido = .{ .info = .{ .perfil = perfil, .referencias = refs, .vui = false, .restricao = false }, .pos_vui = l.at };
    if (try l.flag()) {
        r.info.vui = true;
        if (try l.flag()) {
            if (try l.bits(8) == 255) _ = try l.bits(32);
        }
        if (try l.flag()) _ = try l.bit();
        if (try l.flag()) {
            _ = try l.bits(4);
            if (try l.flag()) _ = try l.bits(24);
        }
        if (try l.flag()) {
            _ = try l.ue();
            _ = try l.ue();
        }
        if (try l.flag()) {
            _ = try l.bits(32);
            _ = try l.bits(32);
            _ = try l.bit();
        }
        const nal_hrd = try l.flag();
        if (nal_hrd) try l.hrd();
        const vcl_hrd = try l.flag();
        if (vcl_hrd) try l.hrd();
        if (nal_hrd or vcl_hrd) _ = try l.bit();
        _ = try l.bit();
        r.pos_restricao = l.at;
        if (try l.flag()) {
            r.info.restricao = true;
            _ = try l.bit();
            for (0..4) |_| _ = try l.ue();
            r.pos_reordenacao = l.at;
            r.info.reordenacao = try l.ue();
            r.info.buffer_decodificacao = try l.ue();
        }
    }
    // Sobrou algo antes do bit de parada: não é o SPS que entendemos.
    if (l.at != l.fim) return error.Quebrado;
    return r;
}

/// O SPS (sem o cabeçalho do NAL, com a prevenção) dito em `Info`.
pub fn info(sps: []const u8) Erro!Info {
    var buf: [max_sps]u8 = undefined;
    const rbsp = semPrevencao(sps, &buf) orelse return error.Quebrado;
    return (try le(rbsp)).info;
}

/// O SPS como o WebRTC deixa passar. null: já estava bom (ou não é um SPS que entendemos:
/// fica como veio). `sps` sem o cabeçalho do NAL; a saída também, com a prevenção.
pub fn arruma(gpa: std.mem.Allocator, sps: []const u8) Erro!?[]u8 {
    if (sps.len == 0 or sps.len > max_sps) return null;
    var buf: [max_sps]u8 = undefined;
    const rbsp = semPrevencao(sps, &buf) orelse return null;
    const r = le(rbsp) catch return null;
    if (r.info.restricao and r.info.reordenacao == 0 and r.info.buffer_decodificacao <= r.info.referencias) return null;
    var e: Escritor = .{ .gpa = gpa };
    defer e.out.deinit(gpa);
    // Até onde fica igual, bit a bit.
    const ate = if (!r.info.vui) r.pos_vui else if (!r.info.restricao) r.pos_restricao else r.pos_reordenacao;
    for (0..ate) |i| try e.bit(@intCast((rbsp[i / 8] >> @intCast(7 - i % 8)) & 1));
    if (!r.info.vui) {
        // VUI presente, sem nada além da restrição: aspecto, overscan, sinal, croma, tempo,
        // HRD de NAL e de VCL e pic_struct desligados.
        try e.bit(1);
        for (0..8) |_| try e.bit(0);
    }
    if (!r.info.restricao) {
        try e.bit(1);
        // motion_vectors_over_pic_boundaries, max_bytes_per_pic_denom 2,
        // max_bits_per_mb_denom 1, log2 dos vetores 16 e 16.
        try e.bit(1);
        for ([_]u32{ 2, 1, 16, 16 }) |v| try e.ue(v);
    }
    try e.ue(0);
    try e.ue(r.info.referencias);
    // O bit de parada e o alinhamento.
    try e.bit(1);
    while (e.out.items.len % 8 != 0) try e.bit(0);
    // De volta a bytes, com a prevenção.
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var zeros: u8 = 0;
    var i: usize = 0;
    while (i < e.out.items.len) : (i += 8) {
        var byte: u8 = 0;
        for (e.out.items[i..][0..8]) |b| byte = (byte << 1) | b;
        if (zeros == 2 and byte <= 3) {
            try out.append(gpa, 3);
            zeros = 0;
        }
        try out.append(gpa, byte);
        zeros = if (byte == 0) zeros + 1 else 0;
    }
    return try out.toOwnedSlice(gpa);
}

/// O quadro (Annex B) com cada SPS arrumado. false: nada mudou (`out` não foi usado).
pub fn normaliza(gpa: std.mem.Allocator, quadro: []const u8, out: *std.ArrayList(u8)) Erro!bool {
    var it = rtp.NalIter{ .q = quadro };
    var copiado: usize = 0;
    var mudou = false;
    out.clearRetainingCapacity();
    while (it.next()) |nal| {
        if (nal[0] & 0x1F != 7) continue;
        const novo = (try arruma(gpa, nal[1..])) orelse continue;
        defer gpa.free(novo);
        const ini = @intFromPtr(nal.ptr) - @intFromPtr(quadro.ptr);
        try out.appendSlice(gpa, quadro[copiado .. ini + 1]);
        try out.appendSlice(gpa, novo);
        copiado = ini + nal.len;
        mudou = true;
    }
    if (!mudou) return false;
    try out.appendSlice(gpa, quadro[copiado..]);
    return true;
}

// --- SPS e PPS em todo quadro-chave --------------------------------------------------

/// O último SPS e PPS que saíram. Quem entra no meio (ou perdeu o começo) só decodifica a
/// partir de um quadro-chave que traz os dois; os codificadores daqui mandam assim (as
/// opções de cada um em platform/ffmpeg_codifica.zig), mas nem todo codificador de placa
/// de vídeo obedece. Um quadro-chave sem eles ganha os guardados na frente, antes do DAVE.
pub const Cabecalhos = struct {
    sps: std.ArrayList(u8) = .empty,
    pps: std.ArrayList(u8) = .empty,

    pub fn deinit(c: *Cabecalhos, gpa: std.mem.Allocator) void {
        c.sps.deinit(gpa);
        c.pps.deinit(gpa);
    }

    /// Esquece os guardados (outro tamanho, outro codificador): um SPS velho é pior que
    /// nenhum.
    pub fn esquece(c: *Cabecalhos) void {
        c.sps.clearRetainingCapacity();
        c.pps.clearRetainingCapacity();
    }

    /// Guarda o SPS e o PPS do quadro (Annex B) e, num quadro-chave (IDR) sem algum dos
    /// dois, escreve em `out` o quadro com os guardados que faltam antes do primeiro que
    /// depende deles. true: `out` tem o quadro novo; false: o quadro serve como veio.
    pub fn completa(c: *Cabecalhos, gpa: std.mem.Allocator, quadro: []const u8, out: *std.ArrayList(u8)) Erro!bool {
        var tem_sps = false;
        var tem_pps = false;
        var idr = false;
        // Onde entra o que falta: antes da primeira fatia, ou do primeiro PPS se o SPS falta.
        var fatia: ?usize = null;
        var pps_ini: ?usize = null;
        var it = rtp.NalIter{ .q = quadro };
        while (it.next()) |nal| {
            const ini = inicioDoNal(quadro, nal);
            switch (nal[0] & 0x1F) {
                7 => {
                    tem_sps = true;
                    try guarda(gpa, &c.sps, nal);
                },
                8 => {
                    tem_pps = true;
                    if (pps_ini == null) pps_ini = ini;
                    try guarda(gpa, &c.pps, nal);
                },
                1, 5 => {
                    if (nal[0] & 0x1F == 5) idr = true;
                    if (fatia == null) fatia = ini;
                },
                else => {},
            }
        }
        if (!idr or (tem_sps and tem_pps)) return false;
        const poe_sps = !tem_sps and c.sps.items.len > 0;
        const poe_pps = !tem_pps and c.pps.items.len > 0;
        if (!poe_sps and !poe_pps) return false;
        var em = fatia orelse return false;
        if (poe_sps) if (pps_ini) |x| {
            em = @min(em, x);
        };
        out.clearRetainingCapacity();
        try out.appendSlice(gpa, quadro[0..em]);
        if (poe_sps) {
            try out.appendSlice(gpa, &inicio4);
            try out.appendSlice(gpa, c.sps.items);
        }
        if (poe_pps) {
            try out.appendSlice(gpa, &inicio4);
            try out.appendSlice(gpa, c.pps.items);
        }
        try out.appendSlice(gpa, quadro[em..]);
        return true;
    }

    fn guarda(gpa: std.mem.Allocator, l: *std.ArrayList(u8), nal: []const u8) !void {
        if (nal.len > max_sps) return;
        l.clearRetainingCapacity();
        try l.appendSlice(gpa, nal);
    }
};

const inicio4 = [_]u8{ 0, 0, 0, 1 };

/// Onde começa o código de início do NAL (3 ou 4 bytes antes dele) dentro do quadro.
fn inicioDoNal(quadro: []const u8, nal: []const u8) usize {
    const pos = @intFromPtr(nal.ptr) - @intFromPtr(quadro.ptr);
    if (pos >= 4 and quadro[pos - 4] == 0 and quadro[pos - 3] == 0 and quadro[pos - 2] == 0 and quadro[pos - 1] == 1) return pos - 4;
    return pos - 3;
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

const Caso = enum { sem, com_tempo, com_restricao_ruim, bom };

/// Um SPS de perfil Baseline montado bit a bit (640×480, 1 referência), com ou sem VUI.
fn spsTeste(gpa: std.mem.Allocator, vui: Caso) ![]u8 {
    var e: Escritor = .{ .gpa = gpa };
    defer e.out.deinit(gpa);
    try e.bits(66, 8);
    try e.bits(0xC0, 8);
    try e.bits(30, 8);
    try e.ue(0); // sps id
    try e.ue(0); // log2_max_frame_num - 4
    try e.ue(2); // pic_order_cnt_type
    try e.ue(1); // max_num_ref_frames
    try e.bit(0);
    try e.ue(39); // 640 / 16 - 1
    try e.ue(29); // 480 / 16 - 1
    try e.bit(1); // frame_mbs_only
    try e.bit(1); // direct_8x8
    try e.bit(0); // cropping
    switch (vui) {
        .sem => try e.bit(0),
        else => {
            try e.bit(1);
            try e.bits(0, 4); // aspecto, overscan, sinal, croma
            if (vui == .com_tempo) {
                try e.bit(1);
                try e.bits(1, 32);
                try e.bits(60, 32);
                try e.bit(0);
            } else try e.bit(0);
            try e.bits(0, 3); // HRD de NAL e de VCL, pic_struct
            if (vui == .com_tempo) try e.bit(0) else {
                try e.bit(1);
                try e.bit(1);
                for ([_]u32{ 2, 1, 16, 16 }) |v| try e.ue(v);
                try e.ue(if (vui == .bom) 0 else 2);
                try e.ue(if (vui == .bom) 1 else 4);
            }
        },
    }
    try e.bit(1);
    while (e.out.items.len % 8 != 0) try e.bit(0);
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < e.out.items.len) : (i += 8) {
        var byte: u8 = 0;
        for (e.out.items[i..][0..8]) |b| byte = (byte << 1) | b;
        try out.append(gpa, byte);
    }
    return out.toOwnedSlice(gpa);
}

test "SPS do vídeo: sem VUI, com VUI sem restrição e com reordenação ganham a restrição" {
    const gpa = t.allocator;
    for ([_]Caso{ .sem, .com_tempo, .com_restricao_ruim }) |caso| {
        const sps = try spsTeste(gpa, caso);
        defer gpa.free(sps);
        const antes = try info(sps);
        try t.expectEqual(@as(u32, 1), antes.referencias);
        try t.expect(!(antes.restricao and antes.reordenacao == 0));
        const novo = (try arruma(gpa, sps)).?;
        defer gpa.free(novo);
        const depois = try info(novo);
        try t.expect(depois.vui and depois.restricao);
        try t.expectEqual(@as(u32, 0), depois.reordenacao);
        try t.expectEqual(@as(u32, 1), depois.buffer_decodificacao);
        try t.expectEqual(@as(u8, 66), depois.perfil);
        // Arrumado de novo: nada muda.
        try t.expect((try arruma(gpa, novo)) == null);
        // O começo (até o VUI) é o mesmo.
        try t.expectEqualSlices(u8, sps[0..4], novo[0..4]);
    }
    // Já bom: fica.
    const bom = try spsTeste(gpa, .bom);
    defer gpa.free(bom);
    try t.expect((try arruma(gpa, bom)) == null);
    // Lixo: fica como veio, sem erro.
    try t.expect((try arruma(gpa, &.{ 0xFF, 0x00 })) == null);
}

test "SPS do vídeo: o quadro inteiro troca só o SPS, com a prevenção no lugar" {
    const gpa = t.allocator;
    const sps = try spsTeste(gpa, .sem);
    defer gpa.free(sps);
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(gpa);
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x67 });
    try q.appendSlice(gpa, sps);
    try q.appendSlice(gpa, &.{ 0, 0, 0, 1, 0x68, 0xce, 0x3c, 0x80, 0, 0, 0, 1, 0x65, 0x88, 0x84, 0x21 });
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try t.expect(try normaliza(gpa, q.items, &out));
    var it = rtp.NalIter{ .q = out.items };
    const n1 = it.next().?;
    try t.expectEqual(@as(u8, 0x67), n1[0]);
    try t.expect((try info(n1[1..])).restricao);
    try t.expectEqualSlices(u8, &.{ 0x68, 0xce, 0x3c, 0x80 }, it.next().?);
    try t.expectEqualSlices(u8, &.{ 0x65, 0x88, 0x84, 0x21 }, it.next().?);
    try t.expect(it.next() == null);
    // Sem SPS (um quadro P): nada muda.
    try t.expect(!try normaliza(gpa, &.{ 0, 0, 0, 1, 0x41, 0x9a }, &out));
    // A prevenção: três zeros seguidos viram 00 00 03 00 e voltam.
    var b: [8]u8 = undefined;
    try t.expectEqualSlices(u8, &.{ 1, 0, 0, 0, 2 }, semPrevencao(&.{ 1, 0, 0, 3, 0, 2 }, &b).?);
}

test "SPS do vídeo: quadro-chave sem SPS e PPS ganha os guardados, antes da primeira fatia" {
    const gpa = t.allocator;
    var c: Cabecalhos = .{};
    defer c.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const sps = [_]u8{ 0x67, 0x42, 0xc0, 0x1f, 0xda };
    const pps = [_]u8{ 0x68, 0xce, 0x3c, 0x80 };
    // Sem nada guardado ainda: o IDR sozinho segue como veio.
    try t.expect(!try c.completa(gpa, &.{ 0, 0, 0, 1, 0x65, 0x88 }, &out));
    // O primeiro quadro-chave traz os dois: fica igual, e eles ficam guardados.
    const primeiro = [_]u8{ 0, 0, 0, 1 } ++ sps ++ [_]u8{ 0, 0, 0, 1 } ++ pps ++ [_]u8{ 0, 0, 1, 0x65, 0x88, 0x84 };
    try t.expect(!try c.completa(gpa, &primeiro, &out));
    // Um P sem eles: não é quadro-chave, segue como veio.
    try t.expect(!try c.completa(gpa, &.{ 0, 0, 0, 1, 0x41, 0x9a }, &out));
    // Um IDR sem eles (com um delimitador e um SEI na frente): os dois entram antes do IDR.
    const sem = [_]u8{ 0, 0, 0, 1, 0x09, 0xf0, 0, 0, 0, 1, 0x06, 0x05, 0x01, 0x80, 0, 0, 0, 1, 0x65, 0x88, 0x84, 0x21 };
    try t.expect(try c.completa(gpa, &sem, &out));
    var it = rtp.NalIter{ .q = out.items };
    try t.expectEqualSlices(u8, &.{ 0x09, 0xf0 }, it.next().?);
    try t.expectEqualSlices(u8, &.{ 0x06, 0x05, 0x01, 0x80 }, it.next().?);
    try t.expectEqualSlices(u8, &sps, it.next().?);
    try t.expectEqualSlices(u8, &pps, it.next().?);
    try t.expectEqualSlices(u8, &.{ 0x65, 0x88, 0x84, 0x21 }, it.next().?);
    try t.expect(it.next() == null);
    try t.expect(rtp.ehChave(.h264, out.items));
    // Só o PPS veio: o SPS entra antes dele (o PPS aponta para o SPS).
    const so_pps = [_]u8{ 0, 0, 0, 1 } ++ pps ++ [_]u8{ 0, 0, 0, 1, 0x65, 0x11 };
    try t.expect(try c.completa(gpa, &so_pps, &out));
    it = .{ .q = out.items };
    try t.expectEqualSlices(u8, &sps, it.next().?);
    try t.expectEqualSlices(u8, &pps, it.next().?);
    try t.expectEqualSlices(u8, &.{ 0x65, 0x11 }, it.next().?);
    try t.expect(it.next() == null);
    // Só o SPS veio: o PPS entra antes do IDR, depois do SPS.
    const sps2 = [_]u8{ 0x67, 0x42, 0xc0, 0x28, 0xda };
    const so_sps = [_]u8{ 0, 0, 0, 1 } ++ sps2 ++ [_]u8{ 0, 0, 0, 1, 0x65, 0x22 };
    try t.expect(try c.completa(gpa, &so_sps, &out));
    it = .{ .q = out.items };
    try t.expectEqualSlices(u8, &sps2, it.next().?);
    try t.expectEqualSlices(u8, &pps, it.next().?);
    try t.expectEqualSlices(u8, &.{ 0x65, 0x22 }, it.next().?);
    // E o SPS novo é o que fica guardado.
    try t.expectEqualSlices(u8, &sps2, c.sps.items);
    // Esquecidos (outro tamanho): o IDR sozinho segue como veio.
    c.esquece();
    try t.expect(!try c.completa(gpa, &.{ 0, 0, 0, 1, 0x65, 0x88 }, &out));
}
