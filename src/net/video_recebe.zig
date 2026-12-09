//! O vídeo dentro da thread de uma conexão de voz (net/voice.zig): a call ou a
//! transmissão que estamos vendo. De quem é cada SSRC de vídeo vem do op 12; cada pacote
//! de vídeo, já sem a criptografia do transporte, vai para o montador do SSRC dele
//! (core/video_rtp.zig); cada quadro inteiro tira o DAVE (pela conexão, que tem o grupo),
//! espera um quadro-chave quando preciso e segue para a decodificação (net/video_quadros.zig).
//!
//! O codec de cada pacote vem do número de payload; um número que não é de ninguém num SSRC
//! que o op 12 deu usa o codec da sessão (o `video_codec` do op 4 e do op 14).
//!
//! Pedidos ao Discord: o op 15 (cada vídeo que conhecemos nomeado: 100 para o que está na
//! tela, 0 para a câmera que ninguém olha, e `any` 100 para o resto; assistindo a uma
//! transmissão, o vídeo de quem transmite sempre em 100; renovado a cada 5 s, como o
//! cliente oficial, que senão para de receber) e o PLI (RTCP) quando falta um quadro-chave:
//! depois de uma perda, no começo, quando o vídeo volta para a tela, quando o decodificador
//! erra e quando nada chega há um tempo. No máximo um PLI a cada 500 ms por vídeo. E o
//! relatório de recepção (RR) de cada vídeo que chegou, a cada segundo, com o último SR de
//! quem manda.
//!
//! Num vídeo com RTX, o que falta na sequência vai num NACK (core/rtcp_retorno.zig): o
//! servidor manda de novo pelo RTX, e o buraco no montador espera por isso antes de virar
//! perda e PLI. Quando os pacotes trazem o número de sequência de transporte (a extensão
//! 5), sai também o retorno de transporte (TCC) a cada 100 ms, com o que chegou e quando,
//! para o servidor medir a banda até aqui.
//!
//! Quem chama passa `io` com: `decifra(ssrc, user, quadro, out) ?[]const u8` (o DAVE),
//! `pli(media_ssrc)`, `rr(blocos, n)` e `rtcp(cab, corpo)` (o RTCP), `eu()` (o nosso SSRC,
//! de quem pede) e `texto(json)` (o WebSocket de voz).
const std = @import("std");
const rtp = @import("../core/video_rtp.zig");
const retorno = @import("../core/rtcp_retorno.zig");
const vj = @import("video_json.zig");
const quadros = @import("video_quadros.zig");
const Id = @import("../core/types.zig").Id;

const alloc = std.heap.c_allocator;

const pli_intervalo_ms: i64 = 500;
/// Na tela e sem imagem nova por mais que isso: pede um quadro-chave de novo.
const parado_ms: i64 = 2000;
const op15_intervalo_ms: i64 = 5000;
const rr_intervalo_ms: i64 = 1000;
/// O retorno de transporte (TCC): o cliente oficial manda uns 10 por segundo.
const tcc_intervalo_ms: i64 = 100;
/// Blocos num RR (cada um 24 bytes; o RTCP que sai leva até 256).
const max_rr = 10;
/// De quanto em quanto tempo o op 15 confere o que mudou na tela.
const op15_confere_ms: i64 = 200;
/// Vídeos nomeados num op 15 (cada um até 17 bytes; os 32 cabem no buffer de 768).
const max_pedidos = 32;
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
    /// O que chegou, para o relatório de recepção.
    rr: rtp.Rr = .{},
    /// O SSRC do RTX deste vídeo (0: sem RTX, sem NACK).
    rtx: u32 = 0,
    /// O que falta na sequência, para o NACK.
    faltas: retorno.Faltas = .{},
};

