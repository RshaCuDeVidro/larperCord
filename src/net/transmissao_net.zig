//! Assistir a uma transmissão no Discord de verdade (core/transmissao.zig). Roda na thread
//! da rede, chamado pelo gateway de net/discord.zig (`g` é o Gateway de lá).
//!
//! O caminho, como no cliente oficial: o op 20 (Watch Stream) com a chave da transmissão;
//! o Discord responde com STREAM_CREATE (o `rtc_server_id` da conexão de voz dela e quem
//! está assistindo) e STREAM_SERVER_UPDATE (o endereço e o token). Aí abre a segunda
//! conexão de voz (net/voice.zig, `tipo` .tela): o IDENTIFY leva o `rtc_server_id` como
//! `server_id` e a mesma `session_id` da call; o grupo do DAVE dela é o `rtc_server_id`
//! menos um (net/video_json.zig, `grupoDave`). STREAM_UPDATE muda quantos assistem e se
//! está pausada; STREAM_DELETE acaba (com o porquê). Parar manda o op 19. Sair da call
//! também acaba (a transmissão é de quem está no canal).
//!
//! Os ops 18, 19, 20 e 22 esperam o gateway pronto e o teto de envio (net/gw_budget.zig):
//! são de um clique, então uma fila de quatro basta (net/video_json.zig `Fila`).
//!
//! A nossa transmissão (`envio`) segue o mesmo caminho do outro lado: o op 18 (Create
//! Stream, com o servidor e o canal da call) quando a captura já tem a tela escolhida, e
//! logo atrás o op 22 sem pausa (para o servidor ela pode nascer pausada, e quem assiste uma
//! pausada no app oficial fica só com o som); o STREAM_CREATE com a nossa chave dá o
//! `rtc_server_id` e quem assiste, o STREAM_SERVER_UPDATE o endereço e o token, e a conexão
//! de voz abre como `tela_envio` (manda a tela e o som; o grupo do DAVE também é o
//! `rtc_server_id` menos um). O `self_stream` da nossa voz o Discord liga sozinho. O op 22
//! pausa e volta; um STREAM_CREATE ou STREAM_UPDATE dizendo `paused` sem a pessoa ter pausado
//! manda o op 22 sem pausa de novo; voltar da pausa faz a conexão anunciar o vídeo de novo.
//! O op 19 encerra; o STREAM_DELETE da nossa chave (ou a conexão que cai de vez) acaba com o
//! porquê.
//!
//! As miniaturas (core/miniatura.zig): com a nossa no ar, a primeira logo depois de a conexão
//! abrir e as outras a cada 5 minutos, um quadro da captura (net/tela_envia.zig) em JPEG no
//! POST /streams/{chave}/preview; a dos outros, o GET da mesma rota quando a tela pede.
const std = @import("std");
const tr = @import("../core/transmissao.zig");
const mini = @import("../core/miniatura.zig");
const jpeg = @import("../core/jpeg_escrita.zig");
const tela_envia = @import("tela_envia.zig");
const vj = @import("video_json.zig");
const privacidade_proto = @import("privacidade_proto.zig");
const voice_mod = @import("voice.zig");
const Id = @import("../core/types.zig").Id;

const alloc = std.heap.c_allocator;
const nowMs = @import("fake_gateway.zig").nowMs;
const monoMs = @import("fake_gateway.zig").monoMs;

/// O servidor da transmissão foi embora (endpoint null): espera outro por este tempo.
const espera_servidor_ms: i64 = 15_000;

