//! Os históricos no disco (core/historico_perfis.zig, core/historico_calls.zig): a pasta de
//! cada conta, a fila de gravação e as leituras, tudo numa thread de prioridade baixa.
//!
//! Onde: junto das mensagens salvas e dos lembretes, na pasta das configurações
//! ($XDG_CONFIG_HOME/larpercord/historico/<conta>/, ou %APPDATA%\larpercord\historico\…),
//! fora do cache: "Apagar cache" não leva o histórico. Cada arquivo é só do dono (600).
//!   perfis.lph          os nomes e fotos (um arquivo por conta, só cresce no fim)
//!   calls-AAAA-MM.lch   as calls de um mês (os de mais de 90 dias saem; teto de 8 MB)
//!   visto.lpv           o "Visto por último" de cada amigo (core/visto.zig; regravado
//!                       inteiro, é pequeno; quem guarda o mapa é ui/visto.zig)
//!
//! A interface nunca espera o disco: grava a cada meio minuto (e ao sair, e quando junta
//! muito), lê quando um perfil ou o histórico de um canal abre, e a resposta chega num
//! quadro seguinte. Desligado nas Configurações, nada aqui toca em arquivo. Na
//! demonstração (e nos prints), tudo fica na memória: nada vai para o disco.
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");
const fsutil = @import("../platform/fsutil.zig");
const platform = @import("../platform/window.zig");
const formato = @import("../core/historico_formato.zig");
const hp = @import("../core/historico_perfis.zig");
const hc = @import("../core/historico_calls.zig");
const vt = @import("../core/visto.zig");
const obs = @import("../net/historico_obs.zig");
const Id = @import("../core/types.zig").Id;

const alloc = std.heap.c_allocator;

/// De quanto em quanto tempo o que juntou vai para o disco.
pub const intervalo_ms: i64 = 30_000;
const juntou_perfis = 256 << 10;
const juntou_calls = 64 << 10;
/// Na demonstração (só na memória), até isto de cada.
const max_memoria = 1 << 20;

const nome_perfis = "perfis.lph";
const nome_visto = "visto.lpv";

var wake_type: u32 = 0;
var root_buf: [448]u8 = undefined;
var root_len: usize = 0;
/// Prints (--shot): nada vai para o disco, nem com conta de verdade.
pub var off = false;

// --- O que só a thread da interface mexe ------------------------------------------------

var conta: ?Id = null;
/// Só na memória (a demonstração, os prints).
var memoria = false;
var perfis_on = false;
var calls_on = false;
var geracao: u32 = 0;
var seq: u32 = 0;

/// Quem está numa call agora (app_historicos.zig anota; a tela mostra os de agora).
pub var abertas: hc.Abertas = .{};
var calls_pend: std.ArrayList(u8) = .empty;
var calls_mes: hc.Mes = .{ .ano = 0, .mes = 0 };
var ultimo_ms: i64 = 0;
var mem_perfis: std.ArrayList(u8) = .empty;
var mem_calls: std.ArrayList(u8) = .empty;

// --- O que as duas threads dividem (com a trava) ----------------------------------------

var mutex: ?*c.SDL_Mutex = null;
var cond: ?*c.SDL_Condition = null;
var thread: ?*c.SDL_Thread = null;
var fila: std.ArrayList(Job) = .empty;
var parar = false;
var res_perfil: ?Perfil = null;
var res_busca: ?Busca = null;
var res_calls: ?Calls = null;
var res_visto: ?Visto = null;
var bytes_perfis: std.atomic.Value(u64) = .init(0);
var bytes_calls: std.atomic.Value(u64) = .init(0);
var bytes_visto: std.atomic.Value(u64) = .init(0);
var cheio: std.atomic.Value(bool) = .init(false);

// --- Só da thread que grava -------------------------------------------------------------

/// Arquivos já conferidos nesta sessão (o fim cortado sai antes do primeiro registro novo).
var conferidos: [16]u64 = @splat(0);

const Arq = enum { perfis, calls };

const Job = union(enum) {
    carregar: struct { conta: Id, geracao: u32, perfis: bool, calls: bool, agora_s: i64 },
    anexar: struct { conta: Id, arq: Arq, mes: hc.Mes, bytes: []u8, agora_s: i64 },
    ler_perfil: struct { conta: Id, user: Id, req: u32 },
    buscar: struct { conta: Id, texto: []u8, req: u32 },
    ler_calls: struct { conta: Id, canal: Id, req: u32, agora_s: i64 },
    apagar: struct { conta: Id, perfis: bool, calls: bool },
    remover: Id,
    medir: Id,
    visto_ler: struct { conta: Id, ger: u32 },
    visto_gravar: struct { conta: Id, bytes: []u8, juntar: bool, agora_s: i64 },
    visto_apagar: Id,

    fn deinit(j: Job) void {
        switch (j) {
            .anexar => |x| alloc.free(x.bytes),
            .visto_gravar => |x| alloc.free(x.bytes),
            .buscar => |x| alloc.free(x.texto),
            else => {},
        }
    }
};

