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
const geral = servidor.geral;
const com = servidor.comunidade;
const sons = servidor.sons;
const aj = @import("servidor_admin_json.zig");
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
        .config => |x| {
            const cfg = configDe(x.guild) orelse return emit(g, .{ .config = .{ .req = x.req, .guild = x.guild, .ok = false } });
            emit(g, .{ .config = .{ .req = x.req, .guild = x.guild, .ok = true, .cfg = cfg.* } });
        },
        .salvar_config => |x| {
            if (configDe(x.guild)) |cfg| {
                var novo = cfg.*;
                aplica(&novo, x.e);
                // Como o Discord: o que ele recusaria não muda nada.
                if (geral.validar(novo) != null) return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .status = 400, .code = 50035 } });
                cfg.* = novo;
            }
            anota(x.guild, 1, x.guild, "");
            comum(g, cmd);
        },
        .recurso => |x| {
            guarda("PATCH", "/guilds (features)", x.r.nome());
            if (configDe(x.guild)) |cfg| {
                if (x.on) cfg.recursos.insert(x.r) else cfg.recursos.remove(x.r);
            }
            anota(x.guild, 1, x.guild, "");
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 200 } });
        },
        .comunidade => |x| {
            guarda("PATCH", "/guilds (COMMUNITY)", "");
            if (!geral.falta(x.c).nada()) return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .status = 400, .code = 50035 } });
            if (configDe(x.guild)) |cfg| {
                cfg.recursos.insert(.comunidade);
                cfg.verificacao = x.c.verificacao;
                cfg.filtro = x.c.filtro;
                // "Criar um para mim": a demonstração usa os canais que já existem.
                const i = indice(x.guild) orelse 0;
                cfg.regras = if (x.c.regras == geral.criar_canal) gw.channelId(i, 1) else x.c.regras;
                cfg.novidades = if (x.c.novidades == geral.criar_canal) gw.channelId(i, 2) else x.c.novidades;
                if (x.c.so_mencoes) cfg.notificacoes = 1;
            }
            anota(x.guild, 1, x.guild, "");
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 200 } });
        },
        .mfa => |x| {
            if (configDe(x.guild)) |cfg| cfg.mfa = x.nivel;
            anota(x.guild, 1, x.guild, "");
            comum(g, cmd);
        },
        .pausas => |x| {
            if (configDe(x.guild)) |cfg| {
                cfg.convites_ate_s = if (x.convites_ate_s > x.agora_s) @min(x.convites_ate_s, x.agora_s + geral.max_pausa_s) else 0;
                cfg.dms_ate_s = if (x.dms_ate_s > x.agora_s) @min(x.dms_ate_s, x.agora_s + geral.max_pausa_s) else 0;
            }
            comum(g, cmd);
        },
        .widget => |x| {
            const wd = widgets.get(x.guild) orelse WidgetDemo{};
            emit(g, .{ .widget = .{ .req = x.req, .guild = x.guild, .ok = true, .on = wd.on, .canal = wd.canal } });
        },
        .salvar_widget => |x| {
            widgets.put(alloc, x.guild, .{ .on = x.on, .canal = x.canal }) catch {};
            anota(x.guild, 1, x.guild, "");
            comum(g, cmd);
        },
        .vanity => |x| {
            const cfg = configDe(x.guild) orelse return emit(g, .{ .vanity = .{ .req = x.req, .guild = x.guild, .ok = false } });
            if (!cfg.tem(.vanity)) return emit(g, .{ .vanity = .{ .req = x.req, .guild = x.guild, .ok = false } });
            emit(g, .{ .vanity = .{ .req = x.req, .guild = x.guild, .ok = true, .code = cfg.vanity, .usos = if (cfg.vanity.len > 0) 4 else 0 } });
        },
        .salvar_vanity => |x| {
            const cfg = configDe(x.guild) orelse return emit(g, .{ .feito = .{ .req = x.req, .ok = false } });
            // Sem o recurso, só dá para tirar.
            if (!cfg.tem(.vanity) and x.code.len > 0) return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .status = 403, .code = 50013 } });
            var low: [geral.max_vanity]u8 = undefined;
            const n = @min(x.code.len, low.len);
            for (x.code.slice()[0..n], 0..) |ch, k| low[k] = std.ascii.toLower(ch);
            cfg.vanity = InviteCode.init(low[0..n]);
            anota(x.guild, 1, x.guild, "");
            comum(g, cmd);
        },
        .modelos => |x| {
            var out: std.ArrayList(geral.Modelo) = .empty;
            for (modelos_demo.items) |md| if (md.guild == x.guild) {
                var m = md.m;
                m.nome = alloc.dupe(u8, md.m.nome) catch "";
                m.descricao = if (md.m.descricao.len > 0) alloc.dupe(u8, md.m.descricao) catch "" else "";
                out.append(alloc, m) catch m.deinit(alloc);
            };
            emit(g, .{ .modelos = .{ .req = x.req, .guild = x.guild, .ok = true, .list = out.toOwnedSlice(alloc) catch &.{} } });
        },
        .criar_modelo => |x| {
            for (modelos_demo.items) |md| if (md.guild == x.guild) return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .status = 400, .code = 30031 } });
            var cb: [16]u8 = undefined;
            const code = std.fmt.bufPrint(&cb, "demo{d}", .{x.req}) catch "demo";
            modelos_demo.append(alloc, .{ .guild = x.guild, .m = .{
                .code = InviteCode.init(code),
                .nome = alloc.dupe(u8, std.mem.trim(u8, x.nome, " \t\r\n")) catch "",
                .descricao = if (std.mem.trim(u8, x.descricao, " \t\r\n").len > 0) alloc.dupe(u8, std.mem.trim(u8, x.descricao, " \t\r\n")) catch "" else "",
                .criador = me,
                .atualizado_s = @divTrunc(gw.nowMs(), 1000),
            } }) catch {};
            comum(g, cmd);
        },
        .sincronizar_modelo => |x| {
            for (modelos_demo.items) |*md| if (md.guild == x.guild and std.mem.eql(u8, md.m.code.slice(), x.code.slice())) {
                md.m.desatualizado = false;
                md.m.atualizado_s = @divTrunc(gw.nowMs(), 1000);
            };
            comum(g, cmd);
        },
        .apagar_modelo => |x| {
            for (modelos_demo.items, 0..) |md, k| if (md.guild == x.guild and std.mem.eql(u8, md.m.code.slice(), x.code.slice())) {
                md.m.deinit(alloc);
                _ = modelos_demo.orderedRemove(k);
                break;
            };
            comum(g, cmd);
        },
        .membros => |x| membrosDemo(g, x.req, x.guild, &x.busca),
        .cargo_membro => |x| {
            anota(x.guild, 25, x.user, "");
            comum(g, cmd);
        },
        .contar_poda, .podar => {
            const p = (servidor.pedido(alloc, cmd) catch null) orelse return emit(g, .{ .poda = .{ .f = .{ .req = cmd.reqDe(), .ok = false } } });
            defer p.deinit(alloc);
            guarda(p.metodo, p.caminho, p.corpo orelse "");
            // Ninguém some de verdade na demonstração: a conta cresce com os dias.
            const dias: u32 = switch (cmd) {
                inline .contar_poda, .podar => |y| y.dias,
                else => 0,
            };
            if (cmd == .podar) anota(cmd.podar.guild, 21, 0, "");
            emit(g, .{ .poda = .{ .f = .{ .req = cmd.reqDe(), .ok = true, .status = 200 }, .quantos = if (dias >= 30) 2 else if (dias >= 7) 1 else 0 } });
        },
        .tela, .triagem, .onboarding => leCorpo(g, cmd),
        .salvar_tela => |x| salvaCorpo(g, cmd, x.guild, 0, x.corpo, 1),
        .salvar_triagem => |x| salvaCorpo(g, cmd, x.guild, 1, x.corpo, 1),
        .salvar_onboarding => |x| salvaCorpo(g, cmd, x.guild, 2, x.corpo, 167),
        .sons => |x| {
            semeiaSons(x.guild);
            var out: std.ArrayList(sons.Som) = .empty;
            for (sons_demo.items) |sd| if (sd.guild == x.guild) {
                var c = sd.s;
                c.nome = alloc.dupe(u8, sd.s.nome) catch "";
                c.emoji = if (sd.s.emoji.len > 0) alloc.dupe(u8, sd.s.emoji) catch "" else "";
                out.append(alloc, c) catch c.deinit(alloc);
            };
            emit(g, .{ .sons = .{ .req = x.req, .guild = x.guild, .ok = true, .list = out.toOwnedSlice(alloc) catch &.{} } });
        },
        .criar_som => |x| {
            guarda("POST", "/soundboard-sounds", x.nome);
            semeiaSons(x.guild);
            const id = servidor.idDemo(x.req);
            const em = std.mem.trim(u8, x.emoji, " \t\r\n");
            sons_demo.append(alloc, .{ .guild = x.guild, .s = .{ .id = id, .nome = alloc.dupe(u8, std.mem.trim(u8, x.nome, " \t\r\n")) catch "", .volume = std.math.clamp(x.volume, 0, 1), .emoji = if (em.len > 0) alloc.dupe(u8, em) catch "" else "", .autor = me } }) catch {};
            anota(x.guild, 130, id, x.nome);
            emit(g, .{ .feito = .{ .req = x.req, .ok = true, .status = 201, .id = id } });
        },
        .editar_som => |x| {
            for (sons_demo.items) |*sd| if (sd.s.id == x.som) {
                if (sd.s.nome.len > 0) alloc.free(sd.s.nome);
                sd.s.nome = alloc.dupe(u8, std.mem.trim(u8, x.nome, " \t\r\n")) catch "";
                sd.s.volume = std.math.clamp(x.volume, 0, 1);
                const em = std.mem.trim(u8, x.emoji, " \t\r\n");
                if (sd.s.emoji.len > 0) alloc.free(sd.s.emoji);
                sd.s.emoji = if (em.len > 0) alloc.dupe(u8, em) catch "" else "";
                if (em.len > 0) sd.s.emoji_id = 0 else sd.s.emoji_id = x.emoji_id;
            };
            anota(x.guild, 131, x.som, x.nome);
            comum(g, cmd);
        },
        .apagar_som => |x| {
            for (sons_demo.items, 0..) |sd, k| if (sd.s.id == x.som) {
                sd.s.deinit(alloc);
                _ = sons_demo.orderedRemove(k);
                break;
            };
            anota(x.guild, 132, x.som, "");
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

// --- Visão geral, segurança, comunidade, membros e sons da demonstração ------------------

var configs: std.AutoHashMapUnmanaged(Id, geral.Config) = .empty;
const WidgetDemo = struct { on: bool = false, canal: Id = 0 };
var widgets: std.AutoHashMapUnmanaged(Id, WidgetDemo) = .empty;
const ModeloDemo = struct { guild: Id, m: geral.Modelo };
var modelos_demo: std.ArrayList(ModeloDemo) = .empty;
/// O último corpo salvo da tela de boas-vindas (0), da triagem (1) e das boas-vindas com
/// perguntas (2) de cada servidor: o GET devolve e a leitura passa pelo mesmo
/// net/servidor_admin_json.zig do Discord de verdade.
var corpos: std.AutoHashMapUnmanaged(u64, []u8) = .empty;
const SomDemo = struct { guild: Id, s: sons.Som };
var sons_demo: std.ArrayList(SomDemo) = .empty;
var semeado_sons: u64 = 0;

/// O servidor como o GET /guilds/{id} da demonstração: o nosso (o primeiro) sem impulso,
/// os outros no nível do índice; o de nível 3 com link personalizado.
fn configDe(guild: Id) ?*geral.Config {
    const gop = configs.getOrPut(alloc, guild) catch return null;
    if (!gop.found_existing) {
        const i: usize = indice(guild) orelse 0;
        var c: geral.Config = .{ .guild = guild, .dono = if (i == 0) me else 1001, .verificacao = 1, .filtro = 1, .sistema = gw.channelId(i, 4), .afk = gw.channelId(i, 15), .afk_s = 300, .nivel = @intCast(i % 4) };
        if (i % 4 == 3) {
            c.recursos.insert(.vanity);
            c.vanity = InviteCode.init("larper");
        }
        gop.value_ptr.* = c;
    }
    return gop.value_ptr;
}

fn aplica(c: *geral.Config, e: geral.Edicao) void {
    if (e.notificacoes) |v| c.notificacoes = v;
    if (e.sistema) |v| c.sistema = v;
    if (e.sistema_flags) |v| c.sistema_flags = v;
    if (e.afk) |v| c.afk = v;
    if (e.afk_s) |v| c.afk_s = v;
    if (e.barra_impulso) |v| c.barra_impulso = v;
    if (e.verificacao) |v| c.verificacao = v;
    if (e.filtro) |v| c.filtro = v;
    if (e.regras) |v| c.regras = v;
    if (e.novidades) |v| c.novidades = v;
    if (e.alertas) |v| c.alertas = v;
}

/// A busca de membros: quem é do servidor, pelo nome (pedaço, sem diferenciar maiúsculas)
/// ou pelo ID, pelo cargo, na ordem de entrada, com as páginas como o Discord.
fn membrosDemo(g: anytype, req: u32, guild: Id, b: *const servidor.membros.Busca) void {
    const gi: usize = indice(guild) orelse return emit(g, .{ .membros = .{ .req = req, .guild = guild, .ok = false } });
    const role_ids = [_]Id{ guild + 901, guild + 902, guild + 903 };
    var out: std.ArrayList(servidor.membros.Membro) = .empty;
    const base_ms = gw.nowMs() - 400 * 86_400_000;
    const tx = b.texto();
    var achados: [gw.n_usuarios_demo]struct { m: gw.MembroDemo, ms: i64 } = undefined;
    var n: usize = 0;
    for (0..gw.n_usuarios_demo) |k| {
        const md = g.membroDemo(gi, k) orelse continue;
        // Quem entrou: um por semana, o dono primeiro.
        const ms = base_ms + @as(i64, @intCast(md.id - me)) * 7 * 86_400_000;
        if (tx.len > 0) {
            const por_id = servidor.membros.pareceId(tx);
            if (por_id) |uid| {
                if (uid != md.id) continue;
            } else if (std.ascii.findIgnoreCase(md.nome, tx) == null) continue;
        }
        if (b.cargo != 0) {
            const tem = b.cargo == role_ids[2] or (md.rank < 2 and b.cargo == role_ids[md.rank]);
            if (!tem) continue;
        }
        achados[n] = .{ .m = md, .ms = ms };
        n += 1;
    }
    const total = n;
    // A ordem (recentes primeiro, ou antigos) e a página depois do cursor.
    if (b.ordem == .recentes) std.mem.reverse(@TypeOf(achados[0]), achados[0..n]);
    var veio: usize = 0;
    for (achados[0..n]) |a| {
        if (b.depois) |c| {
            const passou = if (b.ordem == .recentes) a.ms < c.entrou_ms else a.ms > c.entrou_ms;
            if (!passou) continue;
        }
        if (veio == std.math.clamp(b.limite, 1, 1000)) break;
        const cargos = alloc.alloc(Id, if (a.m.rank < 2) 2 else 1) catch continue;
        if (a.m.rank < 2) {
            cargos[0] = role_ids[a.m.rank];
            cargos[1] = role_ids[2];
        } else cargos[0] = role_ids[2];
        // O nome de usuário, como o perfil da demonstração (net/fake_gateway.zig demoProfile).
        const usuario = std.fmt.allocPrint(alloc, "{s}_{d}", .{ a.m.nome, a.m.id % 100 }) catch "";
        out.append(alloc, .{ .id = a.m.id, .entrou_ms = a.ms, .cargos = cargos, .usuario = usuario }) catch {
            alloc.free(cargos);
            if (usuario.len > 0) alloc.free(usuario);
        };
        veio += 1;
    }
    emit(g, .{ .membros = .{ .req = req, .guild = guild, .ok = true, .list = out.toOwnedSlice(alloc) catch &.{}, .veio = veio, .total = @intCast(total) } });
}

fn leCorpo(g: anytype, cmd: servidor.Cmd) void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    switch (cmd) {
        .tela => |x| {
            // Sem nada salvo, o servidor de demonstração com a tela de boas-vindas devolve a dele.
            var db: [1536]u8 = undefined;
            const demo = if (x.guild == gw.guildId(gw.boas_vindas_guild)) gw.telaBoasVindas(&db) else "{}";
            const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), corpos.get(x.guild * 4 + 0) orelse demo, .{}) catch return emit(g, .{ .tela = .{ .req = x.req, .guild = x.guild, .ok = false } });
            const tl = alloc.create(com.Tela) catch return emit(g, .{ .tela = .{ .req = x.req, .guild = x.guild, .ok = false } });
            tl.* = aj.tela(v);
            emit(g, .{ .tela = .{ .req = x.req, .guild = x.guild, .ok = true, .tela = tl } });
        },
        .triagem => |x| {
            const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), corpos.get(x.guild * 4 + 1) orelse "{}", .{}) catch return emit(g, .{ .triagem = .{ .req = x.req, .guild = x.guild, .ok = false } });
            const ligada = if (configDe(x.guild)) |c| c.tem(.triagem) else false;
            const f = aj.triagem(alloc, v, ligada) catch return emit(g, .{ .triagem = .{ .req = x.req, .guild = x.guild, .ok = false } });
            emit(g, .{ .triagem = .{ .req = x.req, .guild = x.guild, .ok = true, .form = f } });
        },
        .onboarding => |x| {
            const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), corpos.get(x.guild * 4 + 2) orelse "{}", .{}) catch return emit(g, .{ .onboarding = .{ .req = x.req, .guild = x.guild, .ok = false } });
            const ob = alloc.create(com.Onboarding) catch return emit(g, .{ .onboarding = .{ .req = x.req, .guild = x.guild, .ok = false } });
            ob.* = aj.onboarding(alloc, v) catch {
                alloc.destroy(ob);
                return emit(g, .{ .onboarding = .{ .req = x.req, .guild = x.guild, .ok = false } });
            };
            emit(g, .{ .onboarding = .{ .req = x.req, .guild = x.guild, .ok = true, .ob = ob } });
        },
        else => {},
    }
}