/// A nossa transmissão do lado da rede.
pub const Envio = struct {
    chave: ?vj.Chave = null,
    alvo: tr.Alvo = .{ .channel = 0, .user = 0 },
    rtc_server: Id = 0,
    endpoint: [256]u8 = @splat(0),
    endpoint_len: usize = 0,
    token: [256]u8 = @splat(0),
    token_len: usize = 0,
    voice: ?*voice_mod.Voice = null,
    espera_ate: i64 = 0,
    /// A pessoa apertou Pausar (só aí uma transmissão pausada fica pausada).
    pausada_por_nos: bool = false,
    /// O último op 22 sem pausa que saiu sozinho (o servidor dizendo `paused`).
    despausou_ms: i64 = std.math.minInt(i64) / 2,
    /// Quando mandar a próxima miniatura, e o quadro pedido à captura (e desde quando).
    agenda: mini.Agenda = .{},
    mini_pedida: bool = false,
    mini_pedida_ms: i64 = 0,

    fn esquece(x: *Envio) void {
        std.crypto.secureZero(u8, &x.token);
        x.* = .{};
    }
};

pub const Estado = struct {
    /// A transmissão que pedimos (null: nenhuma).
    chave: ?vj.Chave = null,
    alvo: tr.Alvo = .{ .channel = 0, .user = 0 },
    rtc_server: Id = 0,
    endpoint: [256]u8 = @splat(0),
    endpoint_len: usize = 0,
    token: [256]u8 = @splat(0),
    token_len: usize = 0,
    voice: ?*voice_mod.Voice = null,
    fila: vj.Fila = .{},
    /// Esperando um servidor novo até aqui (0: não está esperando).
    espera_ate: i64 = 0,
    /// A nossa.
    envio: Envio = .{},

    fn esquece(e: *Estado) void {
        std.crypto.secureZero(u8, &e.token);
        // Cópias antes: o literal escreve em `e` enquanto lê.
        const fila = e.fila;
        const envio = e.envio;
        e.* = .{ .fila = fila, .envio = envio };
    }
};

fn emit(g: anytype, ev: tr.Event) void {
    g.emit(.{ .transmissao = ev });
}

fn situacao(g: anytype, s: tr.Situacao, motivo: tr.Motivo) void {
    emit(g, .{ .situacao = .{ .user = g.tr.alvo.user, .s = s, .motivo = motivo } });
}

/// Acabou sem a gente pedir: fecha tudo (manda o op 19 se `avisa`) e conta por quê.
fn acabou(g: anytype, avisa: bool, motivo: tr.Motivo) void {
    const user = g.tr.alvo.user;
    parar(g, avisa);
    emit(g, .{ .situacao = .{ .user = user, .s = .acabou, .motivo = motivo } });
}

fn enfileira(g: anytype, op: u8, k: vj.Chave) void {
    enfileiraOp(g, .{ .op = op, .chave = k });
}

fn enfileiraOp(g: anytype, o: vj.Pedido) void {
    g.tr.fila.poe(o);
    solta(g);
}

/// Manda o que espera, se o gateway e o teto deixam.
fn solta(g: anytype) void {
    const f = &g.tr.fila;
    while (f.primeiro()) |it| {
        if (!g.ws_live or !g.ws_ready) return;
        const agora = monoMs();
        if (!g.outbox.budget.allows(agora)) return;
        var b: [200]u8 = undefined;
        const p = vj.pedidoJson(&b, it) orelse {
            f.tira();
            continue;
        };
        g.outbox.budget.note(agora);
        if (!g.writeWs(p)) return;
        f.tira();
    }
}

/// A nossa voltou da pausa: a conexão dela anuncia o vídeo e o som de novo (quem chegou
/// enquanto estava pausada também precisa).
fn reanunciaNossa(g: anytype) void {
    if (g.tr.envio.voice) |vc| vc.reanunciar.store(true, .release);
}

fn fechaVoz(g: anytype) void {
    const e = &g.tr;
    if (e.voice) |vc| {
        vc.stop();
        vc.deinit();
        alloc.destroy(vc);
        e.voice = null;
    }
}