/// Os nomes e fotos antigos de alguém (o pedido `req`). Os textos estão em `arena`.
pub const Perfil = struct {
    req: u32,
    user: Id,
    arena: std.heap.ArenaAllocator,
    antigos: []hp.Antigo = &.{},

    pub fn deinit(p: *Perfil) void {
        p.arena.deinit();
    }
};

pub const Busca = struct {
    req: u32,
    arena: std.heap.ArenaAllocator,
    achados: []hp.Achado = &.{},

    pub fn deinit(b: *Busca) void {
        b.arena.deinit();
    }
};

pub const Calls = struct {
    req: u32,
    canal: Id,
    arena: std.heap.ArenaAllocator,
    sessoes: []hc.Sessao = &.{},

    pub fn deinit(x: *Calls) void {
        x.arena.deinit();
    }
};

/// O arquivo do "Visto por último" lido (o pedaço bom; vazio = não tinha ou era de outra
/// coisa). `ger`: o pedido de ui/visto.zig que ele responde.
pub const Visto = struct {
    ger: u32,
    bytes: []u8 = &.{},

    pub fn deinit(v: *Visto) void {
        if (v.bytes.len > 0) alloc.free(v.bytes);
        v.bytes = &.{};
    }
};

// --- Começo, conta e configurações ------------------------------------------------------

/// `qa`: tudo em qa-out/historico (o QA nunca mexe na pasta de verdade).
pub fn init(wake: u32, qa: bool) void {
    wake_type = wake;
    obs.init();
    if (mutex == null) mutex = c.SDL_CreateMutex();
    if (cond == null) cond = c.SDL_CreateCondition();
    if (sys.web) return;
    var pb: [448]u8 = undefined;
    const r: []const u8 = if (qa) "qa-out/historico" else fsutil.configPath(&pb, "historico") orelse "";
    const n = @min(r.len, root_buf.len);
    @memcpy(root_buf[0..n], r[0..n]);
    root_len = n;
}

fn noDisco() bool {
    return !memoria and !off and root_len > 0 and !sys.web;
}

/// A conta de agora (0 = a demonstração; null = nenhuma).
pub fn contaAtual() ?Id {
    return conta;
}

pub fn ligadoPerfis() bool {
    return perfis_on and conta != null;
}

pub fn ligadoCalls() bool {
    return calls_on and conta != null;
}

/// A conta da sessão (`demo`: a demonstração, só na memória). A de antes já teve o que
/// juntou recolhido (`fechar`). Começa a ler o "último visto" do disco.
pub fn setAccount(id: Id, demo: bool, now_ms: i64) void {
    if (conta) |cur| if (cur == id and memoria == (demo or off)) return;
    fechar(now_ms);
    // O que estava só na memória era da conta de antes.
    mem_perfis.clearRetainingCapacity();
    mem_calls.clearRetainingCapacity();
    conta = id;
    memoria = demo or off;
    cheio.store(false, .release);
    comecar(now_ms);
}

/// Sem conta (a aberta está sendo removida): grava o que tinha e para de mexer. Quem
/// estava numa call não é anotado (a conta vai embora junto).
pub fn detach() void {
    fechar(0);
    abertas.por_pessoa.clearRetainingCapacity();
    conta = null;
    // O que a rede mandar daqui em diante é da próxima conta: espera o "último visto" dela.
    geracao +%= 1;
    if (perfis_on) obs.recomecar(geracao, true);
}

/// Liga e desliga pelas Configurações (a cada volta do laço; parado, só compara).
pub fn aplicar(perfis: bool, calls: bool, now_ms: i64) void {
    if (perfis == perfis_on and calls == calls_on) return;
    // Desligando: o que já foi visto com ele ligado vai para o disco, e mais nada.
    if (!perfis and perfis_on) {
        gravarPerfis();
        obs.ligar(false);
    }
    if (!calls and calls_on) {
        gravarCalls();
        abertas.por_pessoa.clearRetainingCapacity();
    }
    const liga_perfis = perfis and !perfis_on;
    const liga_calls = calls and !calls_on;
    perfis_on = perfis;
    calls_on = calls;
    if (conta == null) return;
    if (liga_perfis or liga_calls) carregar(liga_perfis, liga_calls, now_ms);
}

