//! As configurações do servidor na demonstração (core/servidor.zig): responde como
//! o Discord e guarda o último pedido "mandado" para o QA conferir. Roda na thread
//! do gateway falso. O que muda no servidor (canal, cargo, emoji) o app já aplicou
//! no Store (app_servidor.zig), como o gateway de verdade avisaria; aqui ficam as
//! listas (convites, registro de auditoria) e o que o Store não guarda (NSFW, taxa
//! de bits e limite de um canal de voz).
const std = @import("std");
const sys = @import("../platform/sys.zig");
const types = @import("../core/types.zig");
const servidor = @import("../core/servidor.zig");
const InviteCode = @import("../core/links.zig").InviteCode;
const gw = @import("fake_gateway.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

pub const sent = struct {
    const A = sys.Atomic(u64);
    pub var pedidos: A = .init(0);
    /// O último pedido de mudança como sairia: "MÉTODO caminho\ncorpo".
    pub var ultimo: [512]u8 = undefined;
    pub var ultimo_len: std.atomic.Value(usize) = .init(0);

    pub fn texto() []const u8 {
        return ultimo[0..ultimo_len.load(.acquire)];
    }
};

fn guarda(metodo: []const u8, caminho: []const u8, corpo: []const u8) void {
    const line = std.fmt.bufPrint(&sent.ultimo, "{s} {s}\n{s}", .{ metodo, caminho, corpo }) catch sent.ultimo[0..0];
    sent.ultimo_len.store(line.len, .release);
    _ = sent.pedidos.fetchAdd(1, .release);
}

/// O que o editor de canal mostra e o Store não guarda.
var infos: std.AutoHashMapUnmanaged(Id, servidor.CanalInfo) = .empty;
/// Convites revogados nesta sessão.
var revogados: std.ArrayList(InviteCode) = .empty;
/// O que foi feito nesta sessão, para o registro de auditoria (o mais novo no fim).
const Feito = struct { id: Id, guild: Id, tipo: u16, alvo: Id, nome: [48]u8 = undefined, nome_len: u8 = 0 };
var feitos: std.ArrayList(Feito) = .empty;

const me: Id = 1000;

fn anota(guild: Id, tipo: u16, alvo: Id, nome: []const u8) void {
    var f: Feito = .{ .id = types.makeSnowflake(gw.nowMs(), feitos.items.len), .guild = guild, .tipo = tipo, .alvo = alvo };
    const n = servidor.ateCaracteres(nome, 16);
    @memcpy(f.nome[0..n.len], n);
    f.nome_len = @intCast(n.len);
    feitos.append(alloc, f) catch {};
}

fn guildDe(channel: Id) Id {
    // Os canais da demonstração moram logo depois do ID do servidor (fake_gateway.channelId).
    if (channel < gw.guildId(0)) return 0;
    return gw.guildId(@intCast((channel - gw.guildId(0)) / 1000));
}

fn emit(g: anytype, e: servidor.Event) void {
    g.emit(.{ .servidor = e });
}

pub fn execute(g: anytype, cmd: servidor.Cmd) void {
    defer servidor.freeCmd(alloc, cmd);
    switch (cmd) {
        .canal => |x| emit(g, .{ .canal = .{ .req = x.req, .channel = x.channel, .ok = true, .info = infos.get(x.channel) orelse .{} } }),
        .convites => |x| convites(g, x.req, x.guild),
        .auditoria => |x| auditoria(g, x.req, x.guild, x.before, x.user, x.tipo),
        // Quem subiu cada emoji: a demonstração não sabe (só quem gerencia mexe em todos).
        .expressoes => |x| emit(g, .{ .expressoes = .{ .req = x.req, .guild = x.guild, .figurinhas = x.figurinhas, .ok = true } }),
        .criar_emoji => |x| {
            guarda("POST", "/emojis", x.nome);
            anota(x.guild, 60, servidor.idDemo(x.req), x.nome);
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 201, .id = servidor.idDemo(x.req) } });
        },
        .criar_figurinha => |x| {
            guarda("POST", "/stickers", x.nome);
            anota(x.guild, 90, servidor.idDemo(x.req), x.nome);
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 201, .id = servidor.idDemo(x.req) } });
        },
        .criar_servidor => |x| {
            guarda("POST", "/guilds", x.nome);
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 201, .id = servidor.idDemo(x.req) } });
        },
        // O ícone em imagem (a conta de verdade lê o arquivo): como o Discord, aceita.
        .editar_cargo => |x| if (x.e.icone != null and x.e.icone.? == .imagem) {
            var pb: [96]u8 = undefined;
            guarda("PATCH", std.fmt.bufPrint(&pb, "/guilds/{d}/roles/{d}", .{ x.guild, x.role }) catch "", x.e.icone.?.imagem);
            anota(x.guild, 31, x.role, "");
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 200 } });
        } else comum(g, cmd),
        else => comum(g, cmd),
    }
}