/// Guarda o corpo (para o GET devolver) e, na tela e na triagem, o recurso que o
/// `enabled` liga no Discord.
fn salvaCorpo(g: anytype, cmd: servidor.Cmd, guild: Id, tipo: u64, corpo: []const u8, acao: u16) void {
    const copia = alloc.dupe(u8, corpo) catch return emit(g, .{ .feito = .{ .req = cmd.reqDe(), .ok = false } });
    const gop = corpos.getOrPut(alloc, guild * 4 + tipo) catch {
        alloc.free(copia);
        return emit(g, .{ .feito = .{ .req = cmd.reqDe(), .ok = false } });
    };
    if (gop.found_existing) alloc.free(gop.value_ptr.*);
    gop.value_ptr.* = copia;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    if (std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), corpo, .{})) |v| {
        const on = if (v == .object) if (v.object.get("enabled")) |e| e == .bool and e.bool else false else false;
        if (configDe(guild)) |c| switch (tipo) {
            0 => if (on) c.recursos.insert(.tela_boas_vindas) else c.recursos.remove(.tela_boas_vindas),
            1 => if (on) c.recursos.insert(.triagem) else c.recursos.remove(.triagem),
            else => if (on) c.recursos.insert(.onboarding) else c.recursos.remove(.onboarding),
        };
    } else |_| {}
    anota(guild, acao, guild, "");
    comum(g, cmd);
}