fn comecar(now_ms: i64) void {
    if (conta == null) return;
    carregar(perfis_on, calls_on, now_ms);
}

/// Pede o "último visto" (e confere os arquivos de calls). Na memória, já vale vazio.
fn carregar(perfis: bool, calls: bool, now_ms: i64) void {
    const id = conta orelse return;
    // Os dois desligados: nenhum arquivo é tocado.
    if (!perfis and !calls) return;
    geracao +%= 1;
    if (perfis) {
        obs.ligar(true);
        // O que esperava desde a troca de conta já é desta (o READY dela).
        obs.recomecar(geracao, false);
    }
    if (memoria) {
        if (perfis) {
            var vazio = hp.Ultimos.init(alloc, obs.grupos) catch return;
            defer vazio.deinit(alloc);
            if (mem_perfis.items.len > 0) hp.carregar(&vazio, mem_perfis.items);
            obs.carregar(geracao, &vazio);
        }
        return;
    }
    if (!noDisco()) return;
    mandar(.{ .carregar = .{ .conta = id, .geracao = geracao, .perfis = perfis, .calls = calls, .agora_s = @divTrunc(now_ms, 1000) } });
}

/// Recolhe e grava tudo da conta atual (trocando de conta, saindo).
fn fechar(now_ms: i64) void {
    _ = now_ms;
    if (conta == null) return;
    gravarPerfis();
    gravarCalls();
}

// --- Gravar ----------------------------------------------------------------------------

/// Uma sessão de call que fechou (app_historicos.zig já pôs o nome e a foto).
pub fn anotarCall(s: *const hc.Sessao) void {
    if (!ligadoCalls() or cheio.load(.acquire)) return;
    const m = hc.Mes.de(s.saiu_s);
    // Virou o mês: o que juntou vai para o arquivo do mês dele antes.
    if (calls_pend.items.len > 0 and !m.eql(calls_mes)) gravarCalls();
    calls_mes = m;
    var buf: [600]u8 = undefined;
    const cont = s.escrever(&buf) orelse return;
    if (calls_pend.items.len > max_memoria) return;
    formato.registro(&calls_pend, alloc, cont) catch {};
}

/// A cada volta do laço: passou o intervalo (ou juntou muito), grava.
pub fn tick(now_ms: i64) void {
    if (conta == null) return;
    if (ultimo_ms == 0) ultimo_ms = now_ms;
    const muito = obs.esperando() > juntou_perfis or calls_pend.items.len > juntou_calls;
    if (!muito and now_ms - ultimo_ms < intervalo_ms) return;
    ultimo_ms = now_ms;
    gravarPerfis();
    gravarCalls();
}

/// Grava agora o que juntou (sem esperar o intervalo).
pub fn gravar() void {
    gravarPerfis();
    gravarCalls();
}

fn gravarPerfis() void {
    var b: std.ArrayList(u8) = .empty;
    obs.tomar(&b);
    if (b.items.len == 0) return b.deinit(alloc);
    const id = conta orelse return b.deinit(alloc);
    if (memoria) {
        defer b.deinit(alloc);
        if (mem_perfis.items.len == 0) mem_perfis.appendSlice(alloc, hp.magic) catch return;
        if (mem_perfis.items.len + b.items.len > max_memoria) return;
        mem_perfis.appendSlice(alloc, b.items) catch {};
        return;
    }
    if (!noDisco()) return b.deinit(alloc);
    const bytes = b.toOwnedSlice(alloc) catch return b.deinit(alloc);
    mandar(.{ .anexar = .{ .conta = id, .arq = .perfis, .mes = .{ .ano = 0, .mes = 0 }, .bytes = bytes, .agora_s = 0 } });
}

fn gravarCalls() void {
    if (calls_pend.items.len == 0) return;
    const id = conta orelse return calls_pend.clearRetainingCapacity();
    if (memoria) {
        defer calls_pend.clearRetainingCapacity();
        if (mem_calls.items.len == 0) mem_calls.appendSlice(alloc, hc.magic) catch return;
        if (mem_calls.items.len + calls_pend.items.len > max_memoria) return;
        mem_calls.appendSlice(alloc, calls_pend.items) catch {};
        return;
    }
    if (!noDisco()) return calls_pend.clearRetainingCapacity();
    const bytes = calls_pend.toOwnedSlice(alloc) catch return calls_pend.clearRetainingCapacity();
    mandar(.{ .anexar = .{ .conta = id, .arq = .calls, .mes = calls_mes, .bytes = bytes, .agora_s = agoraS() } });
}

fn agoraS() i64 {
    var t: c.SDL_Time = 0;
    _ = c.SDL_GetCurrentTime(&t);
    return @divTrunc(t, 1_000_000_000);
}

