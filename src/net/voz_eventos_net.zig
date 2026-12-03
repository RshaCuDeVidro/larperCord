//! Voz e eventos no Discord de verdade (core/voz_eventos.zig): roda na thread da rede,
//! chamado pelo gateway de net/discord.zig (`g` é o `Gateway` de lá). Os pedidos são de
//! um clique (palco, tocar um som, reagir, o status do canal, o interesse e o formulário
//! de um evento) e a resposta volta com o mesmo `req`; o que muda chega depois pelo
//! gateway, como em qualquer cliente: VOICE_STATE_UPDATE, STAGE_INSTANCE_*,
//! VOICE_CHANNEL_EFFECT_SEND, VOICE_CHANNEL_STATUS_UPDATE, GUILD_SCHEDULED_EVENT_*.
//!
//! Os sons dos servidores vêm pelo op 31 (Request Soundboard Sounds), como o cliente
//! oficial pede ao abrir a mesa de sons: um pedido com todos os servidores, e um
//! SOUNDBOARD_SOUNDS de volta para cada um. Os padrão, pelo REST, uma vez.
const std = @import("std");
const c = @import("c");
const types = @import("../core/types.zig");
const ve = @import("../core/voz_eventos.zig");
const palco = @import("../core/palco.zig");
const sons = @import("../core/sons_discord.zig");
const efeitos = @import("../core/efeitos_voz.zig");
const eventos = @import("../core/eventos.zig");
const image_uri = @import("../core/image_uri.zig");
const servidor = @import("../core/servidor.zig");
const vj = @import("voz_eventos_json.zig");
const sj = @import("servidor_json.zig");
const conta_json = @import("conta_json.zig");
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

const alloc = std.heap.c_allocator;
const nowMs = @import("fake_gateway.zig").nowMs;

fn emit(g: anytype, e: ve.Event) void {
    g.emit(.{ .voz_eventos = e });
}

fn status16(s: c_long) u16 {
    return @intCast(std.math.clamp(s, 0, std.math.maxInt(u16)));
}

/// Como um pedido de mudança terminou (com o porquê que o Discord escreveu, se recusou).
fn feito(g: anytype, req: u32, acao: ve.Acao, resp: anytype) void {
    var f: ve.Feito = .{ .req = req, .acao = acao, .ok = resp.status >= 200 and resp.status < 300, .status = status16(resp.status) };
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    if (!f.ok) {
        f.code = sj.codeDe(resp.body.items);
        if (conta_json.refusal(arena.allocator(), resp.body.items, "")) |m| f.motivo = servidor.Motivo.de(m);
    } else if (resp.body.items.len > 0) {
        if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |v| {
            if (v == .object) f.id = j.id(j.get(v, "id")) orelse 0;
        } else |_| {}
    }
    emit(g, .{ .feito = f });
}

fn falhou(g: anytype, req: u32, acao: ve.Acao) void {
    emit(g, .{ .feito = .{ .req = req, .acao = acao, .ok = false } });
}

/// A resposta quando o pedido nem saiu (fila jogada fora, sem conexão).
pub fn dropped(cmd: ve.Cmd) ?ve.Event {
    return switch (cmd) {
        .sons => |x| if (x.padrao) .{ .sons = .{ .padrao = true, .ok = false } } else null,
        .eventos => |x| .{ .eventos = .{ .guild = x.guild, .contagem = true, .ok = false } },
        else => .{ .feito = .{ .req = cmd.reqDe(), .acao = cmd.acaoDe(), .ok = false } },
    };
}

