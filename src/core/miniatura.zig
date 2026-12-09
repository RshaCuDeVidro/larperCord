//! A miniatura das transmissões (Go Live), como no cliente oficial: a imagem parada que o
//! Discord mostra de cada transmissão para quem ainda não está assistindo.
//!
//!  - A nossa: quem transmite manda (POST /streams/{chave}/preview, `{"thumbnail": <data
//!    URL de um JPEG>}`). A primeira sai pouco depois de a transmissão conectar, assim que
//!    a imagem não é mais preta (uma tela fica preta até o que é compartilhado desenhar),
//!    e depois a cada 5 minutos: o quadro reduzido para caber em 512×288, um JPEG na
//!    qualidade 92. Uma que falha é tentada de novo um minuto depois, até três vezes.
//!    `Agenda` diz quando; quem pega o quadro é net/tela_envia.zig, quem manda é
//!    net/transmissao_net.zig.
//!  - A dos outros: GET /streams/{chave}/preview devolve o endereço da imagem. Só é pedida
//!    quando a tela mostra a prévia (o mouse no selo AO VIVO de alguém na lista dos canais
//!    de voz, ou o quadro de quem transmite na grade da call sem estarmos assistindo), no
//!    máximo uma vez por minuto por transmissão (meio minuto depois de uma falha), nunca
//!    sozinha. `Miniaturas` guarda o endereço de cada uma (no Store, `tr.miniaturas`).
//!
//! Sem rede (testável).
const std = @import("std");
const Alvo = @import("transmissao.zig").Alvo;
const j = @import("../net/jsonx.zig");

const alloc = std.heap.c_allocator;

/// O tamanho em que a nossa miniatura cabe e a qualidade do JPEG.
pub const largura: u32 = 512;
pub const altura: u32 = 288;
pub const qualidade: u8 = 92;

// --- A nossa -----------------------------------------------------------------------

/// A primeira miniatura: um pouco depois de a transmissão conectar (a captura e o
/// codificador já estão trazendo quadros).
pub const primeira_ms: i64 = 3000;
pub const intervalo_ms: i64 = 5 * 60_000;
/// Depois de uma falha, tenta de novo neste tempo, até `max_repeticoes` vezes.
pub const repete_ms: i64 = 60_000;
pub const max_repeticoes: u8 = 3;
/// A imagem ainda preta (ou nenhum quadro ainda): olha de novo neste tempo.
pub const sem_imagem_ms: i64 = 1000;

/// Quando mandar a próxima miniatura da nossa transmissão.
pub const Agenda = struct {
    ativa: bool = false,
    proxima: i64 = 0,
    falhas: u8 = 0,

    /// A transmissão conectou.
    pub fn comeca(a: *Agenda, now: i64) void {
        a.* = .{ .ativa = true, .proxima = now + primeira_ms };
    }

    pub fn para(a: *Agenda) void {
        a.* = .{};
    }

    pub fn devida(a: *const Agenda, now: i64) bool {
        return a.ativa and now >= a.proxima;
    }

    pub fn enviou(a: *Agenda, now: i64) void {
        a.falhas = 0;
        a.proxima = now + intervalo_ms;
    }

    /// A imagem estava preta, ou a captura não trouxe quadro: tenta logo de novo.
    pub fn semImagem(a: *Agenda, now: i64) void {
        a.proxima = now + sem_imagem_ms;
    }

    /// O envio falhou: de novo em um minuto, até três vezes; depois, só na próxima vez.
    pub fn falhou(a: *Agenda, now: i64) void {
        a.falhas += 1;
        if (a.falhas > max_repeticoes) {
            a.falhas = 0;
            a.proxima = now + intervalo_ms;
            return;
        }
        a.proxima = now + repete_ms;
    }
};

/// A imagem é (quase) toda preta: o que a captura entrega antes de a janela ou a tela
/// desenhar. Olha um pixel a cada 4 em cada direção.
pub fn quasePreta(rgba: []const u8, w: u32, h: u32) bool {
    if (w == 0 or h == 0 or rgba.len < @as(usize, w) * h * 4) return true;
    var claros: usize = 0;
    var total: usize = 0;
    var y: usize = 0;
    while (y < h) : (y += 4) {
        var x: usize = 0;
        while (x < w) : (x += 4) {
            const p = rgba[(y * w + x) * 4 ..][0..3];
            total += 1;
            if (@as(u32, p[0]) + p[1] + p[2] > 3 * 16) claros += 1;
        }
    }
    // Menos de 0,5% dos pixels com alguma luz.
    return claros * 200 < total;
}