// --- Ler (a tela pede, a resposta chega depois) ----------------------------------------

fn proximoReq() u32 {
    seq +%= 1;
    if (seq == 0) seq = 1;
    return seq;
}

/// Os nomes antigos de `user`. 0 = desligado (nada a pedir).
pub fn pedirPerfil(user: Id) u32 {
    if (!ligadoPerfis()) return 0;
    gravarPerfis();
    const req = proximoReq();
    if (memoria) {
        var p: Perfil = .{ .req = req, .user = user, .arena = .init(alloc) };
        p.antigos = montarPerfil(p.arena.allocator(), mem_perfis.items, user) catch &.{};
        entregar(.{ .perfil = p });
        return req;
    }
    if (!noDisco()) return 0;
    mandar(.{ .ler_perfil = .{ .conta = conta.?, .user = user, .req = req } });
    return req;
}

/// Quem já se chamou `texto`.
pub fn pedirBusca(texto: []const u8) u32 {
    if (!ligadoPerfis()) return 0;
    gravarPerfis();
    const req = proximoReq();
    if (memoria) {
        var b: Busca = .{ .req = req, .arena = .init(alloc) };
        b.achados = buscarEm(b.arena.allocator(), mem_perfis.items, texto) catch &.{};
        entregar(.{ .busca = b });
        return req;
    }
    if (!noDisco()) return 0;
    const t = alloc.dupe(u8, texto) catch return 0;
    mandar(.{ .buscar = .{ .conta = conta.?, .texto = t, .req = req } });
    return req;
}

/// As calls de um canal (o que já fechou; as abertas a tela tira de `abertas`).
pub fn pedirCalls(canal: Id, now_ms: i64) u32 {
    if (!ligadoCalls()) return 0;
    gravarCalls();
    const req = proximoReq();
    if (memoria) {
        var x: Calls = .{ .req = req, .canal = canal, .arena = .init(alloc) };
        var l: std.ArrayList(hc.Sessao) = .empty;
        hc.lerCanal(x.arena.allocator(), mem_calls.items, canal, &l) catch {};
        x.sessoes = l.items;
        entregar(.{ .calls = x });
        return req;
    }
    if (!noDisco()) return 0;
    mandar(.{ .ler_calls = .{ .conta = conta.?, .canal = canal, .req = req, .agora_s = @divTrunc(now_ms, 1000) } });
    return req;
}

pub fn tomarPerfil() ?Perfil {
    return tomar(Perfil, &res_perfil);
}

pub fn tomarBusca() ?Busca {
    return tomar(Busca, &res_busca);
}

pub fn tomarCalls() ?Calls {
    return tomar(Calls, &res_calls);
}

pub fn tomarVisto() ?Visto {
    return tomar(Visto, &res_visto);
}

// --- O "Visto por último" (o mapa mora em ui/visto.zig) --------------------------------

/// Só na memória (a demonstração, os prints, a web): nada do "Visto por último" vai para
/// o disco nem vem dele.
pub fn soMemoria() bool {
    return !noDisco();
}

/// Pede o arquivo da conta `id`; a resposta chega em `tomarVisto` com o mesmo `ger`.
pub fn pedirVisto(id: Id, ger: u32) void {
    if (!noDiscoSemConta()) return;
    mandar(.{ .visto_ler = .{ .conta = id, .ger = ger } });
}

/// Grava o mapa inteiro (`bytes`, que passa a ser daqui). `juntar`: o arquivo ainda não
/// tinha sido lido (o app fechou antes): junta com o que estava lá em vez de trocar.
pub fn gravarVisto(id: Id, bytes: []u8, juntar: bool, agora_s: i64) void {
    if (!noDiscoSemConta()) return alloc.free(bytes);
    mandar(.{ .visto_gravar = .{ .conta = id, .bytes = bytes, .juntar = juntar, .agora_s = agora_s } });
}

/// "Apagar histórico": o arquivo sai.
pub fn apagarVisto(id: Id) void {
    if (!noDiscoSemConta()) return;
    mandar(.{ .visto_apagar = id });
}

fn tomar(comptime T: type, slot: *?T) ?T {
    if (mutex == null) return null;
    c.SDL_LockMutex(mutex);
    defer c.SDL_UnlockMutex(mutex);
    const r = slot.*;
    slot.* = null;
    return r;
}

const Res = union(enum) { perfil: Perfil, busca: Busca, calls: Calls, visto: Visto };