pub fn execute(g: anytype, cmd: tr.Cmd) void {
    switch (cmd) {
        .assistir => |a| {
            parar(g, true);
            const e = &g.tr;
            e.alvo = a;
            // Só de dentro da call (a sessão de voz é a mesma da conexão da transmissão).
            if (g.voice_channel == 0 or g.voice_channel != a.channel or g.voice_session_len == 0) {
                situacao(g, .acabou, .outro);
                return;
            }
            var kb: [vj.max_chave]u8 = undefined;
            const k = vj.Chave.de(vj.chave(&kb, .{ .guild = a.guild, .channel = a.channel, .user = a.user }) orelse return) orelse return;
            e.chave = k;
            situacao(g, .pedindo, .outro);
            enfileira(g, 20, k);
        },
        .parar => {
            const user = g.tr.alvo.user;
            parar(g, true);
            emit(g, .{ .situacao = .{ .user = user, .s = .nenhuma } });
        },
        .transmitir => |a| {
            pararNossa(g, true);
            const x = &g.tr.envio;
            x.alvo = a;
            // Só de dentro da call, e a transmissão é nossa.
            if (g.voice_channel == 0 or g.voice_channel != a.channel or g.voice_session_len == 0 or a.user != g.me or g.me == 0) {
                emit(g, .{ .nossa = .{ .s = .acabou, .motivo = .outro } });
                return;
            }
            var kb: [vj.max_chave]u8 = undefined;
            const k = vj.Chave.de(vj.chave(&kb, .{ .guild = a.guild, .channel = a.channel, .user = a.user }) orelse return) orelse return;
            x.chave = k;
            emit(g, .{ .nossa = .{ .s = .pedindo } });
            // O op 18 e, logo atrás, o op 22 sem pausa.
            g.tr.fila.transmitir(k);
            solta(g);
        },
        .pausar => |on| if (g.tr.envio.chave) |k| {
            g.tr.envio.pausada_por_nos = on;
            enfileiraOp(g, .{ .op = 22, .chave = k, .pausada = on });
            if (!on) reanunciaNossa(g);
        },
        .encerrar => {
            pararNossa(g, true);
            emit(g, .{ .nossa = .{ .s = .nenhuma } });
        },
        .miniatura => |a| pedeMiniatura(g, a),
    }
}

/// O endereço da miniatura da transmissão de alguém (GET /streams/{chave}/preview).
fn pedeMiniatura(g: anytype, a: tr.Alvo) void {
    const url: ?[]u8 = blk: {
        var kb: [vj.max_chave]u8 = undefined;
        const k = vj.chave(&kb, .{ .guild = a.guild, .channel = a.channel, .user = a.user }) orelse break :blk null;
        var pb: [200]u8 = undefined;
        const path = std.fmt.bufPrint(&pb, "/streams/{s}/preview", .{k}) catch break :blk null;
        var resp = g.request("GET", path, null) orelse break :blk null;
        defer resp.body.deinit(alloc);
        if (resp.status != 200) break :blk null;
        break :blk mini.lerUrl(alloc, resp.body.items);
    };
    emit(g, .{ .miniatura = .{ .alvo = a, .url = url, .ms = nowMs() } });
}

/// A nossa miniatura, quando é hora: pede um quadro à captura e, quando ele vem (e não é
/// preto), manda em JPEG. Pausada, espera voltar.
fn miniaturaNossa(g: anytype) void {
    const x = &g.tr.envio;
    const k = x.chave orelse return;
    if (x.voice == null or x.rtc_server == 0) {
        x.agenda.para();
        x.mini_pedida = false;
        return;
    }
    const agora = monoMs();
    if (!x.agenda.ativa) x.agenda.comeca(agora);
    if (x.pausada_por_nos or !x.agenda.devida(agora)) return;
    // Desligada na conta (Privacidade e segurança, ou o app oficial): nenhuma foto sai;
    // confere de novo na próxima vez, se ligarem no meio.
    const cfg = g.settingsCache();
    if (cfg.have and privacidade_proto.previasDesligadas(cfg.bytes.items)) {
        x.mini_pedida = false;
        return x.agenda.enviou(agora);
    }
    if (!x.mini_pedida) {
        tela_envia.pedeMiniatura();
        x.mini_pedida = true;
        x.mini_pedida_ms = agora;
        return;
    }
    var px: std.ArrayList(u8) = .empty;
    defer px.deinit(alloc);
    const tam = tela_envia.pegaMiniatura(alloc, &px) orelse {
        // Nenhum quadro em 5 s (a tela parada não manda quadro): pede de novo depois.
        if (agora - x.mini_pedida_ms >= 5000) {
            x.mini_pedida = false;
            x.agenda.semImagem(agora);
        }
        return;
    };
    x.mini_pedida = false;
    if (mini.quasePreta(px.items, tam[0], tam[1])) return x.agenda.semImagem(agora);
    const jpg = jpeg.codificar(alloc, px.items, tam[0], tam[1], @as(usize, tam[0]) * 4, mini.qualidade) catch return x.agenda.falhou(agora);
    defer alloc.free(jpg);
    const corpo = mini.corpoUpload(alloc, jpg) catch return x.agenda.falhou(agora);
    defer alloc.free(corpo);
    var pb: [200]u8 = undefined;
    const path = std.fmt.bufPrint(&pb, "/streams/{s}/preview", .{k.slice()}) catch return;
    var resp = g.request("POST", path, corpo) orelse return x.agenda.falhou(monoMs());
    defer resp.body.deinit(alloc);
    if (resp.status >= 200 and resp.status < 300) x.agenda.enviou(monoMs()) else x.agenda.falhou(monoMs());
}

