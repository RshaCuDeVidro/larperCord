//! Voz e eventos na demonstração (core/voz_eventos.zig): responde como o Discord e
//! manda de volta o que o gateway de verdade mandaria depois de cada clique (o palco
//! que começou, o status novo, a reação, o evento criado), para a tela andar sem a
//! rede. Os sons padrão têm os nomes do Discord; tocar não baixa nada (net/sons_audio.zig
//! fica parado na demonstração). Roda na thread do gateway falso.
const std = @import("std");
const types = @import("../core/types.zig");
const ve = @import("../core/voz_eventos.zig");
const palco = @import("../core/palco.zig");
const sons = @import("../core/sons_discord.zig");
const eventos = @import("../core/eventos.zig");
const gw = @import("fake_gateway.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const me_id: Id = 1000;

fn emit(g: anytype, e: ve.Event) void {
    g.emit(.{ .voz_eventos = e });
}

fn ok(g: anytype, cmd: ve.Cmd, id: Id) void {
    emit(g, .{ .feito = .{ .req = cmd.reqDe(), .acao = cmd.acaoDe(), .ok = true, .status = 200, .id = id } });
}

var prox_evento: Id = 7_000_100;

fn dupe(s: []const u8) []const u8 {
    if (s.len == 0) return "";
    return ca.dupe(u8, s) catch "";
}

pub fn execute(g: anytype, cmd: ve.Cmd) void {
    defer cmd.deinit();
    switch (cmd) {
        .palco_eu => |x| {
            var f: @import("../core/event.zig").VoiceFlags = .{ .suppress = true };
            switch (x.mudanca) {
                .levantar => f.hand = true,
                .baixar => {},
                .subir => f.suppress = false,
                .descer => {},
            }
            g.emit(.{ .voice_state = .{ .channel = x.channel, .user = me_id, .flags = f } });
            ok(g, cmd, 0);
        },
        .palco_outro => |x| {
            g.emit(.{ .voice_state = .{ .channel = x.channel, .user = x.user, .flags = .{ .suppress = x.suppress, .hand = !x.suppress } } });
            ok(g, cmd, 0);
        },
        .palco_iniciar => |x| {
            emit(g, .{ .palco = .{ .id = x.channel + 1, .guild = 0, .channel = x.channel, .tema = dupe(palco.temaLimpo(x.tema)) } });
            ok(g, cmd, x.channel + 1);
        },
        .palco_tema => |x| {
            emit(g, .{ .palco = .{ .id = x.channel + 1, .guild = 0, .channel = x.channel, .tema = dupe(palco.temaLimpo(x.tema)) } });
            ok(g, cmd, 0);
        },
        .palco_encerrar => |x| {
            emit(g, .{ .palco_fim = .{ .guild = 0, .channel = x.channel } });
            ok(g, cmd, 0);
        },
        .sons => |x| {
            if (x.padrao) {
                const nomes = [_][]const u8{ "quack", "airhorn", "cricket", "golf clap", "sad horn", "ba dum tss" };
                const emojis = [_][]const u8{ "🦆", "🔊", "🦗", "⛳", "🎺", "🥁" };
                const lista = ca.alloc(sons.Som, nomes.len) catch return;
                for (lista, nomes, emojis, 1..) |*s, n, e, i| {
                    s.* = .{ .id = i };
                    s.setNome(n);
                    s.setEmoji(e);
                }
                emit(g, .{ .sons = .{ .padrao = true, .lista = lista } });
            }
            for (x.guilds) |gid| {
                const lista = ca.alloc(sons.Som, 1) catch return;
                lista[0] = .{ .id = gid + 77, .guild = gid };
                lista[0].setNome("tada");
                lista[0].setEmoji("🎉");
                emit(g, .{ .sons = .{ .guild = gid, .lista = lista } });
            }
        },
        .tocar => |x| {
            ok(g, cmd, 0);
            emit(g, .{ .efeito = .{ .channel = x.channel, .user = me_id, .som = x.som.id, .volume = x.som.volume } });
        },
        .efeito => |x| {
            ok(g, cmd, 0);
            emit(g, .{ .efeito = .{ .channel = x.channel, .user = me_id, .emoji = x.emoji } });
        },
        .status => |x| {
            ok(g, cmd, 0);
            emit(g, .{ .status = .{ .guild = 0, .channel = x.channel, .texto = dupe(ve.statusLimpo(x.texto)) } });
        },
        .eventos => |x| {
            // Um evento marcado para daqui a dois dias em cada servidor da demonstração.
            const lista = ca.alloc(eventos.Evento, 1) catch return;
            const inicio = @divFloor(gw.nowMs(), 1000) + 2 * 86400;
            lista[0] = .{ .id = x.guild + 900, .guild = x.guild, .criador = me_id, .nome = dupe("Noite de jogos"), .descricao = dupe("Traga seu controle."), .tipo = .externo, .local = dupe("Discord da comunidade"), .inicio_s = inicio - @mod(inicio, 3600), .fim_s = inicio - @mod(inicio, 3600) + 7200, .interessados = 4, .contagem = true };
            emit(g, .{ .eventos = .{ .guild = x.guild, .lista = lista, .contagem = true } });
            const meus = ca.alloc(Id, 0) catch return;
            emit(g, .{ .meus = .{ .guild = x.guild, .lista = meus } });
        },
        .interesse => |x| {
            ok(g, cmd, 0);
            emit(g, .{ .interesse = .{ .guild = x.guild, .evento = x.evento, .user = me_id, .add = x.on } });
        },
        .salvar_evento => |x| {
            const id = if (x.evento != 0) x.evento else blk: {
                prox_evento += 1;
                break :blk prox_evento;
            };
            emit(g, .{ .evento = .{ .id = id, .guild = x.guild, .channel = x.e.channel, .criador = me_id, .nome = dupe(x.e.nome), .descricao = dupe(x.e.descricao), .local = dupe(x.e.local), .inicio_s = x.e.inicio_s, .fim_s = x.e.fim_s, .tipo = x.e.tipo, .recorrencia = x.e.recorrencia } });
            ok(g, cmd, id);
        },
        .status_evento => |x| {
            ok(g, cmd, 0);
            if (x.status == .concluido or x.status == .cancelado) emit(g, .{ .evento_fim = .{ .guild = x.guild, .id = x.evento } });
        },
        .apagar_evento => |x| {
            ok(g, cmd, 0);
            emit(g, .{ .evento_fim = .{ .guild = x.guild, .id = x.evento } });
        },
    }
}