fn entregar(r: Res) void {
    c.SDL_LockMutex(mutex);
    switch (r) {
        .perfil => |x| {
            if (res_perfil) |*o| o.deinit();
            res_perfil = x;
        },
        .busca => |x| {
            if (res_busca) |*o| o.deinit();
            res_busca = x;
        },
        .calls => |x| {
            if (res_calls) |*o| o.deinit();
            res_calls = x;
        },
        .visto => |x| {
            if (res_visto) |*o| o.deinit();
            res_visto = x;
        },
    }
    c.SDL_UnlockMutex(mutex);
    if (wake_type != 0) platform.Window.wake(wake_type, .tick);
}

/// Os textos copiados para `a` (o arquivo lido é solto depois).
fn montarPerfil(a: std.mem.Allocator, bytes: []const u8, user: Id) ![]hp.Antigo {
    const l = try hp.montar(a, bytes, user);
    for (l) |*x| x.valor = try a.dupe(u8, x.valor);
    return l;
}

fn buscarEm(a: std.mem.Allocator, bytes: []const u8, texto: []const u8) ![]hp.Achado {
    const l = try hp.buscar(a, bytes, texto);
    for (l) |*x| x.valor = try a.dupe(u8, x.valor);
    return l;
}

// --- Apagar ----------------------------------------------------------------------------

/// "Apagar histórico" (Configurações → Privacidade). O "último visto" volta vazio: quem
/// aparecer de novo começa do zero.
pub fn apagar(perfis: bool, calls: bool, now_ms: i64) void {
    const id = conta orelse return;
    if (perfis) {
        var b: std.ArrayList(u8) = .empty;
        obs.tomar(&b);
        b.deinit(alloc);
        mem_perfis.clearAndFree(alloc);
    }
    if (calls) {
        calls_pend.clearRetainingCapacity();
        mem_calls.clearAndFree(alloc);
        cheio.store(false, .release);
    }
    if (!memoria and noDisco()) mandar(.{ .apagar = .{ .conta = id, .perfis = perfis, .calls = calls } });
    if (perfis and perfis_on) carregar(true, false, now_ms);
}

/// A conta foi removida do app: o histórico dela vai junto.
pub fn removerConta(id: Id) void {
    if (id == 0 or !noDiscoSemConta()) return;
    mandar(.{ .remover = id });
}

fn noDiscoSemConta() bool {
    return !off and root_len > 0 and !sys.web;
}

var medido_ms: i64 = 0;

/// A página das Configurações com os botões de apagar está aberta: confere quanto cada
/// um ocupa (de vez em quando; só o tamanho dos arquivos, mesmo com tudo desligado).
pub fn pedirTamanhos(now_ms: i64) void {
    const id = conta orelse return;
    if (memoria or !noDisco() or now_ms - medido_ms < 5000) return;
    medido_ms = now_ms;
    mandar(.{ .medir = id });
}

/// Quanto cada um ocupa no disco (atualizado depois de cada gravação).
pub fn tamanhos() struct { perfis: u64, calls: u64, visto: u64 } {
    if (memoria) return .{ .perfis = mem_perfis.items.len, .calls = mem_calls.items.len, .visto = 0 };
    return .{ .perfis = bytes_perfis.load(.acquire), .calls = bytes_calls.load(.acquire), .visto = bytes_visto.load(.acquire) };
}

/// O mês de agora chegou ao teto: as calls não são mais anotadas até o mês virar.
pub fn callsCheio() bool {
    return cheio.load(.acquire);
}

/// Ao fechar o app (a rede já parou; app_historicos.zig já fechou as sessões abertas):
/// grava o que juntou e espera a thread terminar. `keep` false (apagando todos os dados):
/// nada é gravado.
pub fn encerrar(keep: bool, now_ms: i64) void {
    if (keep) fechar(now_ms) else {
        calls_pend.clearRetainingCapacity();
        if (mutex != null) {
            c.SDL_LockMutex(mutex);
            for (fila.items) |j| j.deinit();
            fila.clearRetainingCapacity();
            c.SDL_UnlockMutex(mutex);
        }
    }
    if (mutex != null) {
        c.SDL_LockMutex(mutex);
        parar = true;
        c.SDL_BroadcastCondition(cond);
        c.SDL_UnlockMutex(mutex);
    }
    if (thread) |t| c.SDL_WaitThread(t, null);
    thread = null;
    // A thread parou: o que sobrou sai da memória.
    inline for (.{ &res_perfil, &res_busca, &res_calls, &res_visto }) |slot| if (slot.*) |*r| {
        r.deinit();
        slot.* = null;
    };
    fila.deinit(alloc);
    calls_pend.deinit(alloc);
    mem_perfis.deinit(alloc);
    mem_calls.deinit(alloc);
    abertas.deinit(alloc);
    obs.deinit();
    if (cond) |x| c.SDL_DestroyCondition(x);
    if (mutex) |x| c.SDL_DestroyMutex(x);
    cond = null;
    mutex = null;
    conta = null;
}

