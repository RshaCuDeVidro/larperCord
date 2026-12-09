//! As configurações do servidor, do lado do app (core/servidor.zig): manda os
//! cliques para a rede e entrega as respostas à tela (ui/servidor.zig). Na
//! demonstração, o que o Discord mandaria pelo gateway depois de uma mudança
//! (CHANNEL_UPDATE, GUILD_ROLE_UPDATE, GUILD_EMOJIS_UPDATE…) entra no Store
//! aqui mesmo, na hora; o gateway falso só responde (net/fake_servidor.zig).
const std = @import("std");
const App = @import("app.zig").App;
const servidor = @import("core/servidor.zig");
const types = @import("core/types.zig");
const stickers = @import("core/stickers.zig");
const i18n = @import("ui/i18n.zig");
const ui = @import("ui/servidor.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

const ca = std.heap.c_allocator;

pub fn handle(app: *App, cmd: servidor.Cmd) void {
    if (app.net == .none) return servidor.freeCmd(ca, cmd);
    // Mover canais aparece na hora, também na conta de verdade; volta se o Discord recusar.
    if (cmd == .mover_canais) antecipa(app, cmd.mover_canais);
    if (app.store.demo) demo(app, cmd) catch {};
    app.cmd(.{ .servidor = cmd });
}

// --- Mover canais: na hora, e de volta se não der --------------------------------------

/// Como cada canal estava antes de um `mover_canais` ainda sem resposta.
const Antes = struct { id: Id, pos: u16, parent: ?Id };
const Pendente = struct { req: u32, guild: Id, antes: []Antes, n: usize };
var pendentes: std.ArrayList(Pendente) = .empty;

fn antecipa(app: *App, x: anytype) void {
    const s = &app.store;
    const antes = ca.alloc(Antes, x.lista.len) catch return;
    var n: usize = 0;
    for (x.lista) |m| if (s.channel(m.id)) |cs| {
        antes[n] = .{ .id = m.id, .pos = cs.info.position, .parent = cs.info.parent };
        n += 1;
        cs.info.position = @intCast(std.math.clamp(m.pos, 0, 65535));
        if (m.muda_pai) cs.info.parent = if (m.pai == 0) null else m.pai;
    };
    pendentes.append(ca, .{ .req = x.req, .guild = x.guild, .antes = antes, .n = n }) catch {
        ca.free(antes);
        return;
    };
    s.sortGuildChannels(x.guild);
}

/// A resposta de um `mover_canais`: deu certo, esquece o antes; não deu, volta a ele.
fn resolve(app: *App, f: servidor.Feito) bool {
    const i = for (pendentes.items, 0..) |p, k| {
        if (p.req == f.req) break k;
    } else return false;
    const p = pendentes.orderedRemove(i);
    defer ca.free(p.antes);
    if (f.ok) return true;
    for (p.antes[0..p.n]) |a| if (app.store.channel(a.id)) |cs| {
        cs.info.position = a.pos;
        cs.info.parent = a.parent;
    };
    app.store.sortGuildChannels(p.guild);
    const e = servidor.erro(f.status, f.code);
    app.st.showToast(nowMs(), true, "o canal voltou para onde estava: {s}", "the channel went back where it was: {s}", .{i18n.tr(e.pt, e.en)});
    return true;
}

pub fn onEvent(app: *App, e: servidor.Event) void {
    if (e == .feito and resolve(app, e.feito)) return;
    if (ui.delivered(&app.st, &app.store, e, nowMs())) |gid| {
        // Servidor novo: abre assim que ele existir (o GUILD_CREATE pode vir depois).
        if (app.store.guild(gid) != null) app.handle(.{ .select_guild = gid }) else @import("ui/invites.zig").pending_guild = gid;
    }
}

// --- Demonstração ---------------------------------------------------------------------

fn apply(app: *App, e: @import("core/event.zig").Event) void {
    app.store.apply(e, nowMs()) catch {};
}

fn copiaCargo(r: types.Role) !types.Role {
    var n = r;
    n.name = try ca.dupe(u8, r.name);
    n.icon = if (r.icon) |x| try ca.dupe(u8, x) else null;
    n.emoji = if (r.emoji) |x| try ca.dupe(u8, x) else null;
    return n;
}

fn copiaExcecoes(s: anytype, channel: Id, de: []const types.Overwrite) !void {
    const cs = s.channel(channel) orelse return;
    const nova: []types.Overwrite = if (de.len > 0) try ca.dupe(types.Overwrite, de) else &.{};
    if (cs.info.overwrites.len > 0) ca.free(cs.info.overwrites);
    cs.info.overwrites = nova;
    s.rev +%= 1;
}

fn demo(app: *App, cmd: servidor.Cmd) !void {
    const s = &app.store;
    switch (cmd) {
        .criar_canal => |x| {
            var pos: u16 = 0;
            for (s.channelsOf(x.guild)) |id| if (s.channel(id)) |cs| {
                pos = @max(pos, cs.info.position +| 1);
            };
            const kind: types.ChannelKind = switch (x.tipo) {
                .texto, .anuncios => .text,
                .voz => .voice,
                .categoria => .category,
                .forum => .forum,
            };
            apply(app, .{ .channel_upsert = .{
                .id = servidor.idDemo(x.req),
                .guild = x.guild,
                .parent = if (x.parent != 0 and x.tipo != .categoria) x.parent else null,
                .kind = kind,
                .name = try ca.dupe(u8, x.nome),
                .position = pos,
            } });
        },
        .editar_canal => |x| if (s.channel(x.channel)) |cs| {
            if (x.e.nome) |v| {
                const n = try ca.dupe(u8, v);
                ca.free(cs.info.name);
                cs.info.name = n;
            }
            if (x.e.topico) |v| {
                const n = try ca.dupe(u8, v);
                ca.free(cs.info.topic);
                cs.info.topic = n;
            }
            if (x.e.modo_lento) |v| cs.info.rate_limit_per_user = v;
            if (x.e.limite) |v| cs.info.user_limit = @min(v, 99);
            s.rev +%= 1;
        },
        .apagar_canal => |x| apply(app, .{ .channel_delete = x.channel }),
        .permissao => |x| if (s.channel(x.channel)) |cs| {
            const old = cs.info.overwrites;
            for (old, 0..) |o, i| if (o.id == x.alvo) {
                @constCast(old)[i] = .{ .id = o.id, .member = x.membro, .allow = x.allow, .deny = x.deny };
                s.rev +%= 1;
                return;
            };
            const list = try ca.alloc(types.Overwrite, old.len + 1);
            @memcpy(list[0..old.len], old);
            list[old.len] = .{ .id = x.alvo, .member = x.membro, .allow = x.allow, .deny = x.deny };
            if (old.len > 0) ca.free(old);
            cs.info.overwrites = list;
            s.rev +%= 1;
        },
        .tirar_permissao => |x| if (s.channel(x.channel)) |cs| {
            const old = cs.info.overwrites;
            const at = for (old, 0..) |o, i| {
                if (o.id == x.alvo) break i;
            } else return;
            if (old.len == 1) {
                ca.free(old);
                cs.info.overwrites = &.{};
            } else {
                const list = try ca.alloc(types.Overwrite, old.len - 1);
                @memcpy(list[0..at], old[0..at]);
                @memcpy(list[at..], old[at + 1 ..]);
                ca.free(old);
                cs.info.overwrites = list;
            }
            s.rev +%= 1;
        },
        .criar_cargo => |x| {
            // Como o Discord: o cargo novo entra logo acima do @everyone e os outros sobem.
            var list: std.ArrayList(types.Role) = .empty;
            var it = s.roles.valueIterator();
            while (it.next()) |r| if (r.guild == x.guild and r.id != x.guild and r.position >= 1) {
                var n = try copiaCargo(r.*);
                n.position += 1;
                try list.append(ca, n);
            };
            const base = s.roles.get(x.guild);
            try list.append(ca, .{
                .id = servidor.idDemo(x.req),
                .guild = x.guild,
                .name = try ca.dupe(u8, x.e.nome orelse "new role"),
                .color = x.e.cor orelse 0,
                .position = 1,
                .permissions = x.e.permissoes orelse (if (base) |b| b.permissions else 0),
                .mentionable = x.e.mencionavel orelse false,
                .hoist = x.e.separado orelse false,
            });
            apply(app, .{ .roles = .{ .guild = x.guild, .roles = try list.toOwnedSlice(ca) } });
        },
        .editar_cargo => |x| if (s.roles.get(x.role)) |r| {
            var n = try copiaCargo(r);
            if (x.e.nome) |v| {
                ca.free(n.name);
                n.name = try ca.dupe(u8, v);
            }
            // O ícone: na demonstração, a imagem é o próprio arquivo (o cache lê `file://`).
            if (x.e.icone) |ic| {
                if (n.icon) |t| ca.free(t);
                if (n.emoji) |t| ca.free(t);
                n.icon = null;
                n.emoji = null;
                switch (ic) {
                    .tirar => {},
                    .emoji => |t| n.emoji = try ca.dupe(u8, std.mem.trim(u8, t, " \t\r\n")),
                    .imagem => |path| n.icon = try std.fmt.allocPrint(ca, "file://{s}", .{path}),
                }
            }
            if (x.e.cor) |v| n.color = v;
            // O degradê: o GUILD_ROLE_UPDATE traria o `colors` assim.
            if (x.e.cores) |v| {
                n.color = v.primaria;
                n.color2 = if (v.degrade()) v.secundaria else null;
                n.color3 = if (v.holografico()) v.terciaria else null;
            }
            if (x.e.separado) |v| n.hoist = v;
            if (x.e.mencionavel) |v| n.mentionable = v;
            if (x.e.permissoes) |v| n.permissions = v;
            const list = try ca.alloc(types.Role, 1);
            list[0] = n;
            apply(app, .{ .roles = .{ .guild = x.guild, .roles = list } });
        },
        .apagar_cargo => |x| apply(app, .{ .role_delete = x.role }),
        .posicoes => |x| {
            var list: std.ArrayList(types.Role) = .empty;
            for (x.lista) |p| if (s.roles.get(p.id)) |r| {
                var n = try copiaCargo(r);
                n.position = p.pos;
                try list.append(ca, n);
            };
            apply(app, .{ .roles = .{ .guild = x.guild, .roles = try list.toOwnedSlice(ca) } });
        },
        .criar_emoji, .renomear_emoji, .apagar_emoji => {
            const guild = switch (cmd) {
                inline .criar_emoji, .renomear_emoji, .apagar_emoji => |y| y.guild,
                else => unreachable,
            };
            const cur: []const types.Emoji = s.guild_emojis.get(guild) orelse &.{};
            var list: std.ArrayList(types.Emoji) = .empty;
            for (cur) |e| {
                var n = e;
                switch (cmd) {
                    .apagar_emoji => |y| if (y.emoji == e.id) continue,
                    .renomear_emoji => |y| if (y.emoji == e.id) {
                        n.name = try ca.dupe(u8, y.nome);
                        try list.append(ca, n);
                        continue;
                    },
                    else => {},
                }
                n.name = try ca.dupe(u8, e.name);
                try list.append(ca, n);
            }
            if (cmd == .criar_emoji) try list.append(ca, .{ .id = servidor.idDemo(cmd.criar_emoji.req), .guild = guild, .name = try ca.dupe(u8, cmd.criar_emoji.nome), .animated = std.ascii.endsWithIgnoreCase(cmd.criar_emoji.arquivo, ".gif") });
            apply(app, .{ .guild_emojis = .{ .guild = guild, .emojis = try list.toOwnedSlice(ca) } });
        },
        .criar_figurinha, .editar_figurinha, .apagar_figurinha => {
            const guild = switch (cmd) {
                inline .criar_figurinha, .editar_figurinha, .apagar_figurinha => |y| y.guild,
                else => unreachable,
            };
            const cur: []const stickers.Sticker = s.stickers.guilds.get(guild) orelse &.{};
            var list: std.ArrayList(stickers.Sticker) = .empty;
            for (cur) |st| {
                var n = st;
                switch (cmd) {
                    .apagar_figurinha => |y| if (y.sticker == st.id) continue,
                    .editar_figurinha => |y| if (y.sticker == st.id) {
                        n.name = try ca.dupe(u8, std.mem.trim(u8, y.nome, " "));
                        try list.append(ca, n);
                        continue;
                    },
                    else => {},
                }
                n.name = try ca.dupe(u8, st.name);
                try list.append(ca, n);
            }
            if (cmd == .criar_figurinha) {
                const y = cmd.criar_figurinha;
                const gif = std.ascii.endsWithIgnoreCase(y.arquivo, ".gif");
                try list.append(ca, .{ .id = servidor.idDemo(y.req), .guild = guild, .name = try ca.dupe(u8, std.mem.trim(u8, y.nome, " ")), .format = if (gif) stickers.format_gif else stickers.format_png });
            }
            apply(app, .{ .guild_stickers = .{ .guild = guild, .stickers = try list.toOwnedSlice(ca) } });
        },
        .criar_servidor => |x| {
            // Os canais do modelo "Criar o meu": texto e voz, cada um na sua categoria.
            const id = servidor.idDemo(x.req);
            // Os IDs dos canais não batem com os que outros pedidos vão gerar (só os 32 bits de baixo).
            const k: Id = 1 << 32;
            const nome = std.mem.trim(u8, x.nome, " \t\r\n");
            const chs = try ca.alloc(types.Channel, 4);
            chs[0] = .{ .id = id + k, .guild = id, .kind = .category, .name = try ca.dupe(u8, i18n.tr("Canais de texto", "Text Channels")), .position = 0 };
            chs[1] = .{ .id = id + 2 * k, .guild = id, .kind = .category, .name = try ca.dupe(u8, i18n.tr("Canais de voz", "Voice Channels")), .position = 1 };
            chs[2] = .{ .id = id + 3 * k, .guild = id, .parent = id + k, .kind = .text, .name = try ca.dupe(u8, i18n.tr("geral", "general")), .position = 0 };
            chs[3] = .{ .id = id + 4 * k, .guild = id, .parent = id + 2 * k, .kind = .voice, .name = try ca.dupe(u8, i18n.tr("Geral", "General")), .position = 0 };
            apply(app, .{ .guild_create = .{
                .guild = .{
                    .id = id,
                    .name = try ca.dupe(u8, nome),
                    .acronym = try @import("net/jsonx.zig").acronym(ca, nome),
                    .color = @intCast((id >> 22) % 8),
                    .owner = s.me,
                    .joined_id = id,
                },
                .channels = chs,
                .voice = try ca.alloc([2]Id, 0),
            } });
        },
        .mover_canais => |x| for (x.lista) |m| {
            // O Discord copia as permissões da categoria nova (`lock_permissions`).
            if (!m.muda_pai or !m.sincronizar or m.pai == 0) continue;
            const cat = s.channel(m.pai) orelse continue;
            try copiaExcecoes(s, m.id, cat.info.overwrites);
        },
        .sincronizar => |x| try copiaExcecoes(s, x.channel, x.excecoes),
        .canal => {},
        .convites, .revogar_convite => {},
        .auditoria => {},
        .expressoes => {},
        // Listas e mudanças que o Store não guarda: só a tela e o gateway falso.
        .regras, .salvar_regra, .ligar_regra, .apagar_regra => {},
        .webhooks, .criar_webhook, .editar_webhook, .apagar_webhook => {},
        .integracoes, .tirar_integracao => {},
        // Dar ou tirar um cargo: o GUILD_MEMBER_UPDATE que o Discord mandaria.
        .cargo_membro => |x| if (s.memberInfo(x.guild, x.user)) |mi0| {
            var mi = mi0;
            const at = std.mem.indexOfScalar(Id, mi.roleSlice(), x.role);
            if (x.dar and at == null and mi.n_roles < mi.roles.len) {
                mi.roles[mi.n_roles] = x.role;
                mi.n_roles += 1;
            } else if (!x.dar) if (at) |k| {
                for (k..mi.n_roles - 1) |q| mi.roles[q] = mi.roles[q + 1];
                mi.n_roles -= 1;
            };
            apply(app, .{ .member_info = .{ .guild = x.guild, .user = x.user, .info = mi } });
        },
        // O que o Store não guarda (o servidor inteiro, a Comunidade, os sons): só a tela
        // e o gateway falso.
        .config, .salvar_config, .recurso, .comunidade, .mfa, .pausas => {},
        .widget, .salvar_widget, .vanity, .salvar_vanity => {},
        .modelos, .criar_modelo, .sincronizar_modelo, .apagar_modelo => {},
        .membros, .contar_poda, .podar => {},
        .tela, .triagem, .onboarding, .salvar_tela, .salvar_triagem, .salvar_onboarding => {},
        .sons, .criar_som, .editar_som, .apagar_som => {},
        // O GUILD_DELETE e o GUILD_UPDATE (com o dono novo) que o Discord mandaria.
        .apagar_servidor => |x| apply(app, .{ .guild_delete = x.guild }),
        .transferir => |x| if (s.guild(x.guild)) |g| {
            g.owner = x.user;
            s.rev +%= 1;
        },
        .codigo_dono => {},
    }
}