fn fechaVozNossa(g: anytype) void {
    const x = &g.tr.envio;
    if (x.voice) |vc| {
        vc.stop();
        vc.deinit();
        alloc.destroy(vc);
        x.voice = null;
    }
}

/// Para a nossa (`avisa`: manda o op 19). Não emite nada.
fn pararNossa(g: anytype, avisa: bool) void {
    const x = &g.tr.envio;
    fechaVozNossa(g);
    if (x.chave) |k| if (avisa) enfileira(g, 19, k);
    x.esquece();
}

/// A nossa acabou sem a gente pedir: fecha tudo e conta por quê.
fn acabouNossa(g: anytype, avisa: bool, motivo: tr.Motivo) void {
    pararNossa(g, avisa);
    emit(g, .{ .nossa = .{ .s = .acabou, .motivo = motivo } });
}

fn ehNossa(g: anytype, k: *const vj.Chave) bool {
    const atual = g.tr.envio.chave orelse return false;
    return atual.eql(k.slice());
}

/// Abre a conexão de voz da nossa transmissão quando já há servidor, endereço e token.
fn tentaNossa(g: anytype) void {
    const x = &g.tr.envio;
    if (x.voice != null or x.chave == null or x.rtc_server == 0) return;
    if (x.endpoint_len == 0 or x.token_len == 0 or g.voice_session_len == 0 or g.me == 0) return;
    const grupo = vj.grupoDave(x.rtc_server);
    if (grupo == 0) return;
    const vc = alloc.create(voice_mod.Voice) catch return;
    vc.* = voice_mod.Voice.init(g.sink, x.rtc_server, grupo, g.me, x.endpoint[0..x.endpoint_len], x.token[0..x.token_len], g.voice_session[0..g.voice_session_len], true, false);
    vc.tipo = .tela_envio;
    vc.dono = g.me;
    vc.start() catch {
        vc.deinit();
        alloc.destroy(vc);
        acabouNossa(g, true, .caiu);
        return;
    };
    x.voice = vc;
    emit(g, .{ .nossa = .{ .s = .conectando } });
}