// --- A thread -------------------------------------------------------------------------

fn mandar(job: Job) void {
    if (mutex == null or cond == null) return job.deinit();
    c.SDL_LockMutex(mutex);
    if (parar) {
        c.SDL_UnlockMutex(mutex);
        return job.deinit();
    }
    fila.append(alloc, job) catch {
        c.SDL_UnlockMutex(mutex);
        return job.deinit();
    };
    c.SDL_SignalCondition(cond);
    c.SDL_UnlockMutex(mutex);
    if (thread == null) {
        thread = c.SDL_CreateThread(trabalhar, "historicos", null);
        // Sem thread: faz aqui mesmo (raro; melhor que perder).
        if (thread == null) while (pegar(false)) |j| fazer(j);
    }
}

/// O próximo trabalho (`esperar`: dorme até ter um, ou até mandarem parar).
fn pegar(esperar: bool) ?Job {
    c.SDL_LockMutex(mutex);
    defer c.SDL_UnlockMutex(mutex);
    while (esperar and fila.items.len == 0 and !parar) c.SDL_WaitCondition(cond, mutex);
    if (fila.items.len == 0) return null;
    return fila.orderedRemove(0);
}

fn trabalhar(_: ?*anyopaque) callconv(.c) c_int {
    // Nunca disputa a CPU com a interface.
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    while (pegar(true)) |j| fazer(j);
    return 0;
}

fn caminho(buf: []u8, id: Id, nome: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/{d}/{s}", .{ root_buf[0..root_len], id, nome }, 0) catch null;
}

fn pasta(buf: []u8, id: Id) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/{d}", .{ root_buf[0..root_len], id }, 0) catch null;
}

const Lido = struct {
    ptr: ?*anyopaque = null,
    bytes: []const u8 = "",

    fn de(path: [:0]const u8) Lido {
        var size: usize = 0;
        const p = c.SDL_LoadFile(path.ptr, &size) orelse return .{};
        return .{ .ptr = p, .bytes = @as([*]const u8, @ptrCast(p))[0..size] };
    }

    fn deinit(l: Lido) void {
        if (l.ptr) |p| c.SDL_free(p);
    }
};

fn fazer(job: Job) void {
    defer job.deinit();
    switch (job) {
        .carregar => |x| {
            if (x.perfis) carregarPerfis(x.conta, x.geracao);
            if (x.calls) podar(x.conta, x.agora_s);
            medir(x.conta);
        },
        .anexar => |x| anexar(x.conta, x.arq, x.mes, x.bytes, x.agora_s),
        .ler_perfil => |x| {
            var pb: [600]u8 = undefined;
            var p: Perfil = .{ .req = x.req, .user = x.user, .arena = .init(alloc) };
            if (caminho(&pb, x.conta, nome_perfis)) |path| {
                const l = Lido.de(path);
                defer l.deinit();
                p.antigos = montarPerfil(p.arena.allocator(), l.bytes, x.user) catch &.{};
            }
            entregar(.{ .perfil = p });
        },
        .buscar => |x| {
            var pb: [600]u8 = undefined;
            var b: Busca = .{ .req = x.req, .arena = .init(alloc) };
            if (caminho(&pb, x.conta, nome_perfis)) |path| {
                const l = Lido.de(path);
                defer l.deinit();
                b.achados = buscarEm(b.arena.allocator(), l.bytes, x.texto) catch &.{};
            }
            entregar(.{ .busca = b });
        },
        .ler_calls => |x| {
            var r: Calls = .{ .req = x.req, .canal = x.canal, .arena = .init(alloc) };
            r.sessoes = lerCalls(r.arena.allocator(), x.conta, x.canal, x.agora_s) catch &.{};
            entregar(.{ .calls = r });
        },
        .apagar => |x| {
            var pb: [600]u8 = undefined;
            if (x.perfis) if (caminho(&pb, x.conta, nome_perfis)) |path| {
                _ = c.unlink(path.ptr);
            };
            if (x.calls) {
                var lista: [64]hc.Arquivo = undefined;
                for (mesesNoDisco(x.conta, &lista)) |a| apagarMes(x.conta, a.mes);
            }
            @memset(&conferidos, 0);
            medir(x.conta);
        },
        .medir => |id| medir(id),
        .visto_ler => |x| {
            var v: Visto = .{ .ger = x.ger };
            var pb: [600]u8 = undefined;
            if (caminho(&pb, x.conta, nome_visto)) |path| {
                const l = Lido.de(path);
                defer l.deinit();
                const bom = formato.pedacoBom(l.bytes, vt.magic);
                // Um arquivo que nem é nosso sai do caminho (.bad): a próxima gravação
                // começa um novo.
                if (l.bytes.len > 0 and bom == 0) fsutil.keepBroken(path);
                if (bom > 0) v.bytes = alloc.dupe(u8, l.bytes[0..bom]) catch &.{};
            }
            entregar(.{ .visto = v });
        },
        .visto_gravar => |x| {
            gravarVistoAqui(x.conta, x.bytes, x.juntar, x.agora_s);
            medir(x.conta);
        },
        .visto_apagar => |id| {
            var pb: [600]u8 = undefined;
            if (caminho(&pb, id, nome_visto)) |path| _ = c.unlink(path.ptr);
            medir(id);
        },
        .remover => |id| {
            var pb: [600]u8 = undefined;
            if (caminho(&pb, id, nome_perfis)) |path| _ = c.unlink(path.ptr);
            if (caminho(&pb, id, nome_visto)) |path| _ = c.unlink(path.ptr);
            var lista: [64]hc.Arquivo = undefined;
            for (mesesNoDisco(id, &lista)) |a| apagarMes(id, a.mes);
            if (pasta(&pb, id)) |p| _ = c.rmdir(p.ptr);
        },
    }
}