/// Os pedidos que saem prontos de core/servidor.zig (`pedido`), anotados no registro.
fn comum(g: anytype, cmd: servidor.Cmd) void {
    const p = (servidor.pedido(alloc, cmd) catch null) orelse return emit(g, .{ .feito = .{ .req = cmd.reqDe(), .ok = false } });
    defer p.deinit(alloc);
    guarda(p.metodo, p.caminho, p.corpo orelse "");
    var id: Id = 0;
    switch (cmd) {
        .criar_canal => |x| {
            id = servidor.idDemo(x.req);
            anota(x.guild, 10, id, x.nome);
        },
        .editar_canal => |x| {
            var info = infos.get(x.channel) orelse servidor.CanalInfo{};
            if (x.e.nsfw) |v| info.nsfw = v;
            if (x.e.bitrate) |v| info.bitrate = v;
            if (x.e.limite) |v| info.limite = v;
            infos.put(alloc, x.channel, info) catch {};
            anota(guildDe(x.channel), 11, x.channel, x.e.nome orelse "");
        },
        .apagar_canal => |x| anota(guildDe(x.channel), 12, x.channel, ""),
        .permissao => |x| anota(guildDe(x.channel), 14, x.channel, ""),
        .tirar_permissao => |x| anota(guildDe(x.channel), 15, x.channel, ""),
        .criar_cargo => |x| {
            id = servidor.idDemo(x.req);
            anota(x.guild, 30, id, x.e.nome orelse "new role");
        },
        .editar_cargo => |x| anota(x.guild, 31, x.role, x.e.nome orelse ""),
        .apagar_cargo => |x| anota(x.guild, 32, x.role, ""),
        .posicoes => |x| anota(x.guild, 31, if (x.lista.len > 0) x.lista[0].id else 0, ""),
        .revogar_convite => |x| {
            revogados.append(alloc, x.code) catch {};
            anota(0, 42, 0, x.code.slice());
        },
        .renomear_emoji => |x| anota(x.guild, 61, x.emoji, x.nome),
        .apagar_emoji => |x| anota(x.guild, 62, x.emoji, ""),
        .editar_figurinha => |x| anota(x.guild, 91, x.sticker, x.nome),
        .apagar_figurinha => |x| anota(x.guild, 92, x.sticker, ""),
        .mover_canais => |x| if (x.lista.len > 0) anota(x.guild, 11, x.lista[0].id, ""),
        .sincronizar => |x| anota(guildDe(x.channel), 14, x.channel, ""),
        else => {},
    }
    emit(g, .{ .feito = .{ .req = cmd.reqDe(), .ok = true, .status = if (p.corpo != null) 200 else 204, .id = id } });
}

fn revogado(code: []const u8) bool {
    for (revogados.items) |r| if (std.mem.eql(u8, r.slice(), code)) return true;
    return false;
}

