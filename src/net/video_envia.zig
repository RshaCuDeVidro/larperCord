//! A nossa câmera dentro da thread da conexão de voz (net/voice.zig): o que o Discord deu
//! (o SSRC e o RTX do READY, o codec do op 4 e do op 14), os quadros que a thread da câmera
//! codificou (net/camera_envia.zig) e o caminho deles até o UDP:
//!
//!  - o op 12 com a nossa camada quando o primeiro quadro fica pronto, e sem ela ao desligar;
//!    de novo quando alguém chega (op 11), quando o DAVE troca de chave, quando o tamanho
//!    da captura muda e quando a transmissão volta da pausa (quem chegou depois também
//!    precisa dele);
//!  - cada quadro: o SPS arrumado (core/h264_sps.zig), o SPS e o PPS guardados na frente de
//!    um quadro-chave que veio sem eles, o DAVE (pela conexão, com o codec certo, para as
//!    partes em claro baterem) e os pacotes (core/video_envio.zig), com o número de
//!    sequência, a extensão do vídeo e a criptografia do transporte da conexão;
//!  - os pacotes saem num ritmo (2,5 vezes a taxa), não todos de uma vez: um quadro-chave
//!    inteiro de uma vez enche a fila do roteador e se perde;
//!  - o histórico para o RTX: um NACK manda de novo; um PLI ou FIR pede um quadro-chave (no
//!    máximo um a cada 300 ms); o REMB, os relatórios de recepção e o retorno de transporte
//!    mexem na taxa; o SR sai a cada segundo;
//!  - o op 15 que chega com 0 para o nosso SSRC pausa o envio (ninguém está vendo).
//!
//! Quem chama passa `io` com: `cifra(codec, quadro, out) ?[]const u8` (o DAVE; sem E2EE
//! devolve o quadro), `envia(cab, plano)` (o transporte: cabeçalho em claro, o resto
//! cifrado), `rtcp(cab, corpo)` e `texto(json)`.
//!
//! O mesmo caminho serve à nossa tela (Go Live) na conexão da transmissão: a fonte `tela`
//! pega os quadros de net/tela_envia.zig no lugar da câmera, com a taxa da qualidade.
const std = @import("std");
const rtp = @import("../core/video_rtp.zig");
const envio = @import("../core/video_envio.zig");
const sps = @import("../core/h264_sps.zig");
const vj = @import("video_json.zig");
const camera = @import("camera_envia.zig");
const tela = @import("tela_envia.zig");
const Id = @import("../core/types.zig").Id;

const alloc = std.heap.c_allocator;

const sr_intervalo_ms: i64 = 1000;
const chave_intervalo_ms: i64 = 300;
const rtx_intervalo_ms: i64 = 100;
/// Mais atrasado que isso na fila de saída: joga fora e recomeça de um quadro-chave.
const atraso_max_ms: i64 = 600;
const max_fila = 1024;

/// Um pacote pronto para sair (o cabeçalho em claro e o resto, que vai cifrado).
const Saindo = struct {
    cab: [16]u8,
    plano: [envio.ext_bytes + envio.max_carga + 2]u8,
    n: u16,
    quando: i64,
};

/// O READY desta call não deu camada para a nossa câmera (a interface diz por que o botão
/// está apagado).
pub var sem_camada: std.atomic.Value(bool) = .init(false);

pub const Stats = struct {
    quadros: u32 = 0,
    pacotes: u32 = 0,
    rtx: u32 = 0,
    chaves_pedidas: u32 = 0,
    descartados: u32 = 0,
    sem_dave: u32 = 0,
    /// Quadros-chave que vieram sem o SPS ou o PPS e ganharam os guardados.
    cabecalhos_postos: u32 = 0,
};