/// Pede o op 31 dos servidores ainda não pedidos (`Gateway.sons_op31`).
pub const Op31 = struct {
    guilds: std.ArrayList(Id) = .empty,

    pub fn add(o: *Op31, list: []const Id) bool {
        var novo = false;
        for (list) |gid| if (std.mem.indexOfScalar(Id, o.guilds.items, gid) == null) {
            o.guilds.append(alloc, gid) catch return novo;
            novo = true;
        };
        return novo;
    }

    /// O payload (alocado) com todos os que esperam (null = nenhum). Quem manda esvazia
    /// com `sent` depois que saiu inteiro.
    pub fn payload(o: *const Op31) ?[]u8 {
        if (o.guilds.items.len == 0) return null;
        return vj.pedidoSons(alloc, o.guilds.items) catch null;
    }

    pub fn sent(o: *Op31) void {
        o.guilds.clearRetainingCapacity();
    }

    pub fn deinit(o: *Op31) void {
        o.guilds.deinit(alloc);
    }
};

/// Lê o arquivo (até 10 MB) como `data:` URI.
fn dataUri(path: [:0]const u8) ![]u8 {
    const mime = image_uri.mimeOf(path) orelse return error.BadImage;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return error.ReadFailed;
    defer c.SDL_free(data);
    if (size > image_uri.max_bytes) return error.TooBig;
    const bytes: [*]const u8 = @ptrCast(data);
    return image_uri.encode(alloc, mime, bytes[0..size]);
}

