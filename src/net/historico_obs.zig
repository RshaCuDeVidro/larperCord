//! O histórico de perfis do lado da rede (core/historico_perfis.zig): cada objeto de
//! pessoa que o gateway lê (o READY, os autores de mensagem e quem elas citam, as listas
//! de membros, GUILD_MEMBER_UPDATE…) passa por `usuario` e cada `member` por `membro`, na
//! thread da rede. Desligado (Configurações → Privacidade), custa uma leitura atômica e
//! mais nada.
//!
//! O que mudou (e a primeira vez de cada um) vira um registro pronto para o fim do
//! arquivo, em `pendente`; app_historicos.zig recolhe (`tomar`) e grava a cada meio
//! minuto e ao sair. Antes de o "último visto" vir do disco (`carregado`, numa thread, logo
//! que a conta é conhecida), o que chega espera em `antes` e é comparado depois: a
//! mudança feita com o app fechado aparece no READY seguinte.
const std = @import("std");
// A trava e o relógio do SDL no app, os da biblioteca padrão nos testes.
const sync = @import("../plugins/sync.zig");
const hp = @import("../core/historico_perfis.zig");
const formato = @import("../core/historico_formato.zig");
const j = @import("jsonx.zig");
const Id = @import("../core/types.zig").Id;
const Value = std.json.Value;

const alloc = std.heap.c_allocator;

/// Grupos do "último visto": 4096 × 4 pessoas, 256 KB.
pub const grupos = 4096;
/// O que espera para ir ao disco, no máximo (um READY enorme cabe; passando, perde).
pub const max_pendente = 4 << 20;

var mutex: ?sync.Lock = null;
var ligado_at: std.atomic.Value(bool) = .init(false);
var carregado = false;
/// A conta (ou o "ligar") de agora: um `carregar` de antes não vale mais.
var geracao: u32 = 0;
var ultimos: hp.Ultimos = .{};
var pendente: std.ArrayList(u8) = .empty;
var antes: std.ArrayList(u8) = .empty;
var tamanho_at: std.atomic.Value(usize) = .init(0);
/// Registros que não couberam (só para o registro de depuração).
pub var perdidos: u32 = 0;

pub fn init() void {
    if (mutex == null) mutex = sync.lockInit();
}

fn lock() void {
    mutex.?.lock();
}

fn unlock() void {
    mutex.?.unlock();
}

pub fn ligado() bool {
    return ligado_at.load(.acquire);
}

/// Liga (a memória do "último visto" é alocada, vazia até `carregar`) ou desliga (tudo
/// sai da memória; nada fica esperando).
pub fn ligar(on: bool) void {
    if (mutex == null) return;
    lock();
    defer unlock();
    if (on == ligado_at.load(.acquire)) return;
    if (on) {
        ultimos = hp.Ultimos.init(alloc, grupos) catch return;
    } else {
        ultimos.deinit(alloc);
        pendente.clearAndFree(alloc);
        antes.clearAndFree(alloc);
        tamanho_at.store(0, .release);
    }
    carregado = false;
    ligado_at.store(on, .release);
}

/// Outra conta: esquece o "último visto" e o que já estava pronto (quem chama já recolheu o
/// que era da conta de antes). Até o próximo `carregar` com a mesma `ger`, o que chega
/// espera. `limpar_antes`: o que esperava também sai (era da conta que saiu).
pub fn recomecar(ger: u32, limpar_antes: bool) void {
    if (mutex == null) return;
    lock();
    defer unlock();
    geracao = ger;
    if (ultimos.ativo()) ultimos.limpar();
    pendente.clearRetainingCapacity();
    if (limpar_antes or carregado) antes.clearRetainingCapacity();
    tamanho_at.store(0, .release);
    carregado = false;
}