/// De onde vêm os quadros: a câmera (na call) ou a tela (na conexão da transmissão).
pub const Fonte = enum {
    camera,
    tela,

    fn pega(f: Fonte, q: *camera.Quadro) bool {
        return switch (f) {
            .camera => camera.pega(q),
            .tela => tela.pega(q),
        };
    }

    fn pedeChave(f: Fonte) void {
        switch (f) {
            .camera => camera.pedeChave(),
            .tela => tela.pedeChave(),
        }
    }

    fn pedeCodec(f: Fonte, c: ?rtp.Codec) void {
        switch (f) {
            .camera => camera.pedeCodec(c),
            .tela => tela.pedeCodec(c),
        }
    }

    fn pedeTaxa(f: Fonte, bps: u32) void {
        switch (f) {
            .camera => camera.pedeTaxa(bps),
            .tela => tela.pedeTaxa(bps),
        }
    }

    fn saida(f: Fonte) camera.Saida {
        return switch (f) {
            .camera => camera.saida(),
            .tela => tela.saida(),
        };
    }

    /// O teto da taxa para o tamanho que sai.
    fn alvo(f: Fonte, s: camera.Saida) u32 {
        return switch (f) {
            .camera => @import("../core/camera_formato.zig").taxa(s.w, s.h, s.fps),
            .tela => tela.taxaAlvo(),
        };
    }
};

