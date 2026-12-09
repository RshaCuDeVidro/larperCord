//! A câmera e a transmissão de mentira da demonstração (e do QA): um padrão de teste de
//! core/video_amostras.zig, cortado em quadros e empacotado em RTP à mão a 10 qps, entra
//! na mesma recepção de uma call de verdade (net/video_recebe.zig): o op 12 passa pelo
//! leitor do op 12, cada pacote pelo montador, e cada quadro pelo decodificador do FFmpeg.
//! Só não há rede nem DAVE. A câmera é H.264 (320×180); a transmissão, VP8 (640×360).
const std = @import("std");
const rtp = @import("../core/video_rtp.zig");
const amostras = @import("../core/video_amostras.zig");
const vj = @import("video_json.zig");
const video_recebe = @import("video_recebe.zig");
const Id = @import("../core/types.zig").Id;

const alloc = std.heap.c_allocator;

const quadro_ms: i64 = 100;

/// Sem rede e sem DAVE: o quadro já vem em claro, o op 15 não vai a lugar nenhum e o PLI
/// faz o que quem manda de verdade faz: o próximo quadro é um quadro-chave.
const Claro = struct {
    cam: *Camera,

    pub fn decifra(_: Claro, _: u32, _: Id, q: []const u8, _: *std.ArrayList(u8)) ?[]const u8 {
        return q;
    }
    pub fn pli(io: Claro, _: u32) void {
        io.cam.quer_chave = true;
    }
    pub fn rr(_: Claro, _: []const u8, _: u5) void {}
    pub fn rtcp(_: Claro, _: *const [8]u8, _: []const u8) void {}
    pub fn eu(_: Claro) u32 {
        return 0;
    }
    pub fn texto(_: Claro, _: []const u8) void {}
};

const Nada = struct {
    pub fn registra(_: Nada, _: u32, _: Id) void {}
};

pub const Camera = struct {
    user: Id,
    codec: rtp.Codec,
    dados: []const u8,
    quadros: amostras.Quadros,
    ssrc: u32,
    seq: u16 = 4000,
    ts: u32 = 90_000,
    prox_ms: i64 = 0,
    anunciada: bool = false,
    /// Pediram um quadro-chave (PLI): a amostra volta ao começo, que é um.
    quer_chave: bool = false,
    pacotes: std.ArrayList(amostras.Pacote) = .empty,

    /// `tela`: a transmissão (VP8); senão, a câmera (H.264).
    pub fn init(user: Id, tela: bool) Camera {
        const codec: rtp.Codec = if (tela) .vp8 else .h264;
        const dados = if (tela) amostras.tela_vp8 else amostras.camera_h264;
        return .{
            .user = user,
            .codec = codec,
            .dados = dados,
            .quadros = amostras.Quadros.init(codec, dados),
            .ssrc = @truncate(user *% 7919 +% (if (tela) @as(u64, 77) else 0)),
        };
    }

    pub fn deinit(c: *Camera) void {
        c.limpa();
        c.pacotes.deinit(alloc);
    }

    fn limpa(c: *Camera) void {
        for (c.pacotes.items) |p| alloc.free(p.dados);
        c.pacotes.clearRetainingCapacity();
    }

    fn pt(c: *const Camera) u8 {
        for (rtp.tipos) |tp| if (tp.codec == c.codec) return tp.pt;
        return 0;
    }

    /// O op 12 de quem está com a câmera, como chegaria do gateway de voz.
    fn anuncia(c: *Camera, vr: *video_recebe.Recepcao) void {
        var b: [256]u8 = undefined;
        const json = std.fmt.bufPrint(&b, "{{\"user_id\":\"{d}\",\"audio_ssrc\":0,\"video_ssrc\":{d},\"rtx_ssrc\":{d},\"streams\":[{{\"type\":\"video\",\"rid\":\"100\",\"ssrc\":{d},\"rtx_ssrc\":{d},\"active\":true,\"quality\":100}}]}}", .{ c.user, c.ssrc, c.ssrc +% 1, c.ssrc, c.ssrc +% 1 }) catch return;
        const p = std.json.parseFromSlice(std.json.Value, alloc, json, .{}) catch return;
        defer p.deinit();
        const o = vj.parseOp12(p.value) orelse return;
        vr.op12(o, Nada{});
        c.anunciada = true;
    }

    /// A cada volta da thread de voz da demonstração: um quadro a cada 100 ms.
    pub fn passo(c: *Camera, now: i64, vr: *video_recebe.Recepcao) void {
        if (!c.anunciada) c.anuncia(vr);
        vr.tick(now, Claro{ .cam = c });
        if (now < c.prox_ms) return;
        c.prox_ms = now + quadro_ms;
        if (c.quer_chave) {
            c.quer_chave = false;
            c.quadros = amostras.Quadros.init(c.codec, c.dados);
        }
        const q = c.quadros.next() orelse blk: {
            // De volta ao começo: o primeiro quadro é um quadro-chave.
            c.quadros = amostras.Quadros.init(c.codec, c.dados);
            break :blk c.quadros.next() orelse return;
        };
        c.limpa();
        amostras.empacota(alloc, c.codec, q, 1100, &c.seq, c.ts, &c.pacotes) catch return;
        for (c.pacotes.items) |p| vr.pacote(c.pt(), c.ssrc, p.seq, p.ts, p.marker, p.dados, now, Claro{ .cam = c });
        c.ts +%= 9000;
    }
};