/// O corpo do POST: `{"thumbnail":"data:image/jpeg;base64,…"}`. Alocado com `gpa`.
pub fn corpoUpload(gpa: std.mem.Allocator, jpeg: []const u8) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const cab = "{\"thumbnail\":\"data:image/jpeg;base64,";
    const fim = "\"}";
    const out = try gpa.alloc(u8, cab.len + enc.calcSize(jpeg.len) + fim.len);
    @memcpy(out[0..cab.len], cab);
    _ = enc.encode(out[cab.len..][0..enc.calcSize(jpeg.len)], jpeg);
    @memcpy(out[out.len - fim.len ..], fim);
    return out;
}

// --- A dos outros ------------------------------------------------------------------

/// Uma vez por minuto por transmissão, enquanto a prévia aparece; meio minuto depois de
/// uma falha.
pub const renova_ms: i64 = 60_000;
pub const falhou_ms: i64 = 30_000;
/// Uma miniatura mais velha que isso não aparece mais (quem transmite manda outra a cada
/// 5 minutos; sem uma nova, a transmissão pode até ser outra).
pub const validade_ms: i64 = 6 * 60_000;
pub const max_itens = 8;

/// O endereço da imagem na resposta do GET (`{"url": "https://…"}`), do c_allocator.
pub fn lerUrl(gpa: std.mem.Allocator, body: []const u8) ?[]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{}) catch return null;
    const url = j.str(j.get(v, "url")) orelse return null;
    if (!std.mem.startsWith(u8, url, "https://") or url.len > 1024) return null;
    return gpa.dupe(u8, url) catch null;
}

pub const Estado = enum { nada, pedindo, falhou, pronta };

pub const Visto = struct {
    /// O endereço da imagem (null: ainda não há, ou velha demais).
    url: ?[]const u8 = null,
    estado: Estado = .nada,
    /// É hora de pedir (a tela está mostrando a prévia agora).
    pedir: bool = false,
};

/// Os endereços das miniaturas dos outros, por transmissão.
pub const Miniaturas = struct {
    itens: [max_itens]Item = @splat(.{}),

    pub const Item = struct {
        alvo: Alvo = .{ .channel = 0, .user = 0 },
        /// Do c_allocator.
        url: []u8 = &.{},
        pedida_ms: i64 = 0,
        chegou_ms: i64 = 0,
        pedindo: bool = false,
        falhou: bool = false,
        usado: bool = false,
    };

    fn acha(m: anytype, alvo: Alvo) ?@TypeOf(&m.itens[0]) {
        for (&m.itens) |*it| if (it.usado and std.meta.eql(it.alvo, alvo)) return it;
        return null;
    }

    /// O que a prévia de `alvo` mostra agora, e se é hora de pedir. Só lê.
    pub fn ver(m: *const Miniaturas, alvo: Alvo, now: i64) Visto {
        const it = acha(m, alvo) orelse return .{ .pedir = true };
        const nova = it.url.len > 0 and now - it.chegou_ms < validade_ms;
        const espera = if (it.falhou) falhou_ms else renova_ms;
        return .{
            .url = if (nova) it.url else null,
            .estado = if (nova) .pronta else if (it.pedindo) .pedindo else if (it.falhou) .falhou else .nada,
            .pedir = !it.pedindo and now - it.pedida_ms >= espera,
        };
    }

    /// O pedido vai sair. false: já tem um no caminho, ou saiu um há pouco (nada a fazer).
    pub fn pediu(m: *Miniaturas, alvo: Alvo, now: i64) bool {
        if (!m.ver(alvo, now).pedir) return false;
        const it = acha(m, alvo) orelse m.lugar(alvo);
        it.pedindo = true;
        it.pedida_ms = now;
        return true;
    }

    /// Um lugar para `alvo`: um vazio, ou o pedido há mais tempo (sem pedido no caminho).
    fn lugar(m: *Miniaturas, alvo: Alvo) *Item {
        var escolhido: *Item = &m.itens[0];
        for (&m.itens) |*it| {
            if (!it.usado) {
                escolhido = it;
                break;
            }
            if (!it.pedindo and (escolhido.pedindo or it.pedida_ms < escolhido.pedida_ms)) escolhido = it;
        }
        if (escolhido.url.len > 0) alloc.free(escolhido.url);
        escolhido.* = .{ .alvo = alvo, .usado = true };
        return escolhido;
    }

    /// A resposta: o endereço (do c_allocator, fica aqui) ou null (falhou; o endereço de
    /// antes continua até vencer).
    pub fn chegou(m: *Miniaturas, alvo: Alvo, url: ?[]u8, now: i64) void {
        const it = acha(m, alvo) orelse {
            if (url) |u| alloc.free(u);
            return;
        };
        it.pedindo = false;
        const u = url orelse {
            it.falhou = true;
            return;
        };
        it.falhou = false;
        if (it.url.len > 0) alloc.free(it.url);
        it.url = u;
        it.chegou_ms = now;
    }

    pub fn limpa(m: *Miniaturas) void {
        for (&m.itens) |*it| if (it.url.len > 0) alloc.free(it.url);
        m.* = .{};
    }
};