pub const Envio = struct {
    fonte: Fonte = .camera,
    /// Do READY (0: o servidor não deu camada para a nossa câmera).
    ssrc: u32 = 0,
    rtx: u32 = 0,
    /// O que o Discord mandou usar (op 4, op 14).
    codec_sessao: ?rtp.Codec = null,
    /// O que vale agora (null: nada que dê para codificar).
    codec: ?rtp.Codec = null,
    ligada: bool = false,
    anunciada: bool = false,
    /// O tamanho que o último op 12 disse (outro tamanho: o op 12 sai de novo).
    anunciada_w: u16 = 0,
    anunciada_h: u16 = 0,
    /// Os qps que o último op 12 disse (a qualidade automática da tela muda).
    anunciada_fps: u8 = 0,
    /// O servidor pediu 0 do nosso vídeo (op 15).
    pausada: bool = false,
    seq: u16 = 0,
    seq_rtx: u16 = 0,
    transporte: u16 = 0,
    picture_id: u15 = 0,
    hist: ?envio.Historico = null,
    pedacos: envio.Pedacos = .{},
    quadro: camera.Quadro = .{},
    cifrado: std.ArrayList(u8) = .empty,
    arrumado: std.ArrayList(u8) = .empty,
    /// O último SPS e PPS do H.264 e o quadro-chave que ganhou os dois.
    cabecalhos: sps.Cabecalhos = .{},
    completo: std.ArrayList(u8) = .empty,
    corrente: envio.Corrente = .{},
    limite_chave: envio.Limite = .{ .ms = chave_intervalo_ms },
    taxa: envio.Taxa = envio.Taxa.init(1_000_000),
    taxa_pedida: u32 = 0,
    fila: std.ArrayList(Saindo) = .empty,
    inicio_fila: usize = 0,
    credito: f64 = 0,
    credito_ms: i64 = 0,
    sr_ms: i64 = 0,
    pacotes: u32 = 0,
    octetos: u32 = 0,
    ts_ultimo: u32 = 0,
    ts_ultimo_ms: i64 = 0,
    tcc_chegaram: u32 = 0,
    tcc_perdidos: u32 = 0,
    perda_ms: i64 = 0,
    taxa_ms: i64 = 0,
    stats: Stats = .{},

    pub fn deinit(e: *Envio) void {
        if (e.hist) |*h| h.deinit(alloc);
        e.hist = null;
        e.pedacos.deinit(alloc);
        e.quadro.deinit();
        e.cifrado.deinit(alloc);
        e.arrumado.deinit(alloc);
        e.cabecalhos.deinit(alloc);
        e.completo.deinit(alloc);
        e.fila.deinit(alloc);
    }

    /// Os números de começo são sorteados (como pede o RTP).
    fn sorteia(e: *Envio, now: i64) void {
        var prng = std.Random.DefaultPrng.init(@as(u64, @bitCast(now)) ^ @intFromPtr(e) ^ e.ssrc);
        const r = prng.random();
        e.seq = r.int(u16);
        e.seq_rtx = r.int(u16);
        e.picture_id = r.int(u15);
    }

    /// READY: a camada que o servidor deu para a nossa câmera.
    pub fn onReady(e: *Envio, d: std.json.Value, audio_ssrc: u32, pediu: bool) void {
        const f = vj.readyCamada(d, audio_ssrc);
        e.ssrc = if (f) |x| x.ssrc else 0;
        e.rtx = if (f) |x| x.rtx else 0;
        e.anunciada = false;
        // Só conta numa conexão que pediu a camada (o vídeo ligado no IDENTIFY), e só a da
        // câmera (a da tela tem a situação dela).
        if (e.fonte == .camera) sem_camada.store(pediu and f == null, .release);
    }

    /// Op 4 e op 14 que chegam: o codec que o Discord quer de nós.
    pub fn onSessao(e: *Envio, d: std.json.Value) void {
        if (vj.codecSessao(d)) |cd| e.codec_sessao = cd;
    }

    /// Op 15 que chega: o servidor quer (ou não) o nosso vídeo.
    pub fn onQuer(e: *Envio, d: std.json.Value) void {
        if (e.ssrc == 0) return;
        const q = vj.querNosso(d, e.ssrc) orelse return;
        const pausa = q == 0;
        if (e.pausada and !pausa) e.pedeChave(std.math.maxInt(i64) / 2, true);
        e.pausada = pausa;
    }

    /// A conexão caiu e voltou (ou abriu de novo): tudo o que o outro lado sabia de nós se foi.
    pub fn reinicia(e: *Envio) void {
        e.anunciada = false;
        e.corrente.quebra();
        e.esvazia();
        if (e.hist) |*h| h.limpa();
        e.fonte.pedeChave();
        e.limite_chave.zera();
    }

    fn esvazia(e: *Envio) void {
        e.fila.clearRetainingCapacity();
        e.inicio_fila = 0;
    }

    fn pedeChave(e: *Envio, now: i64, forca: bool) void {
        if (!forca and !e.limite_chave.pode(now)) return;
        e.stats.chaves_pedidas += 1;
        e.fonte.pedeChave();
    }

    /// O op 12 sai de novo com o próximo quadro: alguém chegou (op 11), a transmissão voltou
    /// da pausa. O servidor nem sempre passa o op 12 de antes para quem entrou depois, e sem
    /// ele o vídeo não chega lá.
    pub fn reanuncia(e: *Envio) void {
        e.anunciada = false;
    }

    /// O DAVE trocou de chave (alguém entrou ou saiu): quem chegou não tem a referência do
    /// próximo quadro, nem o op 12.
    pub fn trocouChave(e: *Envio) void {
        if (!e.ligada) return;
        e.anunciada = false;
        e.corrente.quebra();
        e.fonte.pedeChave();
    }

    /// A câmera ligou ou desligou (o app mexe no Voice; a thread confere a cada volta).
    fn liga(e: *Envio, on: bool, audio_ssrc: u32, now: i64, io: anytype) void {
        if (on == e.ligada) return;
        e.ligada = on;
        if (on) {
            if (e.hist == null) e.hist = envio.Historico.init(alloc) catch null;
            e.sorteia(now);
            e.corrente.quebra();
            e.limite_chave.zera();
            e.taxa = envio.Taxa.init(1_000_000);
            e.taxa_pedida = 0;
            e.cabecalhos.esquece();
            e.fonte.pedeChave();
            return;
        }
        e.fonte.pedeCodec(null);
        if (e.anunciada) {
            var b: [128]u8 = undefined;
            if (vj.op12SemVideo(&b, audio_ssrc)) |p| io.texto(p);
        }
        e.anunciada = false;
        e.esvazia();
        if (e.hist) |*h| h.deinit(alloc);
        e.hist = null;
        e.pausada = false;
    }

    /// A cada volta do laço da conexão. `camera_ligada`: o que o app quer; `oferta`: o que
    /// este FFmpeg codifica (para escolher o codec); `pronta`: a conexão tem a chave do
    /// transporte (e o DAVE, se a call tem E2EE, já está valendo).
    pub fn tick(e: *Envio, now: i64, camera_ligada: bool, oferta: vj.Oferta, audio_ssrc: u32, pronta: bool, io: anytype) void {
        e.liga(camera_ligada and e.ssrc != 0, audio_ssrc, now, io);
        if (!e.ligada) return;
        e.codec = vj.codecEnvio(e.codec_sessao, oferta);
        e.fonte.pedeCodec(e.codec);
        if (!pronta or e.codec == null) {
            // Sem como mandar ainda: os quadros que chegam vão fora.
            while (e.fonte.pega(&e.quadro)) e.corrente.quebra();
            return;
        }
        e.ajustaTaxa(now);
        while (e.fonte.pega(&e.quadro)) e.umQuadro(now, audio_ssrc, io);
        e.enviaFila(now, io);
        if (e.pacotes > 0 and now - e.sr_ms >= sr_intervalo_ms) {
            e.sr_ms = now;
            const ts = e.ts_ultimo +% envio.ts90(now - e.ts_ultimo_ms);
            // `now` é o relógio de parede (net/fake_gateway.zig nowMs).
            const s = envio.sr(e.ssrc, now, ts, e.pacotes, e.octetos);
            io.rtcp(&s.cab, &s.corpo);
        }
    }

    fn umQuadro(e: *Envio, now: i64, audio_ssrc: u32, io: anytype) void {
        const q = &e.quadro;
        if (q.codec != e.codec.? or q.dados.items.len == 0) return;
        if (e.pausada) {
            e.corrente.quebra();
            return;
        }
        if (!e.corrente.aceita(q.numero, q.chave)) {
            e.stats.descartados += 1;
            e.pedeChave(now, false);
            return;
        }
        if (e.anunciada and (q.w != e.anunciada_w or q.h != e.anunciada_h or e.fonte.saida().fps != e.anunciada_fps)) {
            // Outro tamanho (a janela compartilhada mudou, outra qualidade) ou outros qps (a
            // qualidade automática): o op 12 diz o novo, e o SPS guardado era do de antes.
            e.anunciada = false;
            e.cabecalhos.esquece();
        }
        if (!e.anunciada) {
            const s = e.fonte.saida();
            var b: [512]u8 = undefined;
            if (vj.op12Camera(&b, audio_ssrc, .{ .ssrc = e.ssrc, .rtx = e.rtx, .w = q.w, .h = q.h, .fps = if (s.fps != 0) s.fps else 30, .taxa = e.taxa.alvo })) |p| io.texto(p);
            e.anunciada = true;
            e.anunciada_w = q.w;
            e.anunciada_h = q.h;
            e.anunciada_fps = s.fps;
        }
        var dados: []const u8 = q.dados.items;
        if (q.codec == .h264) {
            if (sps.normaliza(alloc, dados, &e.arrumado) catch false) dados = e.arrumado.items;
            // Quadro-chave sem o SPS ou o PPS (nem todo codificador manda): os guardados na
            // frente, ainda em claro (o DAVE vem depois).
            if (e.cabecalhos.completa(alloc, dados, &e.completo) catch false) {
                dados = e.completo.items;
                e.stats.cabecalhos_postos += 1;
            }
        }
        const claro = dados;
        dados = io.cifra(q.codec, claro, &e.cifrado) orelse {
            e.stats.sem_dave += 1;
            e.corrente.quebra();
            e.pedeChave(now, false);
            return;
        };
        envio.empacota(alloc, q.codec, dados, envio.max_carga, e.picture_id, &e.pedacos) catch {
            e.corrente.quebra();
            e.pedeChave(now, false);
            return;
        };
        e.picture_id +%= 1;
        e.stats.quadros += 1;
        e.ts_ultimo = q.ts;
        e.ts_ultimo_ms = now;
        const pt = for (rtp.tipos) |tp| {
            if (tp.codec == q.codec) break tp.pt;
        } else return;
        if (e.fila.items.len - e.inicio_fila + e.pedacos.lista.items.len > max_fila) {
            // Atrasado demais (a rede não dá conta): recomeça de um quadro-chave.
            e.esvazia();
            e.corrente.quebra();
            e.pedeChave(now, true);
            return;
        }
        for (0..e.pedacos.lista.items.len) |i| {
            const x = e.pedacos.lista.items[i];
            const carga = e.pedacos.carga(i);
            const seq = e.seq;
            e.seq +%= 1;
            var s: Saindo = undefined;
            var elems: [envio.ext_bytes]u8 = undefined;
            envio.cabecalho(&s.cab, &elems, pt, x.marker, seq, q.ts, e.ssrc, .{ .transporte = e.transporte, .tela = e.fonte == .tela });
            e.transporte +%= 1;
            @memcpy(s.plano[0..envio.ext_bytes], &elems);
            @memcpy(s.plano[envio.ext_bytes..][0..carga.len], carga);
            s.n = @intCast(envio.ext_bytes + carga.len);
            s.quando = now;
            e.fila.append(alloc, s) catch return;
            if (e.hist) |*h| h.guarda(seq, q.ts, x.marker, carga);
        }
    }

    /// Manda o que cabe no crédito de agora (2,5 vezes a taxa, com um mínimo).
    fn enviaFila(e: *Envio, now: i64, io: anytype) void {
        const dt: f64 = @floatFromInt(@max(now - e.credito_ms, 0));
        e.credito_ms = now;
        const bps: f64 = @floatFromInt(@max(e.taxa.valor(), 300_000));
        e.credito = @min(e.credito + dt * bps * 2.5 / 8000.0, 48 * 1024);
        if (e.inicio_fila < e.fila.items.len and now - e.fila.items[e.inicio_fila].quando > atraso_max_ms) {
            e.esvazia();
            e.corrente.quebra();
            e.pedeChave(now, true);
            return;
        }
        // Pelo menos dois pacotes por volta, para nada ficar parado com o crédito no zero.
        var mandou: usize = 0;
        while (e.inicio_fila < e.fila.items.len and (e.credito > 0 or mandou < 2)) {
            const s = &e.fila.items[e.inicio_fila];
            io.envia(&s.cab, s.plano[0..s.n]);
            e.credito -= @floatFromInt(@as(u32, s.n) + 36);
            e.pacotes +%= 1;
            e.octetos +%= @as(u32, s.n) - @as(u32, envio.ext_bytes);
            e.stats.pacotes += 1;
            e.inicio_fila += 1;
            mandou += 1;
        }
        if (e.inicio_fila == e.fila.items.len) e.esvazia();
    }

    /// Ainda há pacotes esperando a vez (o laço acorda mais cedo).
    pub fn temFila(e: *const Envio) bool {
        return e.inicio_fila < e.fila.items.len;
    }

    fn ajustaTaxa(e: *Envio, now: i64) void {
        const s = e.fonte.saida();
        if (s.w != 0) e.taxa.alvo = e.fonte.alvo(s);
        // A perda do retorno de transporte, a cada segundo.
        if (now - e.perda_ms >= 1000) {
            e.perda_ms = now;
            const total = e.tcc_chegaram + e.tcc_perdidos;
            if (total >= 20) e.taxa.perda(@as(f32, @floatFromInt(e.tcc_perdidos)) / @as(f32, @floatFromInt(total)), now);
            e.tcc_chegaram = 0;
            e.tcc_perdidos = 0;
        }
        const v = e.taxa.valor();
        const d = if (v > e.taxa_pedida) v - e.taxa_pedida else e.taxa_pedida - v;
        if (e.taxa_pedida == 0 or (@as(u64, d) * 10 > e.taxa_pedida and now - e.taxa_ms >= 1000)) {
            e.taxa_pedida = v;
            e.taxa_ms = now;
            e.fonte.pedeTaxa(v);
        }
    }

    /// Um RTCP que chegou (já sem a criptografia do transporte).
    pub fn rtcp(e: *Envio, pacote: []const u8, now: i64, io: anytype) void {
        if (!e.ligada or e.ssrc == 0) return;
        var r: envio.Retorno = .{};
        if (!envio.leRtcp(pacote, e.ssrc, &r)) return;
        if (r.chave) e.pedeChave(now, false);
        if (r.remb) |b| e.taxa.remb(b);
        if (r.perda_rr) |p| e.taxa.perda(@as(f32, @floatFromInt(p)) / 256.0, now);
        e.tcc_chegaram +|= r.tcc_chegaram;
        e.tcc_perdidos +|= r.tcc_perdidos;
        const pt_rtx = for (rtp.tipos) |tp| {
            if (e.codec != null and tp.codec == e.codec.?) break tp.rtx;
        } else return;
        const h = if (e.hist) |*x| x else return;
        for (r.nackSlice()) |seq| {
            const g = h.reenviar(seq, now, rtx_intervalo_ms) orelse continue;
            var s: Saindo = undefined;
            var elems: [envio.ext_bytes]u8 = undefined;
            envio.cabecalho(&s.cab, &elems, pt_rtx, g.marker, e.seq_rtx, g.ts, e.rtx, .{ .transporte = e.transporte, .reparo = true, .tela = e.fonte == .tela });
            e.seq_rtx +%= 1;
            e.transporte +%= 1;
            @memcpy(s.plano[0..envio.ext_bytes], &elems);
            const carga = envio.cargaRtx(s.plano[envio.ext_bytes..], seq, g.carga) orelse continue;
            io.envia(&s.cab, s.plano[0 .. envio.ext_bytes + carga.len]);
            e.stats.rtx += 1;
        }
    }

    pub fn takeStats(e: *Envio) Stats {
        defer e.stats = .{};
        return e.stats;
    }
};