pub const Stats = struct {
    pacotes: u32 = 0,
    rtx: u32 = 0,
    desconhecidos: u32 = 0,
    /// Número de payload de um codec que não oferecemos nesta conexão (iam fora calados).
    nao_oferecidos: u32 = 0,
    /// Número de payload de ninguém num SSRC de vídeo conhecido, com o codec da sessão.
    pelo_codec_sessao: u32 = 0,
    /// Número de payload de ninguém sem codec da sessão (ou do H265).
    sem_codec: u32 = 0,
    quadros: u32 = 0,
    sem_dave: u32 = 0,
    esperando_chave: u32 = 0,
    plis: u32 = 0,
    /// NACKs que saíram, os números pedidos neles, os que voltaram pelo RTX e os que
    /// esgotaram as tentativas sem voltar.
    nacks: u32 = 0,
    nack_seqs: u32 = 0,
    recuperados: u32 = 0,
    nack_desistiu: u32 = 0,
    /// Pacotes com o número de sequência de transporte e retornos de transporte (TCC).
    com_transporte: u32 = 0,
    tccs: u32 = 0,
};

pub const Recepcao = struct {
    origem: quadros.Origem,
    /// O que anunciamos (só esses números de payload valem).
    oferta: vj.Oferta,
    fontes: std.AutoHashMapUnmanaged(u32, *Fonte) = .empty,
    /// SSRC do RTX → SSRC da mídia.
    rtx: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    /// O codec que o servidor disse para a sessão (op 4, op 14): o de um pacote com número
    /// de payload de ninguém.
    codec_sessao: ?rtp.Codec = null,
    /// O retrato do último op 15 que saiu (cada vídeo e o seu valor; null: nenhum ainda),
    /// quando conferir de novo e quando renovar.
    op15_marca: ?u64 = null,
    op15_conferido: i64 = 0,
    proximo_op15: i64 = 0,
    rr_ms: i64 = 0,
    /// As chegadas pelo número de sequência de transporte, o SSRC do último pacote que o
    /// trouxe (vai no retorno) e quando saiu o último retorno.
    tcc: retorno.Tcc = .{},
    tcc_media: u32 = 0,
    tcc_ms: i64 = 0,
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

    /// Op 4 e op 14 que chegam: o codec da sessão.
    pub fn onSessao(r: *Recepcao, d: std.json.Value) void {
        if (vj.codecSessao(d)) |cd| r.codec_sessao = cd;
    }

    /// O que o op 12 disse deste SSRC.
    pub fn qualSsrc(r: *const Recepcao, ssrc: u32) rtp.Ssrc {
        if (r.fontes.contains(ssrc)) return .video;
        if (r.rtx.contains(ssrc)) return .rtx;
        return .outro;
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
            const fonte: *Fonte = if (r.fontes.get(f.ssrc)) |x| blk: {
                x.user = o.user;
                break :blk x;
            } else if (r.fontes.count() < max_fontes) blk: {
                const nova = alloc.create(Fonte) catch continue;
                nova.* = .{ .user = o.user, .montador = rtp.Montador.init(alloc, .h264) };
                r.fontes.put(alloc, f.ssrc, nova) catch {
                    alloc.destroy(nova);
                    continue;
                };
                break :blk nova;
            } else continue;
            if (f.rtx != 0) {
                r.rtx.put(alloc, f.rtx, f.ssrc) catch {};
                // Com RTX, o que falta é pedido por NACK: o buraco espera a resposta.
                fonte.rtx = f.rtx;
                fonte.montador.espera_ms = retorno.espera_com_nack_ms;
            }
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

    /// Um pacote de vídeo (`pt` de vídeo nosso, ou de ninguém num SSRC de vídeo conhecido),
    /// já sem a criptografia do transporte e sem a extensão (`dados` pode ser vazio: só
    /// enchimento).
    pub fn pacote(r: *Recepcao, pt: u8, ssrc: u32, seq: u16, ts: u32, marker: bool, dados: []const u8, now: i64, io: anytype) void {
        const tipo = rtp.tipoDoPacote(pt, r.qualSsrc(ssrc), r.codec_sessao) orelse {
            r.stats.sem_codec += 1;
            return;
        };
        if (rtp.doPt(pt) == null) r.stats.pelo_codec_sessao += 1;
        if (!r.oferta.tem(tipo.codec)) {
            r.stats.nao_oferecidos += 1;
            return;
        }
        var media = ssrc;
        var sq = seq;
        var corpo = dados;
        if (tipo.rtx) {
            r.stats.rtx += 1;
            media = r.rtx.get(ssrc) orelse return;
            // A resposta a um NACK, ou a sonda de banda (só enchimento, sem nada dentro).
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
        // Na tela ou não, chegou: conta no relatório de recepção (o RTX não).
        if (!tipo.rtx) f.rr.chegou(sq, ts, now);
        const k = r.chave(f.user);
        const visivel = quadros.quer(k);
        if (!visivel) {
            // Fora da tela: nada de montar nem decodificar (nem de pedir o que falta).
            // Voltando, só de um quadro-chave.
            f.visivel = false;
            f.precisa_chave = true;
            f.faltas.recomeca();
            return;
        }
        if (!f.visivel) {
            f.visivel = true;
            f.precisa_chave = true;
            f.ultimo = now;
            f.faltas.recomeca();
            r.pedePli(f, media, now, io);
        }
        // O que falta, para o NACK (só com o RTX, por onde o servidor manda de novo).
        if (f.rtx != 0 and f.faltas.chegou(sq, now) and tipo.rtx) r.stats.recuperados += 1;
        f.montador.trocaCodec(tipo.codec);
        var sink: Sink(@TypeOf(io)) = .{ .r = r, .f = f, .media = media, .now = now, .io = io };
        f.montador.push(.{ .seq = sq, .ts = ts, .marker = marker, .dados = corpo }, now, &sink);
    }

    /// Um pacote (de vídeo ou de som) desta conexão que trouxe o número de sequência de
    /// transporte, chegando em `chegada_us` (um relógio que só anda para a frente).
    pub fn transporte(r: *Recepcao, seq: u16, ssrc: u32, chegada_us: i64) void {
        r.tcc.chegou(seq, chegada_us);
        r.tcc_media = ssrc;
        r.stats.com_transporte += 1;
    }

    /// Um RTCP que chegou (já sem a criptografia do transporte): o SR de quem manda vídeo.
    pub fn rtcp(r: *Recepcao, pacote_rtcp: []const u8, now: i64) void {
        const S = struct {
            r: *Recepcao,
            now: i64,
            pub fn sr(x: @This(), ssrc: u32, meio: u32) void {
                if (x.r.fontes.get(ssrc)) |f| f.rr.sr(meio, x.now);
            }
        };
        rtp.leSrs(pacote_rtcp, S{ .r = r, .now = now });
    }

    /// O NACK dos números que já podem ser pedidos (de novo) a quem manda `media`.
    fn pedeFaltas(r: *Recepcao, f: *Fonte, media: u32, now: i64, io: anytype) void {
        // O montador desistiu do buraco e seguiu: o que vem antes não adianta mais.
        if (f.montador.iniciado) f.faltas.esqueceAntes(f.montador.prox);
        var seqs: [retorno.max_faltas]u16 = undefined;
        const k = f.faltas.devidos(now, &seqs);
        r.stats.nack_desistiu += f.faltas.desistencias;
        f.faltas.desistencias = 0;
        var resto = seqs[0..k];
        var b: [12 + retorno.max_fci * 4]u8 = undefined;
        while (resto.len > 0) {
            const n = retorno.nack(&b, io.eu(), media, resto) orelse break;
            io.rtcp(n.pacote[0..8], n.pacote[8..]);
            r.stats.nacks += 1;
            r.stats.nack_seqs += @intCast(n.usados);
            resto = resto[n.usados..];
        }
    }

    /// O retorno de transporte: o que chegou desde o último (mais de um pacote, se não coube).
    fn retornoTransporte(r: *Recepcao, now: i64, io: anytype) void {
        if (!r.tcc.temNovo() or now - r.tcc_ms < tcc_intervalo_ms) return;
        r.tcc_ms = now;
        var b: [retorno.max_pacote_tcc]u8 = undefined;
        var voltas: usize = 0;
        while (voltas < 4) : (voltas += 1) {
            const p = r.tcc.retorno(&b, io.eu(), r.tcc_media) orelse break;
            io.rtcp(p[0..8], p[8..]);
            r.stats.tccs += 1;
        }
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
            // Na tela sem ter chegado pacote nenhum ainda: pede o quadro-chave do mesmo
            // jeito (no começo e a cada 2 s parado), como o app oficial. Sem isso, o
            // servidor sem mandar vídeo nenhum deixava a transmissão em "Esperando a
            // imagem…" sem um pedido sequer.
            if (!f.visivel and !quadros.quer(r.chave(f.user))) continue;
            var sink: Sink(@TypeOf(io)) = .{ .r = r, .f = f, .media = kv.key_ptr.*, .now = now, .io = io };
            f.montador.tick(now, &sink);
            if (f.rtx != 0 and f.visivel) r.pedeFaltas(f, kv.key_ptr.*, now, io);
            if (quadros.pedeChave(r.chave(f.user))) f.precisa_chave = true;
            // Na tela e parado: o pedido pode ter se perdido, ou quem manda ficou mudo.
            if (now - f.ultimo >= parado_ms) {
                f.precisa_chave = true;
                f.ultimo = now;
            }
            if (f.precisa_chave) r.pedePli(f, kv.key_ptr.*, now, io);
        }
        r.op15(now, io);
        r.retornoTransporte(now, io);
        if (now - r.rr_ms >= rr_intervalo_ms) {
            r.rr_ms = now;
            r.relatorio(now, io);
        }
    }

    /// O RR: um bloco para cada vídeo que chegou desde o último.
    fn relatorio(r: *Recepcao, now: i64, io: anytype) void {
        var corpo: [max_rr * 24]u8 = undefined;
        var n: usize = 0;
        var it = r.fontes.iterator();
        while (it.next()) |kv| {
            if (n == max_rr) break;
            const f = kv.value_ptr.*;
            if (!f.rr.novo()) continue;
            f.rr.bloco(kv.key_ptr.*, now, corpo[n * 24 ..][0..24]);
            n += 1;
        }
        if (n > 0) io.rr(corpo[0 .. n * 24], @intCast(n));
    }

    /// O op 15: cada vídeo conhecido nomeado com o quanto queremos dele, e `any` 100 no resto
    /// (a voz nunca para; um "any":0 cortava a voz também). Na call, 100 para quem está na
    /// tela e 0 para a câmera que ninguém olha. Assistindo a uma transmissão, sempre 100: é
    /// para isso que a conexão existe, e um zero ali deixava o app oficial mandando só o som.
    /// Sai quando muda (um vídeo novo, alguém aparecendo ou sumindo da tela) e a cada 5 s.
    fn op15(r: *Recepcao, now: i64, io: anytype) void {
        if (r.op15_marca != null and now - r.op15_conferido < op15_confere_ms and now < r.proximo_op15) return;
        r.op15_conferido = now;
        var lista: [max_pedidos]vj.Quer = undefined;
        var n: usize = 0;
        var marca: u64 = 0;
        var it = r.fontes.iterator();
        while (it.next()) |kv| {
            if (n == lista.len) break;
            const q: u8 = if (r.origem == .tela or quadros.quer(r.chave(kv.value_ptr.*.user))) 100 else 0;
            lista[n] = .{ .ssrc = kv.key_ptr.*, .q = q };
            n += 1;
            // A soma não depende da ordem do mapa.
            marca +%= (@as(u64, kv.key_ptr.*) *% 0x9E37_79B9_7F4A_7C15) ^ q;
        }
        marca +%= n;
        if (r.op15_marca != null and r.op15_marca.? == marca and now < r.proximo_op15) return;
        var b: [768]u8 = undefined;
        if (vj.op15Videos(&b, lista[0..n])) |x| io.texto(x);
        r.op15_marca = marca;
        r.proximo_op15 = now + op15_intervalo_ms;
    }

    pub fn takeStats(r: *Recepcao) Stats {
        defer r.stats = .{};
        return r.stats;
    }
};
