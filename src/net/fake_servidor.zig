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
const automod = servidor.automod;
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
        .regras => |x| {
            semeia(x.guild);
            var out: std.ArrayList(automod.Regra) = .empty;
            for (regras_demo.items) |rd| if (rd.guild == x.guild) out.append(alloc, automod.copiar(alloc, &rd.r) catch continue) catch {};
            emit(g, .{ .regras = .{ .req = x.req, .guild = x.guild, .ok = true, .list = out.toOwnedSlice(alloc) catch &.{} } });
        },
        .salvar_regra => |x| {
            const p = (servidor.pedido(alloc, cmd) catch null) orelse return emit(g, .{ .feito = .{ .req = x.req, .ok = false } });
            defer p.deinit(alloc);
            guarda(p.metodo, p.caminho, p.corpo orelse "");
            semeia(x.guild);
            // Como o Discord: os limites de lá valem aqui também.
            const outras = blk: {
                var n: usize = 0;
                for (regras_demo.items) |rd| {
                    if (rd.guild == x.guild and rd.r.gatilho == x.regra.gatilho and rd.r.id != x.regra.id) n += 1;
                }
                break :blk n;
            };
            if (automod.validar(&x.regra, outras) != null) return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .status = 400, .code = 50035 } });
            var nova = automod.copiar(alloc, &x.regra) catch return emit(g, .{ .feito = .{ .req = x.req, .ok = false } });
            if (nova.id == 0) {
                nova.id = servidor.idDemo(x.req);
                nova.criador = me;
                regras_demo.append(alloc, .{ .guild = x.guild, .r = nova }) catch return nova.deinit(alloc);
                anota(x.guild, 140, nova.id, nova.nome);
            } else {
                var achou = false;
                for (regras_demo.items) |*rd| if (rd.r.id == nova.id) {
                    nova.criador = rd.r.criador;
                    rd.r.deinit(alloc);
                    rd.r = nova;
                    achou = true;
                    break;
                };
                if (!achou) nova.deinit(alloc);
                anota(x.guild, 141, x.regra.id, x.regra.nome);
            }
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 200, .id = if (x.regra.id == 0) servidor.idDemo(x.req) else x.regra.id } });
        },
        .ligar_regra => |x| {
            for (regras_demo.items) |*rd| if (rd.r.id == x.rule) {
                rd.r.ligada = x.on;
            };
            anota(x.guild, 141, x.rule, "");
            comum(g, cmd);
        },
        .apagar_regra => |x| {
            for (regras_demo.items, 0..) |rd, i| if (rd.r.id == x.rule) {
                rd.r.deinit(alloc);
                _ = regras_demo.orderedRemove(i);
                break;
            };
            anota(x.guild, 142, x.rule, "");
            comum(g, cmd);
        },
        .webhooks => |x| {
            semeiaWebhooks(x.guild);
            var out: std.ArrayList(servidor.Webhook) = .empty;
            for (webhooks_demo.items) |wd| if (wd.guild == x.guild) out.append(alloc, servidor.copiaWebhook(alloc, wd.w) catch continue) catch {};
            emit(g, .{ .webhooks = .{ .req = x.req, .guild = x.guild, .ok = true, .list = out.toOwnedSlice(alloc) catch &.{} } });
        },
        .criar_webhook => |x| {
            var pb: [64]u8 = undefined;
            guarda("POST", std.fmt.bufPrint(&pb, "/channels/{d}/webhooks", .{x.channel}) catch "", x.nome);
            const gid = guildDe(x.channel);
            semeiaWebhooks(gid);
            const id = servidor.idDemo(x.req);
            var tb: [40]u8 = undefined;
            const w: servidor.Webhook = .{ .id = id, .canal = x.channel, .nome = alloc.dupe(u8, x.nome) catch "", .autor = me, .token = alloc.dupe(u8, std.fmt.bufPrint(&tb, "demo-{d}", .{id}) catch "demo") catch null };
            webhooks_demo.append(alloc, .{ .guild = gid, .w = w }) catch {};
            anota(gid, 50, id, x.nome);
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 200, .id = id } });
        },
        .editar_webhook => |x| {
            var pb: [64]u8 = undefined;
            guarda("PATCH", std.fmt.bufPrint(&pb, "/webhooks/{d}", .{x.webhook}) catch "", x.nome orelse "");
            for (webhooks_demo.items) |*wd| if (wd.w.id == x.webhook) {
                if (x.nome) |n| {
                    if (wd.w.nome.len > 0) alloc.free(wd.w.nome);
                    wd.w.nome = alloc.dupe(u8, std.mem.trim(u8, n, " ")) catch "";
                }
                if (x.canal != 0) wd.w.canal = x.canal;
                if (x.avatar) |a| {
                    if (wd.w.avatar) |old| alloc.free(old);
                    wd.w.avatar = if (a.len == 0) null else std.fmt.allocPrint(alloc, "file://{s}", .{a}) catch null;
                }
                anota(wd.guild, 51, x.webhook, wd.w.nome);
            };
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 200 } });
        },
        .apagar_webhook => |x| {
            for (webhooks_demo.items, 0..) |wd, i| if (wd.w.id == x.webhook) {
                anota(wd.guild, 52, x.webhook, wd.w.nome);
                wd.w.deinit(alloc);
                _ = webhooks_demo.orderedRemove(i);
                break;
            };
            comum(g, cmd);
        },
        .integracoes => |x| {
            semeiaIntegracoes(x.guild);
            var out: std.ArrayList(servidor.Integracao) = .empty;
            for (integracoes_demo.items) |idm| if (idm.guild == x.guild) out.append(alloc, servidor.copiaIntegracao(alloc, idm.i) catch continue) catch {};
            emit(g, .{ .integracoes = .{ .req = x.req, .guild = x.guild, .ok = true, .list = out.toOwnedSlice(alloc) catch &.{} } });
        },
        .tirar_integracao => |x| {
            for (integracoes_demo.items, 0..) |idm, i| if (idm.i.id == x.integration) {
                anota(x.guild, 82, x.integration, idm.i.nome);
                idm.i.deinit(alloc);
                _ = integracoes_demo.orderedRemove(i);
                break;
            };
            comum(g, cmd);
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

// --- AutoMod, webhooks e integrações da demonstração ---------------------------------------

const RegraDemo = struct { guild: Id, r: automod.Regra };
var regras_demo: std.ArrayList(RegraDemo) = .empty;
const WebhookDemo = struct { guild: Id, w: servidor.Webhook };
var webhooks_demo: std.ArrayList(WebhookDemo) = .empty;
const IntegracaoDemo = struct { guild: Id, i: servidor.Integracao };
var integracoes_demo: std.ArrayList(IntegracaoDemo) = .empty;
/// Os servidores que já ganharam as listas de exemplo (bit por índice do servidor).
var semeado: u64 = 0;
var semeado_wh: u64 = 0;
var semeado_int: u64 = 0;

fn indice(guild: Id) ?u6 {
    if (guild < gw.guildId(0)) return null;
    const i = (guild - gw.guildId(0)) / 1000;
    return if (i < 64) @intCast(i) else null;
}

fn dupes(l: []const []const u8) []const []const u8 {
    const out = alloc.alloc([]const u8, l.len) catch return &.{};
    for (out, l) |*o, x| o.* = alloc.dupe(u8, x) catch "";
    return out;
}

/// Duas regras de exemplo: spam (ligada) e uma de palavras de golpe que avisa num canal.
fn semeia(guild: Id) void {
    const i = indice(guild) orelse return;
    if (semeado & (@as(u64, 1) << i) != 0) return;
    semeado |= @as(u64, 1) << i;
    const base = types.makeSnowflake(gw.nowMs() - 7 * 86_400_000, 0);
    const bloq = alloc.alloc(automod.Acao, 1) catch return;
    bloq[0] = .{ .tipo = .bloquear };
    regras_demo.append(alloc, .{ .guild = guild, .r = .{ .id = base + 1, .nome = alloc.dupe(u8, "Spam") catch "", .criador = 1001, .gatilho = .spam, .acoes = bloq } }) catch {};
    const acoes = alloc.alloc(automod.Acao, 2) catch return;
    acoes[0] = .{ .tipo = .bloquear, .texto = alloc.dupe(u8, "golpe não") catch "" };
    acoes[1] = .{ .tipo = .alerta, .canal = gw.channelId(i, 1) };
    regras_demo.append(alloc, .{ .guild = guild, .r = .{ .id = base + 2, .nome = alloc.dupe(u8, "Golpes") catch "", .criador = me, .gatilho = .palavras, .ligada = false, .palavras = dupes(&.{ "nitro de graça", "pix grátis", "steam gift" }), .acoes = acoes } }) catch {};
}

/// Um webhook de entrada e um de canal seguido.
fn semeiaWebhooks(guild: Id) void {
    const i = indice(guild) orelse return;
    if (semeado_wh & (@as(u64, 1) << i) != 0) return;
    semeado_wh |= @as(u64, 1) << i;
    const base = types.makeSnowflake(gw.nowMs() - 30 * 86_400_000, 0);
    webhooks_demo.append(alloc, .{ .guild = guild, .w = .{ .id = base + 10, .canal = gw.channelId(i, 11), .nome = alloc.dupe(u8, "Avisos do CI") catch "", .autor = me, .token = alloc.dupe(u8, "demo-ci") catch null } }) catch {};
    webhooks_demo.append(alloc, .{ .guild = guild, .w = .{ .id = base + 11, .tipo = 2, .canal = gw.channelId(i, 2), .nome = alloc.dupe(u8, "Zig #news") catch "", .autor = 1001, .origem_servidor = alloc.dupe(u8, "Zig") catch "", .origem_canal = alloc.dupe(u8, "news") catch "" } }) catch {};
}

/// O bot da demonstração e um canal do YouTube.
fn semeiaIntegracoes(guild: Id) void {
    const i = indice(guild) orelse return;
    if (semeado_int & (@as(u64, 1) << i) != 0) return;
    semeado_int |= @as(u64, 1) << i;
    const base = types.makeSnowflake(gw.nowMs() - 60 * 86_400_000, 0);
    integracoes_demo.append(alloc, .{ .guild = guild, .i = .{ .id = base + 20, .nome = alloc.dupe(u8, "zigbot") catch "", .tipo = alloc.dupe(u8, "discord") catch "", .conta = alloc.dupe(u8, "zigbot") catch "", .bot = gw.bot_user, .quem = me } }) catch {};
    integracoes_demo.append(alloc, .{ .guild = guild, .i = .{ .id = base + 21, .nome = alloc.dupe(u8, "larper streams") catch "", .tipo = alloc.dupe(u8, "youtube") catch "", .conta = alloc.dupe(u8, "larper streams") catch "", .ligada = false, .quem = 1001 } }) catch {};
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