// --- A demonstração ------------------------------------------------------------------

/// Sem rede: o que sairia volta para a recepção da própria call (net/video_recebe.zig),
/// como se viesse de alguém com o nosso nome. Prova o caminho inteiro (codificar,
/// empacotar, montar, decodificar) e é o que o nosso quadro mostra na demonstração.
pub const Eco = struct {
    eu: Id,
    fonte: Fonte = .camera,
    ssrc: u32 = 0x5E1F,
    anunciado: bool = false,
    seq: u16 = 100,
    picture_id: u15 = 0,
    quadro: camera.Quadro = .{},
    pedacos: envio.Pedacos = .{},
    corrente: envio.Corrente = .{},

    pub fn deinit(c: *Eco) void {
        c.quadro.deinit();
        c.pedacos.deinit(alloc);
    }

    const Claro = struct {
        fonte: Fonte,

        pub fn decifra(_: Claro, _: u32, _: Id, q: []const u8, _: *std.ArrayList(u8)) ?[]const u8 {
            return q;
        }
        pub fn pli(io: Claro, _: u32) void {
            io.fonte.pedeChave();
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

    /// `ligada`: a nossa câmera (ou tela) está ligada; `vr`: a recepção da demonstração.
    pub fn passo(c: *Eco, now: i64, ligada: bool, codec: rtp.Codec, vr: anytype) void {
        c.fonte.pedeCodec(if (ligada) codec else null);
        if (!ligada) {
            if (c.anunciado) vr.saiu(c.eu);
            c.anunciado = false;
            return;
        }
        if (!c.anunciado) {
            var b: [160]u8 = undefined;
            const json = std.fmt.bufPrint(&b, "{{\"user_id\":\"{d}\",\"audio_ssrc\":0,\"video_ssrc\":{d},\"rtx_ssrc\":{d},\"streams\":[{{\"type\":\"video\",\"rid\":\"100\",\"ssrc\":{d},\"rtx_ssrc\":{d}}}]}}", .{ c.eu, c.ssrc, c.ssrc + 1, c.ssrc, c.ssrc + 1 }) catch return;
            const p = std.json.parseFromSlice(std.json.Value, alloc, json, .{}) catch return;
            defer p.deinit();
            vr.op12(vj.parseOp12(p.value) orelse return, Nada{});
            c.anunciado = true;
            c.fonte.pedeChave();
        }
        vr.tick(now, Claro{ .fonte = c.fonte });
        const pt = for (rtp.tipos) |tp| {
            if (tp.codec == codec) break tp.pt;
        } else return;
        while (c.fonte.pega(&c.quadro)) {
            const q = &c.quadro;
            if (q.codec != codec or !c.corrente.aceita(q.numero, q.chave)) {
                c.fonte.pedeChave();
                continue;
            }
            envio.empacota(alloc, codec, q.dados.items, envio.max_carga, c.picture_id, &c.pedacos) catch continue;
            c.picture_id +%= 1;
            for (0..c.pedacos.lista.items.len) |i| {
                vr.pacote(pt, c.ssrc, c.seq, q.ts, c.pedacos.lista.items[i].marker, c.pedacos.carga(i), now, Claro{ .fonte = c.fonte });
                c.seq +%= 1;
            }
        }
    }
};