/// O "último visto" que veio do disco (montado numa thread, fora da trava): entra no
/// lugar do vazio e o que esperava é comparado com ele.
pub fn carregar(ger: u32, novo: *hp.Ultimos) void {
    if (mutex == null) return;
    lock();
    defer unlock();
    if (ger != geracao or !ligado_at.load(.acquire) or novo.entradas.len != ultimos.entradas.len) return;
    std.mem.swap(hp.Ultimos, &ultimos, novo);
    carregado = true;
    var l: formato.Leitor = .{ .b = antes.items, .i = 0, .bom = 0 };
    while (l.proximo()) |cont| if (hp.Registro.ler(cont)) |r| guardar(&r);
    antes.clearRetainingCapacity();
}

/// O que está pronto para o fim do arquivo (registros inteiros). `out` deve vir vazio e
/// fica com tudo.
pub fn tomar(out: *std.ArrayList(u8)) void {
    if (mutex == null) return;
    lock();
    defer unlock();
    std.mem.swap(std.ArrayList(u8), &pendente, out);
    tamanho_at.store(0, .release);
}

/// Quanto espera para ir ao disco (sem trava; uma olhada a cada volta do laço).
pub fn esperando() usize {
    return tamanho_at.load(.acquire);
}

// --- O que a rede vê ------------------------------------------------------------------

fn agoraS() i64 {
    return @divTrunc(sync.nowMs(), 1000);
}

/// Um objeto `user` do Discord, se for inteiro (com @usuário, nome de exibição e foto,
/// mesmo que nulos): o de uma presença pela metade não diz nada.
pub fn lerUsuario(u: Value, now_s: i64) ?hp.Registro {
    const id = j.id(j.get(u, "id")) orelse return null;
    const username = j.str(j.get(u, "username")) orelse return null;
    const global = j.get(u, "global_name") orelse return null;
    const av = j.get(u, "avatar") orelse return null;
    if (id == 0 or username.len == 0) return null;
    return .{ .tipo = .conta, .quando_s = now_s, .user = id, .a = j.str(global) orelse "", .b = username, .avatar = j.str(av) orelse "" };
}

/// Um objeto `member` com o apelido e a foto do servidor (os dois campos, mesmo nulos: um
/// GUILD_MEMBER_UPDATE pela metade fica de fora).
pub fn lerMembro(guild: Id, user: Id, m: Value, now_s: i64) ?hp.Registro {
    if (guild == 0 or user == 0) return null;
    const nick = j.get(m, "nick") orelse return null;
    const av = j.get(m, "avatar") orelse return null;
    return .{ .tipo = .membro, .quando_s = now_s, .user = user, .guild = guild, .a = j.str(nick) orelse "", .avatar = j.str(av) orelse "" };
}

pub fn usuario(u: Value) void {
    if (!ligado()) return;
    const r = lerUsuario(u, agoraS()) orelse return;
    ver(&r);
}

pub fn membro(guild: Id, user: Id, m: Value) void {
    if (!ligado()) return;
    const r = lerMembro(guild, user, m, agoraS()) orelse return;
    ver(&r);
}

/// Um registro montado fora do JSON (a demonstração).
pub fn ver(r: *const hp.Registro) void {
    if (!ligado()) return;
    lock();
    defer unlock();
    if (!ultimos.ativo()) return;
    if (!carregado) return anexar(&antes, r);
    guardar(r);
}

fn guardar(r: *const hp.Registro) void {
    if (!hp.decidir(&ultimos, r)) return;
    anexar(&pendente, r);
    tamanho_at.store(pendente.items.len, .release);
}

fn anexar(lista: *std.ArrayList(u8), r: *const hp.Registro) void {
    var buf: [1024]u8 = undefined;
    const cont = r.escrever(&buf) orelse return;
    if (lista.items.len + cont.len + formato.cab_registro > max_pendente) {
        perdidos +%= 1;
        return;
    }
    formato.registro(lista, alloc, cont) catch {
        perdidos +%= 1;
    };
}

/// Ao fechar o app (a rede já parou): solta a memória.
pub fn deinit() void {
    ligar(false);
    if (mutex) |*m| m.deinit();
    mutex = null;
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}

