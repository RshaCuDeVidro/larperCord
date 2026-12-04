//! O vídeo dentro da thread de uma conexão de voz (net/voice.zig): a call ou a
//! transmissão que estamos vendo. De quem é cada SSRC de vídeo vem do op 12; cada pacote
//! de vídeo, já sem a criptografia do transporte, vai para o montador do SSRC dele
//! (core/video_rtp.zig); cada quadro inteiro tira o DAVE (pela conexão, que tem o grupo),
//! espera um quadro-chave quando preciso e segue para a decodificação (net/video_quadros.zig).
//!
//! Pedidos ao Discord: o op 15 (queremos vídeo, `any` 100, enquanto algum vídeo desta
//! conexão está na tela; 0 quando nenhum está; renovado a cada 5 s, como o cliente oficial,
//! que senão para de receber) e o PLI (RTCP) quando falta um quadro-chave: depois de uma
//! perda, no começo, quando o vídeo volta para a tela, quando o decodificador erra e quando
//! nada chega há um tempo. No máximo um PLI a cada 500 ms por vídeo.
//!
//! Quem chama passa `io` com: `decifra(ssrc, user, quadro, out) ?[]const u8` (o DAVE),
//! `pli(media_ssrc)` e `texto(json)` (o WebSocket de voz).
const std = @import("std");
const rtp = @import("../core/video_rtp.zig");
const vj = @import("video_json.zig");
const quadros = @import("video_quadros.zig");
const Id = @import("../core/types.zig").Id;

const alloc = std.heap.c_allocator;

const pli_intervalo_ms: i64 = 500;
/// Na tela e sem imagem nova por mais que isso: pede um quadro-chave de novo.
const parado_ms: i64 = 2000;
const op15_intervalo_ms: i64 = 5000;
/// Vídeos zerados num op 15 (cada um ~16 bytes; cabe no buffer de 640).
const max_zerados = 32;
const max_fontes = 32;

pub const Fonte = struct {
    user: Id,
    montador: rtp.Montador,
    /// Só um quadro-chave serve (começo, perda, fila cheia, erro do decodificador).
    precisa_chave: bool = true,
    ultimo_pli: i64 = 0,
    /// O último quadro entregue (ms).
    ultimo: i64 = 0,
    /// Estava na tela da última vez que chegou pacote.
    visivel: bool = false,
};

pub const Stats = struct {
    pacotes: u32 = 0,
    rtx: u32 = 0,
    desconhecidos: u32 = 0,
    quadros: u32 = 0,
    sem_dave: u32 = 0,
    esperando_chave: u32 = 0,
    plis: u32 = 0,
};

