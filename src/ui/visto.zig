//! "Visto por último" (core/visto.zig) do lado da interface: o mapa de quem o app viu
//! online e quando, só dos amigos e das pessoas de DM. Tudo na thread da interface: os
//! eventos passam por `antes` (app_historicos.zig) antes do Store, que ainda tem o status
//! de antes, e a tela pergunta `de`.
//!
//! Quando vale anotar:
//!   - uma presença que leva um amigo (ou alguém de DM) de online/ausente/não perturbe
//!     para offline: a hora de agora;
//!   - a conexão caiu, a conta saiu ou o app fechou com ele ainda online: a hora disso (o
//!     app viu online até ali).
//! O disco (ui/historicos_dados.zig, numa thread) lê o arquivo quando a conta é conhecida
//! e grava o mapa inteiro a cada meio minuto, só se mudou, e ao sair. Desligado nas
//! Configurações, nada é anotado, lido nem gravado, e o mapa sai da memória: os eventos
//! custam uma comparação. Na demonstração, só na memória.
const std = @import("std");
const vt = @import("../core/visto.zig");
const ev = @import("../core/event.zig");
const types = @import("../core/types.zig");
const Store = @import("../core/store.zig").Store;
const dados = @import("historicos_dados.zig");
const w = @import("widgets.zig");
const texto_ = @import("visto_texto.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

var on = false;
var mapa: vt.Mapa = .{};
/// A conta do mapa (0 = a demonstração; null = nenhuma ainda).
var conta: ?Id = null;
/// Só na memória (a demonstração, os prints).
var memoria = false;
/// O arquivo já foi lido e juntado (antes disso, gravar trocaria o que estava lá).
var pronto = false;
/// O pedido de leitura de agora (uma resposta de antes não vale).
var ger: u32 = 0;
var ultimo_ms: i64 = 0;
/// As pessoas das DMs (sem grupos), refeitas quando a lista de DMs muda de tamanho.
var dms: std.AutoHashMapUnmanaged(Id, void) = .empty;
var dms_n: usize = std.math.maxInt(usize);

pub fn ligado() bool {
    return on and conta != null;
}

/// Quando o app viu `uid` online pela última vez, se agora está offline (online, não há o
/// que dizer). null: desligado, nunca visto, ou online.
pub fn de(store: *const Store, uid: Id) ?i64 {
    if (!ligado() or uid == 0 or uid == store.me) return null;
    const u = store.user(uid) orelse return null;
    if (u.status != .offline) return null;
    return mapa.get(uid);
}

/// "Visto há 3 h", "Visto ontem às 22:10"… no fuso e no relógio de quem lê.
pub fn texto(buf: []u8, quando_s: i64, now_ms: i64) []const u8 {
    const agora_s = @divTrunc(now_ms, 1000);
    return texto_.texto(buf, quando_s, agora_s, w.utcOffset(quando_s), w.utcOffset(agora_s), w.hour12);
}

/// A dica: a data inteira e o que ela quer dizer.
pub fn dica(buf: []u8, quando_s: i64) []const u8 {
    var db: [160]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s}\n{s}", .{ w.fullDate(&db, quando_s), texto_.dica() }) catch texto_.dica();
}

/// Amigo ou alguém com DM aberta (não um grupo).
fn acompanha(store: *const Store, uid: Id) bool {
    if (uid == 0 or uid == store.me) return false;
    if (store.relationship(uid) == .friend) return true;
    const lista = store.channelsOf(0);
    if (lista.len != dms_n) {
        dms.clearRetainingCapacity();
        for (lista) |ch| if (store.channel(ch)) |cs| if (!cs.info.group and cs.info.recipient != 0) dms.put(alloc, cs.info.recipient, {}) catch {};
        dms_n = lista.len;
    }
    return dms.contains(uid);
}

/// Antes do Store (que ainda tem o status de antes de cada um). `relogio`: a hora em ms,
/// pedida só quando há o que anotar (o READY_SUPPLEMENTAL traz milhares de presenças).
pub fn antes(store: *const Store, e: ev.Event, relogio: *const fn () i64) void {
    if (!on) return;
    // A conta mudou e o laço ainda não viu (o READY chega no mesmo quadro).
    if (!mesma(dados.contaAtual(), conta)) adotar(dados.contaAtual(), @divTrunc(relogio(), 1000));
    if (conta == null) return;
    switch (e) {
        .presence_update => |p| {
            if (p.status != .offline) return;
            const u = store.user(p.user) orelse return;
            if (u.status == .offline or !acompanha(store, p.user)) return;
            mapa.anotar(alloc, p.user, @divTrunc(relogio(), 1000));
        },
        // A conexão caiu (uma vez por queda): quem estava online foi visto até agora.
        .status => |st| if (st != .ready and store.connection == .ready) carimbar(store, @divTrunc(relogio(), 1000)),
        // Outra lista de DMs (o READY, uma DM nova): a próxima pergunta refaz o conjunto.
        .ready, .channel_upsert => dms_n = std.math.maxInt(usize),
        else => {},
    }
}

/// Quem está online agora foi visto agora (a conexão vai cair, a conta sai, o app fecha).
fn carimbar(store: *const Store, agora_s: i64) void {
    var it = store.relationships.iterator();
    while (it.next()) |kv| if (kv.value_ptr.* == .friend) online(store, kv.key_ptr.*, agora_s);
    for (store.channelsOf(0)) |ch| if (store.channel(ch)) |cs| if (!cs.info.group) online(store, cs.info.recipient, agora_s);
}