/// Quem libera o pedido é o `freeCommand` do gateway, depois daqui.
pub fn execute(g: anytype, cmd: ve.Cmd) void {
    var pb: [160]u8 = undefined;
    var bb: [256]u8 = undefined;
    switch (cmd) {
        .palco_eu => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/voice-states/@me", .{x.guild}) catch return falhou(g, x.req, .palco_voz);
            const body = palco.corpoEu(&bb, x.channel, x.mudanca, nowMs()) orelse return falhou(g, x.req, .palco_voz);
            var resp = g.request("PATCH", path, body) orelse return falhou(g, x.req, .palco_voz);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .palco_voz, &resp);
        },
        .palco_outro => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/voice-states/{d}", .{ x.guild, x.user }) catch return falhou(g, x.req, .palco_voz);
            const body = palco.corpoOutro(&bb, x.channel, x.suppress) orelse return falhou(g, x.req, .palco_voz);
            var resp = g.request("PATCH", path, body) orelse return falhou(g, x.req, .palco_voz);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .palco_voz, &resp);
        },
        .palco_iniciar => |x| {
            const body = palco.corpoIniciar(alloc, x.channel, x.tema, x.avisar, x.evento) catch return falhou(g, x.req, .palco_iniciar);
            defer alloc.free(body);
            var resp = g.request("POST", "/stage-instances", body) orelse return falhou(g, x.req, .palco_iniciar);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .palco_iniciar, &resp);
        },
        .palco_tema => |x| {
            const path = std.fmt.bufPrint(&pb, "/stage-instances/{d}", .{x.channel}) catch return falhou(g, x.req, .palco_tema);
            const body = palco.corpoTema(alloc, x.tema) catch return falhou(g, x.req, .palco_tema);
            defer alloc.free(body);
            var resp = g.request("PATCH", path, body) orelse return falhou(g, x.req, .palco_tema);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .palco_tema, &resp);
        },
        .palco_encerrar => |x| {
            const path = std.fmt.bufPrint(&pb, "/stage-instances/{d}", .{x.channel}) catch return falhou(g, x.req, .palco_encerrar);
            var resp = g.request("DELETE", path, null) orelse return falhou(g, x.req, .palco_encerrar);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .palco_encerrar, &resp);
        },
        .sons => |x| {
            if (x.padrao) padrao(g);
            if (x.guilds.len > 0 and g.sons_op31.add(x.guilds)) g.queueSons();
        },
        .tocar => |x| {
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/send-soundboard-sound", .{x.channel}) catch return falhou(g, x.req, .tocar);
            const body = sons.corpoTocar(&bb, &x.som) orelse return falhou(g, x.req, .tocar);
            var resp = g.request("POST", path, body) orelse return falhou(g, x.req, .tocar);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .tocar, &resp);
        },
        .efeito => |x| {
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/voice-channel-effects", .{x.channel}) catch return falhou(g, x.req, .efeito);
            const body = efeitos.corpo(&bb, &x.emoji) orelse return falhou(g, x.req, .efeito);
            var resp = g.request("POST", path, body) orelse return falhou(g, x.req, .efeito);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .efeito, &resp);
        },
        .status => |x| {
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/voice-status", .{x.channel}) catch return falhou(g, x.req, .status);
            const body = ve.corpoStatus(alloc, x.texto) catch return falhou(g, x.req, .status);
            defer alloc.free(body);
            var resp = g.request("PUT", path, body) orelse return falhou(g, x.req, .status);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .status, &resp);
        },
        .eventos => |x| listaEventos(g, x.guild),
        .interesse => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/scheduled-events/{d}/users/@me", .{ x.guild, x.evento }) catch return falhou(g, x.req, .interesse);
            var resp = g.request(if (x.on) "PUT" else "DELETE", path, if (x.on) "{}" else null) orelse return falhou(g, x.req, .interesse);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .interesse, &resp);
        },
        .salvar_evento => |x| {
            var imagem: ?[]u8 = null;
            defer if (imagem) |b| alloc.free(b);
            if (x.e.capa == .arquivo) imagem = dataUri(x.e.capa.arquivo) catch {
                emit(g, .{ .feito = .{ .req = x.req, .acao = .salvar_evento, .ok = false, .code = 50045 } });
                return;
            };
            const r = x.e.rascunho(imagem);
            const body = eventos.corpo(alloc, &r) catch return falhou(g, x.req, .salvar_evento);
            defer alloc.free(body);
            const path = (if (x.evento == 0)
                std.fmt.bufPrint(&pb, "/guilds/{d}/scheduled-events", .{x.guild})
            else
                std.fmt.bufPrint(&pb, "/guilds/{d}/scheduled-events/{d}", .{ x.guild, x.evento })) catch return falhou(g, x.req, .salvar_evento);
            var resp = g.request(if (x.evento == 0) "POST" else "PATCH", path, body) orelse return falhou(g, x.req, .salvar_evento);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .salvar_evento, &resp);
            // A resposta já é o evento como ficou (o GUILD_SCHEDULED_EVENT_* vem depois).
            if (resp.status >= 200 and resp.status < 300) eventoDaResposta(g, resp.body.items);
        },
        .status_evento => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/scheduled-events/{d}", .{ x.guild, x.evento }) catch return falhou(g, x.req, .status_evento);
            const body = eventos.corpoStatus(&bb, x.status) orelse return falhou(g, x.req, .status_evento);
            var resp = g.request("PATCH", path, body) orelse return falhou(g, x.req, .status_evento);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .status_evento, &resp);
            if (resp.status >= 200 and resp.status < 300) eventoDaResposta(g, resp.body.items);
        },
        .apagar_evento => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/scheduled-events/{d}", .{ x.guild, x.evento }) catch return falhou(g, x.req, .apagar_evento);
            var resp = g.request("DELETE", path, null) orelse return falhou(g, x.req, .apagar_evento);
            defer resp.body.deinit(alloc);
            feito(g, x.req, .apagar_evento, &resp);
            if (resp.status >= 200 and resp.status < 300) emit(g, .{ .evento_fim = .{ .guild = x.guild, .id = x.evento } });
        },
    }
}

fn eventoDaResposta(g: anytype, body: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return;
    if (vj.evento(v)) |e| emit(g, .{ .evento = e });
}

/// GET /soundboard-default-sounds (uma vez por sessão; quem pede de novo é o app, se falhou).
fn padrao(g: anytype) void {
    var resp = g.request("GET", "/soundboard-default-sounds", null) orelse return emit(g, .{ .sons = .{ .padrao = true, .ok = false } });
    defer resp.body.deinit(alloc);
    if (resp.status != 200) return emit(g, .{ .sons = .{ .padrao = true, .ok = false } });
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, .{ .sons = .{ .padrao = true, .ok = false } });
    const lista = vj.listaSons(v, 0) catch return emit(g, .{ .sons = .{ .padrao = true, .ok = false } });
    emit(g, .{ .sons = .{ .padrao = true, .lista = lista } });
}