// --- Testes ------------------------------------------------------------------------

const t = std.testing;

test "miniatura: a agenda manda logo, depois a cada 5 minutos, e repete a falha três vezes" {
    var a: Agenda = .{};
    try t.expect(!a.devida(0));
    a.comeca(1000);
    try t.expect(!a.devida(1000));
    try t.expect(a.devida(1000 + primeira_ms));
    // Preta ainda: olha de novo em 1 s.
    a.semImagem(4000);
    try t.expect(!a.devida(4500));
    try t.expect(a.devida(5000));
    a.enviou(5000);
    try t.expect(!a.devida(5000 + intervalo_ms - 1));
    try t.expect(a.devida(5000 + intervalo_ms));
    // Falhou: um minuto, três vezes; a quarta falha espera a vez normal.
    var now: i64 = 5000 + intervalo_ms;
    for (0..max_repeticoes) |_| {
        a.falhou(now);
        try t.expect(!a.devida(now + repete_ms - 1));
        now += repete_ms;
        try t.expect(a.devida(now));
    }
    a.falhou(now);
    try t.expect(!a.devida(now + repete_ms));
    try t.expect(a.devida(now + intervalo_ms));
    a.para();
    try t.expect(!a.devida(now + 10 * intervalo_ms));
}

test "miniatura: preta, clara, e o corpo do POST com o data URL" {
    var px: [8 * 8 * 4]u8 = @splat(0);
    try t.expect(quasePreta(&px, 8, 8));
    // Um pixel claro entre 4 olhados já é mais que 0,5%.
    px[0] = 200;
    px[1] = 200;
    px[2] = 200;
    try t.expect(!quasePreta(&px, 8, 8));
    try t.expect(quasePreta(&px, 0, 8));
    const corpo = try corpoUpload(t.allocator, &.{ 0xFF, 0xD8, 0xFF, 0xD9 });
    defer t.allocator.free(corpo);
    try t.expectEqualStrings("{\"thumbnail\":\"data:image/jpeg;base64,/9j/2Q==\"}", corpo);
}

test "miniatura: o endereço da resposta, só https" {
    const u = lerUrl(t.allocator, "{\"url\":\"https://media.discordapp.net/streams/guild:1:2:3/abc.jpg?v=1\"}").?;
    defer t.allocator.free(u);
    try t.expectEqualStrings("https://media.discordapp.net/streams/guild:1:2:3/abc.jpg?v=1", u);
    try t.expect(lerUrl(t.allocator, "{\"url\":\"http://x/y.png\"}") == null);
    try t.expect(lerUrl(t.allocator, "{\"url\":null}") == null);
    try t.expect(lerUrl(t.allocator, "nada") == null);
}

test "miniatura: a dos outros só é pedida quando aparece, uma por vez, e renova por minuto" {
    var m: Miniaturas = .{};
    defer m.limpa();
    const a: Alvo = .{ .guild = 1, .channel = 2, .user = 3 };
    // Nunca pedida: pede.
    try t.expect(m.ver(a, 1000).pedir);
    try t.expect(m.pediu(a, 1000));
    // No caminho: a mesma prévia em dois lugares no mesmo quadro não pede duas vezes.
    try t.expect(!m.pediu(a, 1000));
    try t.expectEqual(Estado.pedindo, m.ver(a, 1001).estado);
    try t.expect(!m.ver(a, 1000 + 10 * renova_ms).pedir);
    // Falhou: meio minuto até pedir de novo.
    m.chegou(a, null, 2000);
    try t.expectEqual(Estado.falhou, m.ver(a, 2000).estado);
    try t.expect(!m.ver(a, 1000 + falhou_ms - 1).pedir);
    try t.expect(m.pediu(a, 1000 + falhou_ms));
    m.chegou(a, try alloc.dupe(u8, "https://cdn.discordapp.com/x.png"), 40_000);
    const v = m.ver(a, 40_000);
    try t.expectEqual(Estado.pronta, v.estado);
    try t.expectEqualStrings("https://cdn.discordapp.com/x.png", v.url.?);
    try t.expect(!v.pedir);
    // Um minuto depois do pedido, se ainda aparece, renova (a imagem velha fica enquanto isso).
    try t.expect(m.ver(a, 31_000 + renova_ms).pedir);
    // Velha demais: some.
    try t.expect(m.ver(a, 40_000 + validade_ms).url == null);
    // Resposta de quem não está na lista: o endereço é solto, nada muda.
    m.chegou(.{ .channel = 9, .user = 9 }, try alloc.dupe(u8, "https://cdn.discordapp.com/y.png"), 41_000);
    // Cheia: o pedido mais velho sai do lugar.
    for (0..max_itens) |i| try t.expect(m.pediu(.{ .channel = 50, .user = 100 + i }, 50_000 + @as(i64, @intCast(i))));
    try t.expect(m.ver(a, 50_000).url == null);
}
