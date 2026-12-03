//! Voz e eventos: canais de palco (core/palco.zig), a mesa de sons do Discord
//! (core/sons_discord.zig), as reações com emoji nas calls (core/efeitos_voz.zig), o
//! status dos canais de voz e os eventos marcados (core/eventos.zig). Aqui ficam os
//! pedidos da interface para a rede (`Cmd`), o que volta dela (`Event`) e o que o app
//! guarda de tudo isso (`Estado`, no Store): os palcos ao vivo, o status de cada canal,
//! os sons, os eventos e os efeitos dos últimos segundos.
//!
//! Strings dentro de `Event` são do c_allocator e passam para o `Estado`.
const std = @import("std");
const types = @import("types.zig");
const palco = @import("palco.zig");
const sons = @import("sons_discord.zig");
const efeitos = @import("efeitos_voz.zig");
const eventos = @import("eventos.zig");
const servidor = @import("servidor.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

/// O número de cada pedido de um clique (só a thread da interface conta): a resposta
/// volta com ele (`Feito.req`), e cada tela sabe se é a dela. Nunca 0.
var req_seq: u32 = 0;

pub fn novoReq() u32 {
    req_seq +%= 1;
    if (req_seq == 0) req_seq = 1;
    return req_seq;
}

/// O status de um canal de voz: até 500 caracteres.
pub const max_status = 500;

/// Bit SET_VOICE_CHANNEL_STATUS (e, fora da call, MANAGE_CHANNELS também).
pub const bit_status: u64 = 1 << 48;
pub const bit_manage_channels: u64 = 1 << 4;

/// Mudar o status do canal: com a permissão e, sem estar nele, também gerenciar canais.
pub fn podeStatus(p: u64, na_call: bool) bool {
    if (p & (1 << 3) != 0) return true;
    if (p & bit_status == 0) return false;
    return na_call or p & bit_manage_channels != 0;
}

/// O status como vai no pedido: sem espaços nas pontas, até 500 caracteres.
pub fn statusLimpo(s_in: []const u8) []const u8 {
    return servidor.ateCaracteres(std.mem.trim(u8, s_in, " \t\r\n"), max_status);
}

/// PUT /channels/{id}/voice-status. Vazio limpa (null).
pub fn corpoStatus(gpa: std.mem.Allocator, texto: []const u8) ![]u8 {
    const s = statusLimpo(texto);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"status\":");
    if (s.len == 0) try out.appendSlice(gpa, "null") else try palco.writeString(&out, gpa, s);
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// --- Pedidos -------------------------------------------------------------------------

/// A capa de um evento no formulário: fica, sai ou vem de um arquivo (a rede lê).
pub const Capa = union(enum) { manter, tirar, arquivo: [:0]const u8 };

/// O formulário de um evento, com os textos alocados (c_allocator).
pub const EventoNovo = struct {
    nome: []const u8,
    descricao: []const u8 = "",
    tipo: eventos.Tipo = .voz,
    channel: Id = 0,
    local: []const u8 = "",
    inicio_s: i64,
    fim_s: i64 = 0,
    recorrencia: ?eventos.Recorrencia = null,
    capa: Capa = .manter,

    pub fn deinit(e: *const EventoNovo) void {
        for ([_][]const u8{ e.nome, e.descricao, e.local }) |s| if (s.len > 0) ca.free(s);
        if (e.capa == .arquivo) ca.free(e.capa.arquivo);
    }

    /// O rascunho de core/eventos.zig, com a capa já lida (`imagem`).
    pub fn rascunho(e: *const EventoNovo, imagem: ?[]const u8) eventos.Rascunho {
        return .{ .nome = e.nome, .descricao = e.descricao, .tipo = e.tipo, .channel = e.channel, .local = e.local, .inicio_s = e.inicio_s, .fim_s = e.fim_s, .recorrencia = e.recorrencia, .imagem = switch (e.capa) {
            .manter => null,
            .tirar => "",
            .arquivo => imagem,
        } };
    }
};

pub const Cmd = union(enum) {
    /// Nosso lugar no palco (PATCH /guilds/{id}/voice-states/@me).
    palco_eu: struct { req: u32, guild: Id, channel: Id, mudanca: palco.Mudanca },
    /// Convidar alguém para falar (`suppress` false) ou mandar para a plateia.
    palco_outro: struct { req: u32, guild: Id, channel: Id, user: Id, suppress: bool },
    palco_iniciar: struct { req: u32, channel: Id, tema: []const u8, avisar: bool = false, evento: Id = 0 },
    palco_tema: struct { req: u32, channel: Id, tema: []const u8 },
    palco_encerrar: struct { req: u32, channel: Id },
    /// Os sons: os padrão (uma vez) e os desses servidores (op 31). A lista é alocada.
    sons: struct { guilds: []const Id, padrao: bool },
    tocar: struct { req: u32, channel: Id, som: sons.Som },
    efeito: struct { req: u32, channel: Id, emoji: types.Reaction },
    /// Status do canal de voz ("" limpa).
    status: struct { req: u32, channel: Id, texto: []const u8 },
    /// Os eventos do servidor com quantos têm interesse, e em quais temos.
    eventos: struct { guild: Id },
    interesse: struct { req: u32, guild: Id, evento: Id, on: bool },
    /// Criar (`evento` 0) ou editar.
    salvar_evento: struct { req: u32, guild: Id, evento: Id = 0, e: EventoNovo },
    status_evento: struct { req: u32, guild: Id, evento: Id, status: eventos.Status },
    apagar_evento: struct { req: u32, guild: Id, evento: Id },

    pub fn deinit(c: Cmd) void {
        switch (c) {
            .palco_iniciar => |x| if (x.tema.len > 0) ca.free(x.tema),
            .palco_tema => |x| if (x.tema.len > 0) ca.free(x.tema),
            .sons => |x| if (x.guilds.len > 0) ca.free(x.guilds),
            .status => |x| if (x.texto.len > 0) ca.free(x.texto),
            .salvar_evento => |x| x.e.deinit(),
            else => {},
        }
    }

    pub fn reqDe(c: Cmd) u32 {
        return switch (c) {
            .sons, .eventos => 0,
            inline else => |x| x.req,
        };
    }

    pub fn acaoDe(c: Cmd) Acao {
        return switch (c) {
            .palco_eu, .palco_outro => .palco_voz,
            .palco_iniciar => .palco_iniciar,
            .palco_tema => .palco_tema,
            .palco_encerrar => .palco_encerrar,
            .tocar => .tocar,
            .efeito => .efeito,
            .status => .status,
            .interesse => .interesse,
            .salvar_evento => .salvar_evento,
            .status_evento => .status_evento,
            .apagar_evento => .apagar_evento,
            .sons, .eventos => .nenhuma,
        };
    }
};

/// De que pedido é uma resposta (o app escolhe o aviso).
pub const Acao = enum { nenhuma, palco_voz, palco_iniciar, palco_tema, palco_encerrar, tocar, efeito, status, interesse, salvar_evento, status_evento, apagar_evento };

pub const Feito = struct {
    req: u32,
    acao: Acao,
    ok: bool,
    status: u16 = 0,
    code: u32 = 0,
    /// O que nasceu (o evento criado).
    id: Id = 0,
    motivo: servidor.Motivo = .{},
};

/// O status de um canal (texto alocado).
pub const StatusCanal = struct { channel: Id, texto: []const u8 };

pub const Event = union(enum) {
    /// Um palco começou ou mudou (STAGE_INSTANCE_CREATE/UPDATE).
    palco: palco.Instancia,
    palco_fim: struct { guild: Id, channel: Id },
    /// Os palcos ao vivo de um servidor inteiro (READY, GUILD_CREATE): troca os de antes.
    palcos: struct { guild: Id, lista: []palco.Instancia },
    status: struct { guild: Id, channel: Id, texto: []const u8 },
    /// Os status de um servidor inteiro (READY, GUILD_CREATE, CHANNEL_INFO): troca.
    statuses: struct { guild: Id, lista: []StatusCanal },
    /// Os sons padrão (`padrao`) ou os de um servidor, inteiros.
    sons: struct { guild: Id = 0, padrao: bool = false, lista: []sons.Som = &.{}, ok: bool = true },
    som: sons.Som,
    som_fim: struct { guild: Id, id: Id },
    efeito: efeitos.Efeito,
    /// Os eventos de um servidor inteiro: `contagem` (a lista do REST) traz quantos têm
    /// interesse; a do READY não.
    eventos: struct { guild: Id, lista: []eventos.Evento = &.{}, contagem: bool = false, ok: bool = true },
    evento: eventos.Evento,
    evento_fim: struct { guild: Id, id: Id },
    /// Alguém marcou ou tirou o interesse (GUILD_SCHEDULED_EVENT_USER_ADD/REMOVE).
    interesse: struct { guild: Id, evento: Id, user: Id, add: bool },
    /// Os eventos em que temos interesse (GET /users/@me/scheduled-events).
    meus: struct { guild: Id, lista: []Id = &.{} },
    feito: Feito,

    pub fn deinit(e: Event) void {
        switch (e) {
            .palco => |p| if (p.tema.len > 0) ca.free(p.tema),
            .palcos => |x| {
                for (x.lista) |p| if (p.tema.len > 0) ca.free(p.tema);
                if (x.lista.len > 0) ca.free(x.lista);
            },
            .status => |x| if (x.texto.len > 0) ca.free(x.texto),
            .statuses => |x| freeStatuses(x.lista),
            .sons => |x| if (x.lista.len > 0) ca.free(x.lista),
            .eventos => |x| freeEventos(x.lista),
            .evento => |x| x.deinit(ca),
            .meus => |x| if (x.lista.len > 0) ca.free(x.lista),
            else => {},
        }
    }
};

fn freeStatuses(lista: []StatusCanal) void {
    for (lista) |s| if (s.texto.len > 0) ca.free(s.texto);
    if (lista.len > 0) ca.free(lista);
}

fn freeEventos(lista: []eventos.Evento) void {
    for (lista) |*e| e.deinit(ca);
    if (lista.len > 0) ca.free(lista);
}

// --- O que o app guarda ----------------------------------------------------------------

pub const Carga = enum { nada, pedido, pronto, falhou };

/// O que o `apply` pede ao app depois (tocar um som que chegou).
pub const Depois = union(enum) { nada, tocar: efeitos.Efeito };

pub const Estado = struct {
    /// Os palcos ao vivo, por canal.
    palcos: std.AutoHashMapUnmanaged(Id, palco.Instancia) = .empty,
    /// O status de cada canal de voz que tem um (texto do c_allocator).
    status: std.AutoHashMapUnmanaged(Id, []const u8) = .empty,
    sons: std.ArrayList(sons.Som) = .empty,
    sons_padrao: Carga = .nada,
    /// Servidores cujos sons já pedimos (op 31) nesta sessão.
    sons_pedidos: std.AutoHashMapUnmanaged(Id, void) = .empty,
    eventos: std.ArrayList(eventos.Evento) = .empty,
    /// A lista com a contagem já veio (ou está vindo) para o servidor, nesta sessão.
    eventos_carga: std.AutoHashMapUnmanaged(Id, Carga) = .empty,
    efeitos: efeitos.Recentes = .{},
    /// Muda quando algo que muda a altura da lista de canais muda (palco, status,
    /// eventos): a lista de canais refaz a conta.
    rev: u32 = 0,
    /// Muda a cada mudança qualquer (a tela dos eventos e o seletor de sons).
    gen: u32 = 0,

    pub fn deinit(s: *Estado, gpa: std.mem.Allocator) void {
        s.limpar(gpa);
        s.palcos.deinit(gpa);
        s.status.deinit(gpa);
        s.sons.deinit(ca);
        s.sons_pedidos.deinit(gpa);
        s.eventos.deinit(ca);
        s.eventos_carga.deinit(gpa);
    }

    /// Sessão nova (READY) ou outra conta: o que era da anterior sai.
    pub fn limpar(s: *Estado, gpa: std.mem.Allocator) void {
        _ = gpa;
        var pit = s.palcos.valueIterator();
        while (pit.next()) |p| if (p.tema.len > 0) ca.free(p.tema);
        s.palcos.clearRetainingCapacity();
        var sit = s.status.valueIterator();
        while (sit.next()) |tx| if (tx.*.len > 0) ca.free(tx.*);
        s.status.clearRetainingCapacity();
        s.sons.clearRetainingCapacity();
        s.sons_padrao = .nada;
        s.sons_pedidos.clearRetainingCapacity();
        for (s.eventos.items) |*e| e.deinit(ca);
        s.eventos.clearRetainingCapacity();
        s.eventos_carga.clearRetainingCapacity();
        s.efeitos.limpar();
        s.rev +%= 1;
        s.gen +%= 1;
    }

    /// Saímos de um servidor: o que era dele sai (`canais`: os canais dele, pelo Store).
    pub fn semServidor(s: *Estado, gpa: std.mem.Allocator, guild: Id, canais: []const Id) void {
        s.trocarPalcos(gpa, guild, &.{});
        s.statusFora(gpa, canais, &.{});
        s.trocarSons(guild, false, &.{});
        var n: usize = 0;
        for (s.eventos.items) |*x| {
            if (x.guild == guild) {
                x.deinit(ca);
                continue;
            }
            s.eventos.items[n] = x.*;
            n += 1;
        }
        s.eventos.shrinkRetainingCapacity(n);
        _ = s.sons_pedidos.remove(guild);
        _ = s.eventos_carga.remove(guild);
    }

    pub fn palcoDe(s: *const Estado, channel: Id) ?*const palco.Instancia {
        return s.palcos.getPtr(channel);
    }

    pub fn statusDe(s: *const Estado, channel: Id) []const u8 {
        return s.status.get(channel) orelse "";
    }

    pub fn evento(s: *Estado, id: Id) ?*eventos.Evento {
        for (s.eventos.items) |*e| if (e.id == id) return e;
        return null;
    }

    /// `guild_of`: o servidor de um canal (quem chama sabe, pelo Store).
    fn trocarPalcos(s: *Estado, gpa: std.mem.Allocator, guild: Id, lista: []const palco.Instancia) void {
        var drop: std.ArrayList(Id) = .empty;
        defer drop.deinit(gpa);
        var it = s.palcos.iterator();
        while (it.next()) |kv| if (kv.value_ptr.guild == guild) drop.append(gpa, kv.key_ptr.*) catch {};
        for (drop.items) |ch| if (s.palcos.fetchRemove(ch)) |kv| if (kv.value.tema.len > 0) ca.free(kv.value.tema);
        for (lista) |p| s.putPalco(gpa, p);
    }

    fn putPalco(s: *Estado, gpa: std.mem.Allocator, p: palco.Instancia) void {
        const gop = s.palcos.getOrPut(gpa, p.channel) catch {
            if (p.tema.len > 0) ca.free(p.tema);
            return;
        };
        if (gop.found_existing and gop.value_ptr.tema.len > 0) ca.free(gop.value_ptr.tema);
        gop.value_ptr.* = p;
    }

    /// Antes de uma lista inteira de um servidor (`statuses`): os canais dele (`canais`, pelo
    /// Store) que não vieram nela ficaram sem status.
    pub fn statusFora(s: *Estado, gpa: std.mem.Allocator, canais: []const Id, lista: []const StatusCanal) void {
        for (canais) |ch| {
            if (!s.status.contains(ch)) continue;
            const veio = for (lista) |st| {
                if (st.channel == ch) break true;
            } else false;
            if (!veio) s.putStatus(gpa, ch, "");
        }
    }

    fn putStatus(s: *Estado, gpa: std.mem.Allocator, channel: Id, texto: []const u8) void {
        if (texto.len == 0) {
            if (s.status.fetchRemove(channel)) |kv| if (kv.value.len > 0) ca.free(kv.value);
            return;
        }
        const gop = s.status.getOrPut(gpa, channel) catch {
            ca.free(texto);
            return;
        };
        if (gop.found_existing and gop.value_ptr.*.len > 0) ca.free(gop.value_ptr.*);
        gop.value_ptr.* = texto;
    }

    fn trocarSons(s: *Estado, guild: Id, padrao: bool, lista: []const sons.Som) void {
        var n: usize = 0;
        for (s.sons.items) |x| {
            const dele = if (padrao) x.guild == 0 else x.guild == guild;
            if (dele) continue;
            s.sons.items[n] = x;
            n += 1;
        }
        s.sons.shrinkRetainingCapacity(n);
        // O padrão vem antes de tudo, os de cada servidor depois.
        if (padrao) {
            s.sons.insertSlice(ca_list, 0, lista) catch {};
        } else s.sons.appendSlice(ca_list, lista) catch {};
    }

    fn trocarEventos(s: *Estado, guild: Id, lista: []eventos.Evento) void {
        var n: usize = 0;
        for (s.eventos.items) |*x| {
            if (x.guild == guild) {
                // O interesse que já sabíamos fica no evento que volta.
                for (lista) |*novo| if (novo.id == x.id and novo.meu_interesse == null) {
                    novo.meu_interesse = x.meu_interesse;
                };
                x.deinit(ca);
                continue;
            }
            s.eventos.items[n] = x.*;
            n += 1;
        }
        s.eventos.shrinkRetainingCapacity(n);
        s.eventos.appendSlice(ca_list, lista) catch {
            for (lista) |*e| e.deinit(ca);
            return;
        };
        std.mem.sort(eventos.Evento, s.eventos.items, {}, eventos.antes);
    }

    fn putEvento(s: *Estado, e: eventos.Evento) void {
        if (s.evento(e.id)) |old| {
            var novo = e;
            // O gateway não traz a contagem nem o nosso interesse: ficam os de antes.
            if (!novo.contagem) {
                novo.interessados = old.interessados;
                novo.contagem = old.contagem;
            }
            if (novo.meu_interesse == null) novo.meu_interesse = old.meu_interesse;
            old.deinit(ca);
            old.* = novo;
        } else {
            s.eventos.append(ca_list, e) catch return e.deinit(ca);
        }
        // Concluído ou cancelado sai da lista (o Discord só lista os abertos).
        var n: usize = 0;
        for (s.eventos.items) |*x| {
            if (!x.aberto()) {
                x.deinit(ca);
                continue;
            }
            s.eventos.items[n] = x.*;
            n += 1;
        }
        s.eventos.shrinkRetainingCapacity(n);
        std.mem.sort(eventos.Evento, s.eventos.items, {}, eventos.antes);
    }

    /// Aplica um evento da rede. `me`: a nossa conta (o interesse dos outros só muda a
    /// contagem). O texto do evento passa para cá (ou é solto).
    pub fn apply(s: *Estado, gpa: std.mem.Allocator, e: Event, me: Id, now_ms: i64) Depois {
        s.gen +%= 1;
        switch (e) {
            .palco => |p| {
                s.putPalco(gpa, p);
                s.rev +%= 1;
            },
            .palco_fim => |x| {
                if (s.palcos.fetchRemove(x.channel)) |kv| if (kv.value.tema.len > 0) ca.free(kv.value.tema);
                s.rev +%= 1;
            },
            .palcos => |x| {
                s.trocarPalcos(gpa, x.guild, x.lista);
                if (x.lista.len > 0) ca.free(x.lista);
                s.rev +%= 1;
            },
            .status => |x| {
                s.putStatus(gpa, x.channel, x.texto);
                s.rev +%= 1;
            },
            .statuses => |x| {
                // (Os canais do servidor que não vieram: `statusFora`, chamado antes pelo app.)
                for (x.lista) |st| s.putStatus(gpa, st.channel, st.texto);
                if (x.lista.len > 0) ca.free(x.lista);
                s.rev +%= 1;
            },
            .sons => |x| {
                if (x.padrao) s.sons_padrao = if (x.ok) .pronto else .falhou;
                if (x.ok) s.trocarSons(x.guild, x.padrao, x.lista);
                if (x.lista.len > 0) ca.free(x.lista);
            },
            .som => |som| {
                const achou = for (s.sons.items) |*x| {
                    if (x.id == som.id) {
                        x.* = som;
                        break true;
                    }
                } else false;
                if (!achou) {
                    // Junto dos outros do mesmo servidor (o seletor agrupa por servidor).
                    var at: usize = s.sons.items.len;
                    for (s.sons.items, 0..) |x, i| if (x.guild == som.guild) {
                        at = i + 1;
                    };
                    s.sons.insert(ca_list, at, som) catch {};
                }
            },
            .som_fim => |x| {
                for (s.sons.items, 0..) |som, i| if (som.id == x.id) {
                    _ = s.sons.orderedRemove(i);
                    break;
                };
            },
            .efeito => |ef| {
                s.efeitos.add(&ef, now_ms);
                if (ef.som != 0) return .{ .tocar = ef };
            },
            .eventos => |x| {
                if (x.ok) {
                    s.trocarEventos(x.guild, x.lista);
                    if (x.lista.len > 0) ca.free(x.lista);
                    if (x.contagem) s.eventos_carga.put(gpa, x.guild, .pronto) catch {};
                } else {
                    freeEventos(x.lista);
                    if (x.contagem) s.eventos_carga.put(gpa, x.guild, .falhou) catch {};
                }
                s.rev +%= 1;
            },
            .evento => |ev| {
                s.putEvento(ev);
                s.rev +%= 1;
            },
            .evento_fim => |x| {
                for (s.eventos.items, 0..) |*ev, i| if (ev.id == x.id) {
                    ev.deinit(ca);
                    _ = s.eventos.orderedRemove(i);
                    break;
                };
                s.rev +%= 1;
            },
            .interesse => |x| if (s.evento(x.evento)) |ev| {
                if (x.user == me) {
                    // O nosso pode chegar depois do clique (que já contou): não conta duas vezes.
                    const era = ev.meu_interesse orelse !x.add;
                    ev.meu_interesse = x.add;
                    if (era != x.add and ev.contagem) ev.interessados = if (x.add) ev.interessados + 1 else ev.interessados -| 1;
                } else if (ev.contagem) {
                    ev.interessados = if (x.add) ev.interessados + 1 else ev.interessados -| 1;
                }
            },
            .meus => |x| {
                for (s.eventos.items) |*ev| if (ev.guild == x.guild) {
                    ev.meu_interesse = std.mem.indexOfScalar(Id, x.lista, ev.id) != null;
                };
                if (x.lista.len > 0) ca.free(x.lista);
            },
            .feito => {},
        }
        return .nada;
    }

    /// O clique no "Tenho interesse" aparece na hora (e volta se o Discord recusar).
    pub fn interesseLocal(s: *Estado, evento_id: Id, on: bool) void {
        const ev = s.evento(evento_id) orelse return;
        const era = ev.meu_interesse orelse false;
        ev.meu_interesse = on;
        if (era != on and ev.contagem) ev.interessados = if (on) ev.interessados + 1 else ev.interessados -| 1;
        s.gen +%= 1;
    }
};

/// As listas do Estado usam o c_allocator (os itens vêm de lá, alocados pela rede).
const ca_list = ca;

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

fn txt(s: []const u8) []const u8 {
    return ca.dupe(u8, s) catch unreachable;
}

test "status de voz: permissão, limite e corpo" {
    try t.expect(podeStatus(bit_status, true));
    try t.expect(!podeStatus(bit_status, false));
    try t.expect(podeStatus(bit_status | bit_manage_channels, false));
    try t.expect(!podeStatus(bit_manage_channels, true));
    try t.expect(podeStatus(1 << 3, false));
    const a = t.allocator;
    const b = try corpoStatus(a, "  jogando \"Minecraft\" ");
    defer a.free(b);
    try t.expectEqualStrings("{\"status\":\"jogando \\\"Minecraft\\\"\"}", b);
    const z = try corpoStatus(a, "   ");
    defer a.free(z);
    try t.expectEqualStrings("{\"status\":null}", z);
    var long: [600]u8 = @splat('a');
    try t.expectEqual(@as(usize, 500), statusLimpo(&long).len);
}

test "voz e eventos: palcos, status e sons no Estado" {
    const a = t.allocator;
    var s: Estado = .{};
    defer s.deinit(a);
    _ = s.apply(a, .{ .palco = .{ .id = 1, .guild = 5, .channel = 50, .tema = txt("AMA") } }, 0, 0);
    try t.expectEqualStrings("AMA", s.palcoDe(50).?.tema);
    // Atualizar troca o tema (o velho é solto).
    _ = s.apply(a, .{ .palco = .{ .id = 1, .guild = 5, .channel = 50, .tema = txt("AMA 2") } }, 0, 0);
    try t.expectEqualStrings("AMA 2", s.palcoDe(50).?.tema);
    // O READY de um servidor troca os palcos dele (e só dele).
    _ = s.apply(a, .{ .palco = .{ .id = 2, .guild = 6, .channel = 60, .tema = txt("outro") } }, 0, 0);
    const lista = try ca.alloc(palco.Instancia, 1);
    lista[0] = .{ .id = 3, .guild = 5, .channel = 51, .tema = txt("novo") };
    _ = s.apply(a, .{ .palcos = .{ .guild = 5, .lista = lista } }, 0, 0);
    try t.expect(s.palcoDe(50) == null);
    try t.expectEqualStrings("novo", s.palcoDe(51).?.tema);
    try t.expectEqualStrings("outro", s.palcoDe(60).?.tema);
    _ = s.apply(a, .{ .palco_fim = .{ .guild = 6, .channel = 60 } }, 0, 0);
    try t.expect(s.palcoDe(60) == null);

    const rev0 = s.rev;
    _ = s.apply(a, .{ .status = .{ .guild = 5, .channel = 70, .texto = txt("jogando") } }, 0, 0);
    try t.expectEqualStrings("jogando", s.statusDe(70));
    try t.expect(s.rev != rev0);
    _ = s.apply(a, .{ .status = .{ .guild = 5, .channel = 70, .texto = "" } }, 0, 0);
    try t.expectEqualStrings("", s.statusDe(70));
    // A lista inteira de um servidor: o canal dele que não veio fica sem status.
    const sl = try ca.alloc(StatusCanal, 1);
    sl[0] = .{ .channel = 71, .texto = txt("a") };
    _ = s.apply(a, .{ .status = .{ .guild = 5, .channel = 72, .texto = txt("b") } }, 0, 0);
    _ = s.apply(a, .{ .status = .{ .guild = 6, .channel = 80, .texto = txt("c") } }, 0, 0);
    s.statusFora(a, &.{ 70, 71, 72 }, sl);
    _ = s.apply(a, .{ .statuses = .{ .guild = 5, .lista = sl } }, 0, 0);
    try t.expectEqualStrings("a", s.statusDe(71));
    try t.expectEqualStrings("", s.statusDe(72));
    try t.expectEqualStrings("c", s.statusDe(80));

    // Sons: os padrão primeiro, depois os de cada servidor; a lista nova troca a velha.
    const padrao = try ca.alloc(sons.Som, 1);
    padrao[0] = .{ .id = 1 };
    const daqui = try ca.alloc(sons.Som, 2);
    daqui[0] = .{ .id = 10, .guild = 5 };
    daqui[1] = .{ .id = 11, .guild = 5 };
    _ = s.apply(a, .{ .sons = .{ .guild = 5, .lista = daqui } }, 0, 0);
    _ = s.apply(a, .{ .sons = .{ .padrao = true, .lista = padrao } }, 0, 0);
    try t.expectEqual(Carga.pronto, s.sons_padrao);
    try t.expectEqual(@as(usize, 3), s.sons.items.len);
    try t.expectEqual(@as(Id, 1), s.sons.items[0].id);
    _ = s.apply(a, .{ .som_fim = .{ .guild = 5, .id = 10 } }, 0, 0);
    try t.expectEqual(@as(usize, 2), s.sons.items.len);
    _ = s.apply(a, .{ .som = .{ .id = 12, .guild = 5 } }, 0, 0);
    try t.expectEqual(@as(usize, 3), s.sons.items.len);
    const de_novo = try ca.alloc(sons.Som, 1);
    de_novo[0] = .{ .id = 13, .guild = 5 };
    _ = s.apply(a, .{ .sons = .{ .guild = 5, .lista = de_novo } }, 0, 0);
    try t.expectEqual(@as(usize, 2), s.sons.items.len);
    try t.expectEqual(@as(Id, 13), s.sons.items[1].id);

    // O efeito com som pede para tocar; só com emoji, não.
    try t.expect(s.apply(a, .{ .efeito = .{ .user = 9, .channel = 50, .emoji = types.Reaction.init("🔥") } }, 0, 1000) == .nada);
    try t.expect(s.efeitos.vivo(1000));
    const d = s.apply(a, .{ .efeito = .{ .user = 9, .channel = 50, .som = 3, .volume = 0.5 } }, 0, 1000);
    try t.expectEqual(@as(Id, 3), d.tocar.som);
    s.limpar(a);
    try t.expectEqual(@as(usize, 0), s.sons.items.len);
    try t.expect(s.palcoDe(51) == null);
}

fn evTeste(id: Id, guild: Id, inicio: i64) eventos.Evento {
    return .{ .id = id, .guild = guild, .inicio_s = inicio, .nome = txt("ev") };
}

test "eventos: a lista, o interesse e o que sai" {
    const a = t.allocator;
    var s: Estado = .{};
    defer s.deinit(a);
    const l = try ca.alloc(eventos.Evento, 2);
    l[0] = evTeste(1, 5, 200);
    l[1] = evTeste(2, 5, 100);
    l[0].interessados = 3;
    l[0].contagem = true;
    l[1].contagem = true;
    _ = s.apply(a, .{ .eventos = .{ .guild = 5, .lista = l, .contagem = true } }, 7, 0);
    try t.expectEqual(Carga.pronto, s.eventos_carga.get(5).?);
    try t.expectEqual(@as(Id, 2), s.eventos.items[0].id);
    const meus = try ca.alloc(Id, 1);
    meus[0] = 1;
    _ = s.apply(a, .{ .meus = .{ .guild = 5, .lista = meus } }, 7, 0);
    try t.expectEqual(true, s.evento(1).?.meu_interesse.?);
    try t.expectEqual(false, s.evento(2).?.meu_interesse.?);
    // Alguém marcou interesse; depois nós tiramos (na hora, e o gateway confirma depois).
    _ = s.apply(a, .{ .interesse = .{ .guild = 5, .evento = 1, .user = 8, .add = true } }, 7, 0);
    try t.expectEqual(@as(u32, 4), s.evento(1).?.interessados);
    s.interesseLocal(1, false);
    try t.expectEqual(@as(u32, 3), s.evento(1).?.interessados);
    _ = s.apply(a, .{ .interesse = .{ .guild = 5, .evento = 1, .user = 7, .add = false } }, 7, 0);
    try t.expectEqual(@as(u32, 3), s.evento(1).?.interessados);
    // O gateway atualiza o evento sem contagem: ficam a contagem e o interesse.
    var up = evTeste(1, 5, 300);
    up.status = .ativo;
    _ = s.apply(a, .{ .evento = up }, 7, 0);
    try t.expectEqual(@as(u32, 3), s.evento(1).?.interessados);
    try t.expectEqual(false, s.evento(1).?.meu_interesse.?);
    // Ao vivo vai para cima.
    try t.expectEqual(@as(Id, 1), s.eventos.items[0].id);
    // Concluído sai.
    var fim = evTeste(1, 5, 300);
    fim.status = .concluido;
    _ = s.apply(a, .{ .evento = fim }, 7, 0);
    try t.expect(s.evento(1) == null);
    _ = s.apply(a, .{ .evento_fim = .{ .guild = 5, .id = 2 } }, 7, 0);
    try t.expectEqual(@as(usize, 0), s.eventos.items.len);
    // Saindo do servidor, nada dele fica.
    _ = s.apply(a, .{ .evento = evTeste(3, 6, 1) }, 7, 0);
    s.semServidor(a, 6, &.{});
    try t.expectEqual(@as(usize, 0), s.eventos.items.len);
}