/// A lista com a contagem e, logo depois, em quais temos interesse.
fn listaEventos(g: anytype, guild: Id) void {
    var pb: [160]u8 = undefined;
    const fail: ve.Event = .{ .eventos = .{ .guild = guild, .contagem = true, .ok = false } };
    const path = std.fmt.bufPrint(&pb, "/guilds/{d}/scheduled-events?with_user_count=true", .{guild}) catch return emit(g, fail);
    var resp = g.request("GET", path, null) orelse return emit(g, fail);
    defer resp.body.deinit(alloc);
    if (resp.status != 200) return emit(g, fail);
    {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, fail);
        const lista = vj.listaEventos(j.array(v), guild) catch return emit(g, fail);
        emit(g, .{ .eventos = .{ .guild = guild, .lista = lista, .contagem = true } });
    }
    const mp = std.fmt.bufPrint(&pb, "/users/@me/scheduled-events?guild_ids={d}", .{guild}) catch return;
    var mr = g.request("GET", mp, null) orelse return;
    defer mr.body.deinit(alloc);
    if (mr.status != 200) return;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), mr.body.items, .{}) catch return;
    const ids = vj.meus(j.array(v)) catch return;
    emit(g, .{ .meus = .{ .guild = guild, .lista = ids } });
}

// --- Gateway -------------------------------------------------------------------------

/// Os eventos do gateway desta parte. true = tratado aqui.
pub fn dispatch(g: anytype, t: []const u8, d: Value) bool {
    if (!std.mem.startsWith(u8, t, "STAGE_INSTANCE_") and !std.mem.startsWith(u8, t, "GUILD_SCHEDULED_EVENT_") and
        !std.mem.startsWith(u8, t, "GUILD_SOUNDBOARD_") and !std.mem.startsWith(u8, t, "SOUNDBOARD_SOUNDS") and
        !std.mem.startsWith(u8, t, "VOICE_CHANNEL_") and !std.mem.eql(u8, t, "CHANNEL_STATUSES")) return false;
    if (std.mem.eql(u8, t, "STAGE_INSTANCE_CREATE") or std.mem.eql(u8, t, "STAGE_INSTANCE_UPDATE")) {
        if (vj.instancia(d)) |p| emit(g, .{ .palco = p });
        return true;
    }
    if (std.mem.eql(u8, t, "STAGE_INSTANCE_DELETE")) {
        if (j.id(j.get(d, "channel_id"))) |ch| emit(g, .{ .palco_fim = .{ .guild = j.id(j.get(d, "guild_id")) orelse 0, .channel = ch } });
        return true;
    }
    if (std.mem.eql(u8, t, "VOICE_CHANNEL_EFFECT_SEND")) {
        if (vj.efeito(d)) |e| emit(g, .{ .efeito = e });
        return true;
    }
    if (std.mem.eql(u8, t, "VOICE_CHANNEL_STATUS_UPDATE")) {
        if (vj.status(d)) |s| emit(g, .{ .status = .{ .guild = s.guild, .channel = s.channel, .texto = s.texto } });
        return true;
    }
    if (std.mem.eql(u8, t, "CHANNEL_STATUSES")) {
        const gid = j.id(j.get(d, "guild_id")) orelse return true;
        const lista = vj.statuses(j.array(j.get(d, "channels"))) catch return true;
        emit(g, .{ .statuses = .{ .guild = gid, .lista = lista } });
        return true;
    }
    if (std.mem.eql(u8, t, "SOUNDBOARD_SOUNDS") or std.mem.eql(u8, t, "GUILD_SOUNDBOARD_SOUNDS_UPDATE")) {
        const gid = j.id(j.get(d, "guild_id")) orelse return true;
        const lista = vj.listaSons(d, gid) catch return true;
        emit(g, .{ .sons = .{ .guild = gid, .lista = lista } });
        return true;
    }
    if (std.mem.eql(u8, t, "GUILD_SOUNDBOARD_SOUND_CREATE") or std.mem.eql(u8, t, "GUILD_SOUNDBOARD_SOUND_UPDATE")) {
        if (vj.som(d, j.id(j.get(d, "guild_id")) orelse 0)) |s| emit(g, .{ .som = s });
        return true;
    }
    if (std.mem.eql(u8, t, "GUILD_SOUNDBOARD_SOUND_DELETE")) {
        if (j.id(j.get(d, "sound_id"))) |id| emit(g, .{ .som_fim = .{ .guild = j.id(j.get(d, "guild_id")) orelse 0, .id = id } });
        return true;
    }
    if (std.mem.eql(u8, t, "GUILD_SCHEDULED_EVENT_CREATE") or std.mem.eql(u8, t, "GUILD_SCHEDULED_EVENT_UPDATE")) {
        if (vj.evento(d)) |e| emit(g, .{ .evento = e });
        return true;
    }
    if (std.mem.eql(u8, t, "GUILD_SCHEDULED_EVENT_DELETE")) {
        if (j.id(j.get(d, "id"))) |id| emit(g, .{ .evento_fim = .{ .guild = j.id(j.get(d, "guild_id")) orelse 0, .id = id } });
        return true;
    }
    const add = std.mem.eql(u8, t, "GUILD_SCHEDULED_EVENT_USER_ADD");
    if (add or std.mem.eql(u8, t, "GUILD_SCHEDULED_EVENT_USER_REMOVE")) {
        if (vj.interesse(d, add)) |x| emit(g, .{ .interesse = .{ .guild = x.guild, .evento = x.evento, .user = x.user, .add = x.add } });
        return true;
    }
    // VOICE_CHANNEL_START_TIME_UPDATE e as exceções dos eventos seguem para o resto.
    return false;
}