/// STREAM_* da nossa chave. true: era da nossa.
fn dispatchNossa(g: anytype, t: []const u8, d: std.json.Value) bool {
    const x = &g.tr.envio;
    if (x.chave == null) return false;
    if (std.mem.eql(u8, t, "STREAM_CREATE") or std.mem.eql(u8, t, "STREAM_UPDATE")) {
        const cr = vj.parseCriada(d) orelse return false;
        if (!ehNossa(g, &cr.chave)) return false;
        if (cr.rtc_server != 0 and cr.rtc_server != x.rtc_server) {
            fechaVozNossa(g);
            x.rtc_server = cr.rtc_server;
            tentaNossa(g);
        }
        // Pausada sem a pessoa ter pausado: despausa de novo (quem assiste uma pausada no
        // app oficial fica só com o som).
        const agora = monoMs();
        const despausa = vj.despausar(cr.pausada, x.pausada_por_nos, agora, x.despausou_ms);
        if (despausa) {
            x.despausou_ms = agora;
            enfileiraOp(g, .{ .op = 22, .chave = cr.chave, .pausada = false });
            reanunciaNossa(g);
        }
        emit(g, .{ .nossa_espectadores = .{ .n = cr.espectadores, .pausada = cr.pausada and !despausa } });
        return true;
    }
    if (std.mem.eql(u8, t, "STREAM_SERVER_UPDATE")) {
        const sv = vj.parseServidor(d) orelse return false;
        if (!ehNossa(g, &sv.chave)) return false;
        fechaVozNossa(g);
        x.token_len = sv.token.len;
        @memcpy(x.token[0..sv.token.len], sv.token);
        const ep = sv.endpoint orelse {
            x.endpoint_len = 0;
            x.espera_ate = nowMs() + espera_servidor_ms;
            emit(g, .{ .nossa = .{ .s = .conectando } });
            return true;
        };
        x.endpoint_len = ep.len;
        @memcpy(x.endpoint[0..ep.len], ep);
        x.espera_ate = 0;
        tentaNossa(g);
        return true;
    }
    if (std.mem.eql(u8, t, "STREAM_DELETE")) {
        const del = vj.parseApagada(d) orelse return false;
        if (!ehNossa(g, &del.chave)) return false;
        // Encerrada por nós em outro aparelho também conta como acabou.
        acabouNossa(g, false, if (del.fora_do_ar) .caiu else del.motivo);
        return true;
    }
    return false;
}

/// Para de assistir (`avisa`: manda o op 19). Não emite nada.
fn parar(g: anytype, avisa: bool) void {
    const e = &g.tr;
    fechaVoz(g);
    if (e.chave) |k| if (avisa) enfileira(g, 19, k);
    e.esquece();
}

/// Saímos da call: as transmissões acabam junto (o Discord já sabe, sem op 19).
pub fn saiuDaCall(g: anytype) void {
    if (g.tr.envio.chave != null or g.tr.envio.voice != null) {
        pararNossa(g, false);
        emit(g, .{ .nossa = .{ .s = .nenhuma } });
    }
    if (g.tr.chave == null and g.tr.voice == null) return;
    const user = g.tr.alvo.user;
    parar(g, false);
    emit(g, .{ .situacao = .{ .user = user, .s = .nenhuma } });
}

fn nossa(g: anytype, k: *const vj.Chave) bool {
    const atual = g.tr.chave orelse return false;
    return atual.eql(k.slice());
}

/// STREAM_CREATE, STREAM_UPDATE, STREAM_SERVER_UPDATE e STREAM_DELETE. true: era um deles.
pub fn dispatch(g: anytype, t: []const u8, d: std.json.Value) bool {
    if (!std.mem.startsWith(u8, t, "STREAM_")) return false;
    if (dispatchNossa(g, t, d)) return true;
    const e = &g.tr;
    if (std.mem.eql(u8, t, "STREAM_CREATE") or std.mem.eql(u8, t, "STREAM_UPDATE")) {
        const cr = vj.parseCriada(d) orelse return true;
        if (!nossa(g, &cr.chave)) return true;
        if (cr.rtc_server != 0 and cr.rtc_server != e.rtc_server) {
            // Outro servidor para a mesma transmissão: a conexão de antes não vale.
            fechaVoz(g);
            e.rtc_server = cr.rtc_server;
            tenta(g);
        }
        emit(g, .{ .espectadores = .{ .user = e.alvo.user, .n = cr.espectadores, .pausada = cr.pausada } });
        return true;
    }
    if (std.mem.eql(u8, t, "STREAM_SERVER_UPDATE")) {
        const sv = vj.parseServidor(d) orelse return true;
        if (!nossa(g, &sv.chave)) return true;
        fechaVoz(g);
        e.token_len = sv.token.len;
        @memcpy(e.token[0..sv.token.len], sv.token);
        const ep = sv.endpoint orelse {
            // O servidor foi embora: espera o próximo.
            e.endpoint_len = 0;
            e.espera_ate = nowMs() + espera_servidor_ms;
            situacao(g, .conectando, .outro);
            return true;
        };
        e.endpoint_len = ep.len;
        @memcpy(e.endpoint[0..ep.len], ep);
        e.espera_ate = 0;
        tenta(g);
        return true;
    }
    if (std.mem.eql(u8, t, "STREAM_DELETE")) {
        const del = vj.parseApagada(d) orelse return true;
        if (!nossa(g, &del.chave)) return true;
        // Pedido nosso de outro aparelho conta como acabou.
        acabou(g, false, if (del.fora_do_ar) .caiu else del.motivo);
        return true;
    }
    return true;
}