/// Dois sons de exemplo por servidor.
fn semeiaSons(guild: Id) void {
    const i = indice(guild) orelse return;
    if (semeado_sons & (@as(u64, 1) << i) != 0) return;
    semeado_sons |= @as(u64, 1) << i;
    const base = types.makeSnowflake(gw.nowMs() - 20 * 86_400_000, 0);
    sons_demo.append(alloc, .{ .guild = guild, .s = .{ .id = base + 30, .nome = alloc.dupe(u8, "Buzina") catch "", .volume = 0.8, .emoji = alloc.dupe(u8, "📯") catch "", .autor = me } }) catch {};
    sons_demo.append(alloc, .{ .guild = guild, .s = .{ .id = base + 31, .nome = alloc.dupe(u8, "Palmas") catch "", .volume = 1, .emoji = alloc.dupe(u8, "👏") catch "", .autor = 1001 } }) catch {};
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
    const en = @import("../ui/i18n.zig").en();
    const M = @import("../core/auditoria.zig").Mudanca;
    // Os cartões do registro com o que cada um mostra: cargos dados e tirados, o status do
    // canal de voz, campos com antes e depois, permissões, contagens e motivos. Os IDs são
    // os da demonstração (fake_gateway.zig): canais `guild + 1 + i`, cargos `guild + 901…903`.
    const cargos = [_]M{
        .{ .tipo = .cargo_mais, .novo = if (en) "Moderators" else "Moderação", .tem_novo = true, .cargo = guild + 902 },
        .{ .tipo = .cargo_menos, .novo = if (en) "Members" else "Membros", .tem_novo = true, .cargo = guild + 903 },
    };
    const cor = [_]M{
        .{ .chave = "color", .velho = "#000000", .novo = "#3ba55c", .tem_velho = true, .tem_novo = true },
        .{ .chave = "hoist", .velho = "false", .novo = "true", .tem_velho = true, .tem_novo = true },
        .{ .chave = "permissions", .velho = "104324673", .novo = "1099780063297", .tem_velho = true, .tem_novo = true },
    };
    const canal = [_]M{
        .{ .chave = "name", .velho = "papo", .novo = if (en) "general" else "geral", .tem_velho = true, .tem_novo = true },
        .{ .chave = "rate_limit_per_user", .velho = "0", .novo = "10", .tem_velho = true, .tem_novo = true },
        .{ .chave = "nsfw", .velho = "true", .novo = "false", .tem_velho = true, .tem_novo = true },
    };
    const status = [_]M{
        .{ .chave = "status", .novo = if (en) "ranked 2\u{FE0F}\u{20E3}v2\u{FE0F}\u{20E3} 🇧🇷" else "rankeada 2\u{FE0F}\u{20E3}v2\u{FE0F}\u{20E3} 🇧🇷", .tem_novo = true },
    };
    const seeds = [_]servidor.Registro{
        .{ .id = base + 9, .autor = 1001, .alvo = guild + 15, .tipo = 192, .mudancas = &status },
        .{ .id = base + 8, .autor = me, .tipo = 27, .quantos = 1 },
        .{ .id = base + 7, .autor = 1001, .alvo = 1006, .tipo = 72, .quantos = 3, .canal = guild + 6 },
        .{ .id = base + 6, .autor = me, .alvo = guild + 5, .tipo = 11, .mudancas = &canal },
        .{ .id = base + 5, .autor = me, .alvo = 1004, .tipo = 20 },
        .{ .id = base + 4, .autor = 1001, .alvo = 1003, .tipo = 25, .resumo = "+Mod", .mudancas = &cargos },
        .{ .id = base + 3, .autor = me, .alvo = 1011, .tipo = 22, .motivo = "spam" },
        .{ .id = base + 2, .autor = 1001, .alvo = guild + 902, .tipo = 31, .resumo = "color: 0 → 3447003", .mudancas = &cor },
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
        r.mudancas = if (s.mudancas.len > 0) @import("../core/auditoria.zig").dupe(alloc, s.mudancas) catch &.{} else &.{};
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