pub const Recepcao = struct {
    origem: quadros.Origem,
    /// O que anunciamos (só esses números de payload valem).
    oferta: vj.Oferta,
    fontes: std.AutoHashMapUnmanaged(u32, *Fonte) = .empty,
    /// SSRC do RTX → SSRC da mídia.
    rtx: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    /// O último op 15 que saiu (null: nenhum ainda) e quando renovar.
    quer_enviado: ?bool = null,
    /// Quantos vídeos iam zerados no último op 15 sem vídeo (um novo pede outro envio).
    videos_enviados: usize = 0,
    proximo_op15: i64 = 0,
    /// O quadro sem o DAVE (reaproveitado).
    claro: std.ArrayList(u8) = .empty,
    stats: Stats = .{},

    pub fn init(origem: quadros.Origem, oferta: vj.Oferta) Recepcao {
        return .{ .origem = origem, .oferta = oferta };
    }

    pub fn deinit(r: *Recepcao) void {
        var it = r.fontes.valueIterator();
        while (it.next()) |f| {
            f.*.montador.deinit();
            alloc.destroy(f.*);
        }
        r.fontes.deinit(alloc);
        r.rtx.deinit(alloc);
        r.claro.deinit(alloc);
        quadros.soltarOrigem(r.origem);
    }

    fn chave(r: *const Recepcao, user: Id) quadros.Chave {
        return .{ .origem = r.origem, .user = user };
    }

    /// O op 12 de alguém: os SSRCs de vídeo dele (e os RTX). `registra(ssrc, user)` avisa a
    /// conexão (o DAVE cria o decifrador do SSRC).
    pub fn op12(r: *Recepcao, o: vj.Op12, registra: anytype) void {
        if (o.retrato or o.desligou) {
            // O que não veio no retrato saiu.
            var fora: [max_fontes]u32 = undefined;
            var n: usize = 0;
            var it = r.fontes.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.*.user != o.user) continue;
                const fica = for (o.slice()) |f| {
                    if (f.ssrc == kv.key_ptr.*) break true;
                } else false;
                if (!fica and n < fora.len) {
                    fora[n] = kv.key_ptr.*;
                    n += 1;
                }
            }
            for (fora[0..n]) |s| r.tiraFonte(s);
        }
        if (o.desligou) {
            quadros.soltar(r.chave(o.user));
            return;
        }
        for (o.slice()) |f| {
            if (r.fontes.get(f.ssrc)) |x| {
                x.user = o.user;
            } else if (r.fontes.count() < max_fontes) {
                const nova = alloc.create(Fonte) catch continue;
                nova.* = .{ .user = o.user, .montador = rtp.Montador.init(alloc, .h264) };
                r.fontes.put(alloc, f.ssrc, nova) catch {
                    alloc.destroy(nova);
                    continue;
                };
            } else continue;
            if (f.rtx != 0) r.rtx.put(alloc, f.rtx, f.ssrc) catch {};
            registra.registra(f.ssrc, o.user);
        }
    }

    fn tiraFonte(r: *Recepcao, ssrc: u32) void {
        const kv = r.fontes.fetchRemove(ssrc) orelse return;
        kv.value.montador.deinit();
        alloc.destroy(kv.value);
        var fora: [8]u32 = undefined;
        var n: usize = 0;
        var it = r.rtx.iterator();
        while (it.next()) |x| if (x.value_ptr.* == ssrc and n < fora.len) {
            fora[n] = x.key_ptr.*;
            n += 1;
        };
        for (fora[0..n]) |s| _ = r.rtx.remove(s);
    }

    /// A pessoa saiu da conexão (op 13): o vídeo dela também.
    pub fn saiu(r: *Recepcao, user: Id) void {
        var fora: [max_fontes]u32 = undefined;
        var n: usize = 0;
        var it = r.fontes.iterator();
        while (it.next()) |kv| if (kv.value_ptr.*.user == user and n < fora.len) {
            fora[n] = kv.key_ptr.*;
            n += 1;
        };
        for (fora[0..n]) |s| r.tiraFonte(s);
        quadros.soltar(r.chave(user));
    }

    /// Um pacote de vídeo com `pt` de vídeo nosso, já sem a criptografia do transporte e
    /// sem a extensão (`dados` pode ser vazio: só enchimento).
    pub fn pacote(r: *Recepcao, pt: u8, ssrc: u32, seq: u16, ts: u32, marker: bool, dados: []const u8, now: i64, io: anytype) void {
        const tipo = rtp.doPt(pt) orelse return;
        if (!r.oferta.tem(tipo.codec)) return;
        var media = ssrc;
        var sq = seq;
        var corpo = dados;
        if (tipo.rtx) {
            r.stats.rtx += 1;
            media = r.rtx.get(ssrc) orelse return;
            // Sem pedir NACK, o RTX que chega é a sonda de banda (só enchimento).
            const o = rtp.rtxOriginal(dados) orelse return;
            if (o.dados.len == 0) return;
            sq = o.seq;
            corpo = o.dados;
        }
        const f = r.fontes.get(media) orelse {
            r.stats.desconhecidos += 1;
            return;
        };
        r.stats.pacotes += 1;
        const k = r.chave(f.user);
        const visivel = quadros.quer(k);
        if (!visivel) {
            // Fora da tela: nada de montar nem decodificar. Voltando, só de um quadro-chave.
            f.visivel = false;
            f.precisa_chave = true;
            return;
        }
        if (!f.visivel) {
            f.visivel = true;
            f.precisa_chave = true;
            f.ultimo = now;
            r.pedePli(f, media, now, io);
        }
        f.montador.trocaCodec(tipo.codec);
        var sink: Sink(@TypeOf(io)) = .{ .r = r, .f = f, .media = media, .now = now, .io = io };
        f.montador.push(.{ .seq = sq, .ts = ts, .marker = marker, .dados = corpo }, now, &sink);
    }

    fn pedePli(r: *Recepcao, f: *Fonte, media: u32, now: i64, io: anytype) void {
        if (now - f.ultimo_pli < pli_intervalo_ms) return;
        f.ultimo_pli = now;
        r.stats.plis += 1;
        io.pli(media);
    }

    fn Sink(comptime Io: type) type {
        return struct {
            r: *Recepcao,
            f: *Fonte,
            media: u32,
            now: i64,
            io: Io,

            pub fn perda(s: *@This()) void {
                s.f.precisa_chave = true;
                s.r.pedePli(s.f, s.media, s.now, s.io);
            }

            pub fn quadro(s: *@This(), q: []const u8, ts: u32) void {
                _ = ts;
                const r = s.r;
                const f = s.f;
                const codec = f.montador.codec;
                const claro = s.io.decifra(s.media, f.user, q, &r.claro) orelse {
                    r.stats.sem_dave += 1;
                    f.precisa_chave = true;
                    r.pedePli(f, s.media, s.now, s.io);
                    return;
                };
                const ehchave = rtp.ehChave(codec, claro);
                if (f.precisa_chave and !ehchave) {
                    r.stats.esperando_chave += 1;
                    r.pedePli(f, s.media, s.now, s.io);
                    return;
                }
                if (!quadros.entregar(r.chave(f.user), codec, claro, ehchave)) {
                    f.precisa_chave = true;
                    r.pedePli(f, s.media, s.now, s.io);
                    return;
                }
                f.precisa_chave = false;
                f.ultimo = s.now;
                r.stats.quadros += 1;
            }
        };
    }

    /// A cada volta do laço da conexão: buracos velhos, PLIs pendentes e o op 15.
    pub fn tick(r: *Recepcao, now: i64, io: anytype) void {
        var it = r.fontes.iterator();
        while (it.next()) |kv| {
            const f = kv.value_ptr.*;
            if (!f.visivel) continue;
            var sink: Sink(@TypeOf(io)) = .{ .r = r, .f = f, .media = kv.key_ptr.*, .now = now, .io = io };
            f.montador.tick(now, &sink);
            if (quadros.pedeChave(r.chave(f.user))) f.precisa_chave = true;
            // Na tela e parado: o pedido pode ter se perdido, ou quem manda ficou mudo.
            if (now - f.ultimo >= parado_ms) {
                f.precisa_chave = true;
                f.ultimo = now;
            }
            if (f.precisa_chave) r.pedePli(f, kv.key_ptr.*, now, io);
        }
        // Sem ninguém olhando vídeo: zero nos vídeos que conhecemos, e a voz continua (um
        // "any":0 cortava a voz também). Um vídeo novo entra no próximo envio.
        const quer = quadros.querAlgum(r.origem);
        const n_videos = r.fontes.count();
        const mudou = r.quer_enviado == null or r.quer_enviado.? != quer or (!quer and n_videos != r.videos_enviados);
        if (mudou or now >= r.proximo_op15) {
            var b: [640]u8 = undefined;
            var ssrcs: [max_zerados]u32 = undefined;
            var n: usize = 0;
            var it2 = r.fontes.keyIterator();
            while (it2.next()) |k| {
                if (n == ssrcs.len) break;
                ssrcs[n] = k.*;
                n += 1;
            }
            const p = if (quer) vj.op15(&b, 100) else vj.op15SemVideo(&b, ssrcs[0..n]);
            if (p) |x| io.texto(x);
            r.quer_enviado = quer;
            r.videos_enviados = n_videos;
            r.proximo_op15 = now + op15_intervalo_ms;
        }
    }

    pub fn takeStats(r: *Recepcao) Stats {
        defer r.stats = .{};
        return r.stats;
    }
};