/// Abre a conexão de voz da transmissão quando já há servidor, endereço e token.
fn tenta(g: anytype) void {
    const e = &g.tr;
    if (e.voice != null or e.chave == null or e.rtc_server == 0) return;
    if (e.endpoint_len == 0 or e.token_len == 0 or g.voice_session_len == 0 or g.me == 0) return;
    const grupo = vj.grupoDave(e.rtc_server);
    if (grupo == 0) return;
    const vc = alloc.create(voice_mod.Voice) catch return;
    vc.* = voice_mod.Voice.init(g.sink, e.rtc_server, grupo, g.me, e.endpoint[0..e.endpoint_len], e.token[0..e.token_len], g.voice_session[0..g.voice_session_len], true, g.voice_deaf);
    vc.tipo = .tela;
    vc.dono = e.alvo.user;
    vc.start() catch {
        vc.deinit();
        alloc.destroy(vc);
        situacao(g, .acabou, .caiu);
        return;
    };
    e.voice = vc;
    situacao(g, .conectando, .outro);
}

/// A cada volta do laço do gateway: a fila dos ops, a conexão que terminou sozinha e o
/// servidor que não voltou.
pub fn tick(g: anytype) void {
    const e = &g.tr;
    solta(g);
    // Fomos para outra call: as transmissões eram da de antes.
    if (e.envio.chave != null and g.voice_channel != 0 and g.voice_channel != e.envio.alvo.channel) {
        pararNossa(g, true);
        emit(g, .{ .nossa = .{ .s = .nenhuma } });
    }
    tickNossa(g);
    if (e.chave != null and g.voice_channel != 0 and g.voice_channel != e.alvo.channel) return saiuDaCall(g);
    if (e.voice) |vc| switch (vc.ended.load(.acquire)) {
        .running => {},
        // Movido: espera o STREAM_SERVER_UPDATE novo.
        .moved => {
            fechaVoz(g);
            e.espera_ate = nowMs() + espera_servidor_ms;
        },
        .fatal, .stopped => acabou(g, true, .caiu),
    };
    if (e.espera_ate != 0 and nowMs() >= e.espera_ate) {
        e.espera_ate = 0;
        if (e.voice == null and e.chave != null) acabou(g, true, .caiu);
    }
    // Ensurdecer vale também para o som da transmissão.
    if (e.voice) |vc| vc.setFlags(true, g.voice_deaf);
}

fn tickNossa(g: anytype) void {
    const x = &g.tr.envio;
    if (x.voice) |vc| switch (vc.ended.load(.acquire)) {
        .running => {},
        .moved => {
            fechaVozNossa(g);
            x.espera_ate = nowMs() + espera_servidor_ms;
        },
        .fatal, .stopped => acabouNossa(g, true, .caiu),
    };
    if (x.espera_ate != 0 and nowMs() >= x.espera_ate) {
        x.espera_ate = 0;
        if (x.voice == null and x.chave != null) acabouNossa(g, true, .caiu);
    }
    miniaturaNossa(g);
}

pub fn shutdown(g: anytype) void {
    fechaVoz(g);
    fechaVozNossa(g);
}