fn online(store: *const Store, uid: Id, agora_s: i64) void {
    if (uid == 0 or uid == store.me) return;
    const u = store.user(uid) orelse return;
    if (u.status != .offline) mapa.anotar(alloc, uid, agora_s);
}

/// A cada volta do laço: a configuração vale, a conta é a dos históricos, a leitura que
/// chegou entra e, passado meio minuto com algo novo, grava. Desligado, uma comparação.
pub fn sync(store: *const Store, liga: bool, now_ms: i64) void {
    if (!liga and !on) return;
    const agora_s = @divTrunc(now_ms, 1000);
    if (!liga) return desligar(store, agora_s);
    on = true;
    receber(agora_s);
    const atual = dados.contaAtual();
    if (!mesma(atual, conta)) adotar(atual, agora_s);
    if (conta == null) return;
    if (ultimo_ms == 0) ultimo_ms = now_ms;
    if (now_ms - ultimo_ms < dados.intervalo_ms) return;
    ultimo_ms = now_ms;
    if (mapa.sujo) gravar(store, agora_s, false);
}

fn mesma(a: ?Id, b: ?Id) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.? == b.?;
}

/// A conta dos históricos mudou: o mapa da de antes vai para a pasta dela (o Store já pode
/// ser da nova, então sem podar por amizade), e o da nova vem do disco.
fn adotar(nova: ?Id, agora_s: i64) void {
    if (conta != null and mapa.sujo) gravar(null, agora_s, true);
    mapa.limpar();
    dms_n = std.math.maxInt(usize);
    conta = nova;
    ger +%= 1;
    pronto = false;
    const id = nova orelse return;
    memoria = dados.soMemoria();
    if (memoria) {
        pronto = true;
        return;
    }
    dados.pedirVisto(id, ger);
}

fn receber(agora_s: i64) void {
    var v = dados.tomarVisto() orelse return;
    defer v.deinit();
    if (v.ger != ger or conta == null) return;
    _ = mapa.juntar(alloc, v.bytes, agora_s);
    pronto = true;
}

/// O mapa inteiro para o disco. Com o Store (pronto), quem não é mais amigo nem de DM sai
/// antes; sem ele, só o velho demais. `final`: mesmo sem ter lido o arquivo (o app fecha
/// antes da leitura), junta com ele lá na thread.
fn gravar(store: ?*const Store, agora_s: i64, final: bool) void {
    const id = conta orelse return;
    if (!pronto and !final) return;
    if (store) |s| {
        if (s.ready) _ = mapa.podar(agora_s, s, acompanha) else _ = mapa.podar(agora_s, {}, todos);
    } else _ = mapa.podar(agora_s, {}, todos);
    mapa.sujo = false;
    if (memoria) return;
    const bytes = mapa.serializar(alloc) catch return;
    dados.gravarVisto(id, bytes, !pronto, agora_s);
}

fn todos(_: void, _: Id) bool {
    return true;
}

fn desligar(store: *const Store, agora_s: i64) void {
    // O que foi visto com ele ligado vai para o disco, e mais nada.
    if (conta != null and mapa.sujo) gravar(store, agora_s, true);
    mapa.deinit(alloc);
    dms.deinit(alloc);
    dms = .empty;
    dms_n = std.math.maxInt(usize);
    conta = null;
    pronto = false;
    on = false;
    ger +%= 1;
}

/// A sessão acabou (troca de conta, saída para o login): quem estava online foi visto
/// até agora, e o mapa vai para a pasta da conta que sai.
pub fn sair(store: *const Store, now_ms: i64) void {
    if (!ligado()) return;
    const agora_s = @divTrunc(now_ms, 1000);
    if (store.connection == .ready) carimbar(store, agora_s);
    if (mapa.sujo) gravar(store, agora_s, true);
    mapa.limpar();
    conta = null;
    pronto = false;
    ger +%= 1;
}

/// O app vai fechar (antes de a thread dos históricos parar). `keep` false (apagando
/// todos os dados): nada é gravado.
pub fn encerrar(store: *const Store, keep: bool, now_ms: i64) void {
    if (keep and ligado()) {
        const agora_s = @divTrunc(now_ms, 1000);
        receber(agora_s);
        if (store.connection == .ready) carimbar(store, agora_s);
        if (mapa.sujo) gravar(store, agora_s, true);
    }
    mapa.deinit(alloc);
    dms.deinit(alloc);
    dms = .empty;
    conta = null;
    on = false;
}

/// "Apagar histórico" (Configurações → Privacidade): o mapa esvazia e o arquivo sai.
pub fn apagar() void {
    mapa.limpar();
    // Uma leitura ainda a caminho traria de volta o que foi apagado.
    ger +%= 1;
    pronto = true;
    const id = conta orelse return;
    if (!memoria) dados.apagarVisto(id);
}

/// Quanto ocupa (a página das Configurações): o arquivo, ou o que ele teria na memória.
pub fn tamanho() u64 {
    if (!memoria) return dados.tamanhos().visto;
    const n = if (on) mapa.count() else 0;
    return if (n == 0) 0 else vt.magic.len + n * (@import("../core/historico_formato.zig").cab_registro + vt.tam_registro);
}