test "histórico de perfis: o que vale de um objeto de pessoa do Discord" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try parse(a, "{\"id\":\"42\",\"username\":\"kaio\",\"global_name\":\"kaio1️⃣3️⃣⭐\",\"avatar\":\"a_hash\",\"discriminator\":\"0\"}");
    const r = lerUsuario(full, 100).?;
    try tt.expectEqual(@as(Id, 42), r.user);
    try tt.expectEqualStrings("kaio1️⃣3️⃣⭐", r.a);
    try tt.expectEqualStrings("kaio", r.b);
    try tt.expectEqualStrings("a_hash", r.avatar);
    // Nulos valem (sem nome de exibição, sem foto).
    const nulos = lerUsuario(try parse(a, "{\"id\":\"42\",\"username\":\"kaio\",\"global_name\":null,\"avatar\":null}"), 1).?;
    try tt.expectEqualStrings("", nulos.a);
    try tt.expectEqualStrings("", nulos.avatar);
    // Pela metade (presença só com o id, sem o global_name): nada.
    try tt.expect(lerUsuario(try parse(a, "{\"id\":\"42\"}"), 1) == null);
    try tt.expect(lerUsuario(try parse(a, "{\"id\":\"42\",\"username\":\"kaio\",\"avatar\":null}"), 1) == null);
    // O membro: apelido e foto do servidor, os dois presentes.
    const m = lerMembro(7, 42, try parse(a, "{\"nick\":\"Kaká\",\"avatar\":null,\"roles\":[]}"), 5).?;
    try tt.expectEqual(hp.Tipo.membro, m.tipo);
    try tt.expectEqualStrings("Kaká", m.a);
    try tt.expectEqual(@as(Id, 7), m.guild);
    try tt.expect(lerMembro(7, 42, try parse(a, "{\"nick\":\"Kaká\"}"), 5) == null);
    try tt.expect(lerMembro(0, 42, try parse(a, "{\"nick\":null,\"avatar\":null}"), 5) == null);
}

test "histórico de perfis: antes de carregar espera, depois compara com o que veio do disco" {
    init();
    defer deinit();
    ligar(true);
    recomecar(7, true);
    // O app estava fechado quando o kaio trocou de nome: o disco sabe o de antes.
    var disco = try hp.Ultimos.init(alloc, grupos);
    defer disco.deinit(alloc);
    const antigo: hp.Registro = .{ .tipo = .conta, .quando_s = 1, .user = 42, .a = "kaiozin", .b = "kaio", .avatar = "" };
    _ = disco.ver(antigo.chave(), antigo.valor());
    // O READY chega antes de o disco terminar de ler.
    ver(&.{ .tipo = .conta, .quando_s = 2, .user = 42, .a = "kaio1️⃣3️⃣⭐", .b = "kaio", .avatar = "" });
    ver(&.{ .tipo = .conta, .quando_s = 2, .user = 43, .a = "ana", .b = "ana", .avatar = "" });
    try tt.expectEqual(@as(usize, 0), esperando());
    // Um carregar de antes (outra conta) não vale.
    var velho = try hp.Ultimos.init(alloc, grupos);
    defer velho.deinit(alloc);
    carregar(6, &velho);
    try tt.expectEqual(@as(usize, 0), esperando());
    carregar(7, &disco);
    // A mudança do 42 e a primeira vez do 43.
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    tomar(&out);
    var l: formato.Leitor = .{ .b = out.items, .i = 0, .bom = 0 };
    var n: usize = 0;
    while (l.proximo()) |cont| : (n += 1) {
        const r = hp.Registro.ler(cont).?;
        if (r.user == 42) try tt.expectEqualStrings("kaio1️⃣3️⃣⭐", r.a);
    }
    try tt.expectEqual(@as(usize, 2), n);
    // O mesmo de novo: nada.
    ver(&.{ .tipo = .conta, .quando_s = 3, .user = 43, .a = "ana", .b = "ana", .avatar = "" });
    try tt.expectEqual(@as(usize, 0), esperando());
    // Desligado: nada passa.
    ligar(false);
    ver(&.{ .tipo = .conta, .quando_s = 4, .user = 43, .a = "outra", .b = "ana", .avatar = "" });
    try tt.expectEqual(@as(usize, 0), esperando());
}