/// Confere o arquivo (o fim cortado sai; um arquivo que nem é nosso vira .bad), junta os
/// repetidos se cresceu demais e monta o "último visto" para a rede.
fn carregarPerfis(id: Id, ger: u32) void {
    var pb: [600]u8 = undefined;
    const path = caminho(&pb, id, nome_perfis) orelse return;
    var mapa = hp.Ultimos.init(alloc, obs.grupos) catch return;
    defer mapa.deinit(alloc);
    const l = Lido.de(path);
    defer l.deinit();
    var bytes = l.bytes;
    var compacto: ?[]u8 = null;
    defer if (compacto) |x| alloc.free(x);
    if (bytes.len > 0) {
        const bom = formato.pedacoBom(bytes, hp.magic);
        if (bom == 0) {
            fsutil.keepBroken(path);
            bytes = "";
        } else {
            bytes = bytes[0..bom];
            if (bytes.len > hp.compactar_acima) compacto = hp.compactar(alloc, bytes, hp.max_bytes) catch null;
            if (compacto) |x| bytes = x;
            if (compacto != null or bom < l.bytes.len) _ = fsutil.writePrivate(path, bytes);
        }
    }
    marcarConferido(path);
    hp.carregar(&mapa, bytes);
    obs.carregar(ger, &mapa);
}

fn hashCaminho(path: []const u8) u64 {
    return std.hash.Wyhash.hash(0, path) | 1;
}

fn marcarConferido(path: []const u8) void {
    const h = hashCaminho(path);
    for (&conferidos) |*x| if (x.* == h or x.* == 0) {
        x.* = h;
        return;
    };
    conferidos[@intCast(h % conferidos.len)] = h;
}

fn conferido(path: []const u8) bool {
    const h = hashCaminho(path);
    for (conferidos) |x| if (x == h) return true;
    return false;
}

/// Antes do primeiro registro novo num arquivo: corta o fim estragado (senão o registro
/// novo grudaria nele). Arquivo que nem é nosso sai do caminho (.bad).
fn conferir(path: [:0]const u8, magic: *const [4]u8) void {
    if (conferido(path)) return;
    marcarConferido(path);
    const l = Lido.de(path);
    defer l.deinit();
    if (l.bytes.len == 0) return;
    const bom = formato.pedacoBom(l.bytes, magic);
    if (bom == 0) return fsutil.keepBroken(path);
    if (bom < l.bytes.len) _ = fsutil.writePrivate(path, l.bytes[0..bom]);
}

fn anexar(id: Id, arq: Arq, mes: hc.Mes, bytes: []const u8, agora_s: i64) void {
    var pb: [600]u8 = undefined;
    var nb: [32]u8 = undefined;
    const nome = if (arq == .perfis) nome_perfis else mes.nome(&nb);
    const path = caminho(&pb, id, nome) orelse return;
    const magic: *const [4]u8 = if (arq == .perfis) hp.magic else hc.magic;
    if (arq == .calls and cheio.load(.acquire)) return;
    conferir(path, magic);
    const novo = (sys.fileSize(path.ptr) orelse 0) == 0;
    if (novo and !fsutil.appendPrivate(path, magic)) return;
    _ = fsutil.appendPrivate(path, bytes);
    if (arq == .calls) {
        const ago = hc.Mes.de(agora_s);
        // O mês de agora sozinho no teto: para de anotar; passou do total: poda.
        if (mes.eql(ago) and (sys.fileSize(path.ptr) orelse 0) >= hc.max_total) cheio.store(true, .release);
        if (bytes_calls.load(.acquire) + bytes.len > hc.max_total) podar(id, agora_s);
    }
    medir(id);
}