/// Dois convites por servidor: um sem prazo do ana.exe e um nosso que vence amanhã.
fn convites(g: anytype, req: u32, guild: Id) void {
    if (guild < gw.guildId(0)) return emit(g, .{ .convites = .{ .req = req, .guild = guild, .ok = false } });
    const gi: usize = @intCast((guild - gw.guildId(0)) / 1000);
    var codes: [2][16]u8 = undefined;
    const seeds = [_]servidor.Convite{
        .{ .code = InviteCode.init(std.fmt.bufPrint(&codes[0], "larper{d}", .{gi}) catch "larper"), .canal = gw.channelId(gi, 0), .autor = 1001, .usos = 12 },
        .{ .code = InviteCode.init(std.fmt.bufPrint(&codes[1], "q7Xk{d}", .{gi}) catch "q7Xk"), .canal = gw.channelId(gi, 0), .autor = me, .usos = 1, .max_usos = 5, .vence_s = @divTrunc(gw.nowMs(), 1000) + 86_400 },
    };
    var list: std.ArrayList(servidor.Convite) = .empty;
    for (seeds) |s| if (!revogado(s.code.slice())) list.append(alloc, s) catch {};
    emit(g, .{ .convites = .{ .req = req, .guild = guild, .ok = true, .list = list.toOwnedSlice(alloc) catch &.{} } });
}

/// O registro: o que foi feito nesta sessão (mais novo primeiro) e algumas linhas
/// de antes, com os filtros e a página (`before`) como o Discord.
fn auditoria(g: anytype, req: u32, guild: Id, before: Id, user: Id, tipo: u16) void {
    var out: std.ArrayList(servidor.Registro) = .empty;
    const base = types.makeSnowflake(gw.nowMs() - 3 * 86_400_000, 0);
    const seeds = [_]servidor.Registro{
        .{ .id = base + 5, .autor = me, .alvo = 1004, .tipo = 20 },
        .{ .id = base + 4, .autor = 1001, .alvo = 1003, .tipo = 25, .resumo = "+Mod" },
        .{ .id = base + 3, .autor = me, .alvo = 1011, .tipo = 22, .motivo = "spam" },
        .{ .id = base + 2, .autor = 1001, .alvo = guild + 902, .tipo = 31, .resumo = "color: 0 → 3447003" },
        .{ .id = base + 1, .autor = me, .alvo = guild + 1, .tipo = 10 },
    };
    var i = feitos.items.len;
    while (i > 0) {
        i -= 1;
        const f = feitos.items[i];
        if (f.guild != guild and f.guild != 0) continue;
        if (!passa(f.id, me, f.tipo, before, user, tipo)) continue;
        if (out.items.len == servidor.pagina_auditoria) break;
        out.append(alloc, .{ .id = f.id, .autor = me, .alvo = f.alvo, .tipo = f.tipo, .alvo_nome = if (f.nome_len > 0) alloc.dupe(u8, f.nome[0..f.nome_len]) catch "" else "" }) catch {};
    }
    for (seeds) |s| {
        if (out.items.len == servidor.pagina_auditoria) break;
        if (!passa(s.id, s.autor, s.tipo, before, user, tipo)) continue;
        var r = s;
        r.motivo = if (s.motivo.len > 0) alloc.dupe(u8, s.motivo) catch "" else "";
        r.resumo = if (s.resumo.len > 0) alloc.dupe(u8, s.resumo) catch "" else "";
        out.append(alloc, r) catch {};
    }
    const more = out.items.len == servidor.pagina_auditoria;
    emit(g, .{ .auditoria = .{ .req = req, .guild = guild, .ok = true, .list = out.toOwnedSlice(alloc) catch &.{}, .more = more } });
}

fn passa(id: Id, autor: Id, t: u16, before: Id, user: Id, tipo: u16) bool {
    if (before != 0 and id >= before) return false;
    if (user != 0 and autor != user) return false;
    return tipo == 0 or t == tipo;
}