/// O que um servidor traz no READY e no GUILD_CREATE: os palcos ao vivo, o status dos
/// canais, os eventos e, se vierem, os sons.
pub fn onGuild(g: anytype, gid: Id, gv: Value) void {
    if (instanciasDe(gid, gv)) |l| emit(g, .{ .palcos = .{ .guild = gid, .lista = l } });
    if (vj.statuses(j.array(j.get(gv, "channels")))) |l| emit(g, .{ .statuses = .{ .guild = gid, .lista = l } }) else |_| {}
    if (vj.listaEventos(j.array(j.get(gv, "guild_scheduled_events")), gid)) |l| emit(g, .{ .eventos = .{ .guild = gid, .lista = l } }) else |_| {}
    if (j.get(gv, "soundboard_sounds")) |sv| if (sv == .array) {
        if (vj.listaSons(sv, gid)) |l| emit(g, .{ .sons = .{ .guild = gid, .lista = l } }) else |_| {}
    };
}

fn instanciasDe(gid: Id, gv: Value) ?[]palco.Instancia {
    return vj.instancias(gid, j.array(j.get(gv, "stage_instances"))) catch null;
}

pub fn onReady(g: anytype, d: Value) void {
    for (j.array(j.get(d, "guilds"))) |gv| {
        const gid = j.id(j.get(gv, "id")) orelse continue;
        onGuild(g, gid, gv);
    }
}

/// CHANNEL_INFO (o op 43 pede `status` e `voice_start_time`): os status do servidor.
pub fn onChannelInfo(g: anytype, d: Value) void {
    const gid = j.id(j.get(d, "guild_id")) orelse return;
    const lista = vj.statuses(j.array(j.get(d, "channels"))) catch return;
    emit(g, .{ .statuses = .{ .guild = gid, .lista = lista } });
}