fn mesesNoDisco(id: Id, out: []hc.Arquivo) []hc.Arquivo {
    var pb: [600]u8 = undefined;
    const p = pasta(&pb, id) orelse return out[0..0];
    const dir = c.opendir(p.ptr) orelse return out[0..0];
    defer _ = c.closedir(dir);
    var n: usize = 0;
    while (c.readdir(dir)) |ent| {
        if (n == out.len) break;
        const name = std.mem.sliceTo(&ent.*.d_name, 0);
        const m = hc.Mes.deNome(name) orelse continue;
        var fb: [600]u8 = undefined;
        const fp = caminho(&fb, id, name) orelse continue;
        out[n] = .{ .mes = m, .bytes = sys.fileSize(fp.ptr) orelse 0 };
        n += 1;
    }
    return out[0..n];
}

fn apagarMes(id: Id, m: hc.Mes) void {
    var nb: [32]u8 = undefined;
    var pb: [600]u8 = undefined;
    const path = caminho(&pb, id, m.nome(&nb)) orelse return;
    _ = c.unlink(path.ptr);
}

/// Os meses velhos demais saem, e o mais antigo enquanto o total passar do teto.
fn podar(id: Id, agora_s: i64) void {
    var lista: [64]hc.Arquivo = undefined;
    const arqs = mesesNoDisco(id, &lista);
    var ib: [64]usize = undefined;
    const p = hc.podar(arqs, agora_s, hc.max_total, &ib);
    for (p.apagar) |i| apagarMes(id, arqs[i].mes);
    cheio.store(p.cheio, .release);
}

/// O mapa inteiro no lugar do arquivo (sem ninguém: o arquivo sai). `juntar`: o que já
/// estava no disco entra também (o mais novo de cada um vale).
fn gravarVistoAqui(id: Id, bytes: []const u8, juntar: bool, agora_s: i64) void {
    var pb: [600]u8 = undefined;
    const path = caminho(&pb, id, nome_visto) orelse return;
    var final = bytes;
    var junto: ?[]u8 = null;
    defer if (junto) |x| alloc.free(x);
    if (juntar) {
        const l = Lido.de(path);
        defer l.deinit();
        if (l.bytes.len > 0) {
            var mapa: vt.Mapa = .{};
            defer mapa.deinit(alloc);
            _ = mapa.juntar(alloc, l.bytes, agora_s);
            _ = mapa.juntar(alloc, bytes, agora_s);
            junto = mapa.serializar(alloc) catch null;
            if (junto) |x| final = x;
        }
    }
    if (final.len <= vt.magic.len) {
        _ = c.unlink(path.ptr);
        return;
    }
    _ = fsutil.writePrivate(path, final);
}

fn medir(id: Id) void {
    var pb: [600]u8 = undefined;
    bytes_perfis.store(if (caminho(&pb, id, nome_perfis)) |p| sys.fileSize(p.ptr) orelse 0 else 0, .release);
    bytes_visto.store(if (caminho(&pb, id, nome_visto)) |p| sys.fileSize(p.ptr) orelse 0 else 0, .release);
    var lista: [64]hc.Arquivo = undefined;
    var total: u64 = 0;
    for (mesesNoDisco(id, &lista)) |a| total += a.bytes;
    bytes_calls.store(total, .release);
}

/// As sessões do canal nos meses que ainda contam, as mais novas primeiro, até o teto.
fn lerCalls(a: std.mem.Allocator, id: Id, canal: Id, agora_s: i64) ![]hc.Sessao {
    var l: std.ArrayList(hc.Sessao) = .empty;
    var mb: [8]hc.Mes = undefined;
    for (hc.mesesVivos(agora_s, &mb)) |m| {
        var nb: [32]u8 = undefined;
        var pb: [600]u8 = undefined;
        const path = caminho(&pb, id, m.nome(&nb)) orelse continue;
        const lido = Lido.de(path);
        defer lido.deinit();
        try hc.lerCanal(a, lido.bytes, canal, &l);
        if (l.items.len >= hc.max_lidas) break;
    }
    if (l.items.len > hc.max_lidas) {
        std.sort.pdq(hc.Sessao, l.items, {}, maisNova);
        l.shrinkRetainingCapacity(hc.max_lidas);
    }
    return l.items;
}

fn maisNova(_: void, x: hc.Sessao, y: hc.Sessao) bool {
    return x.saiu_s > y.saiu_s;
}
