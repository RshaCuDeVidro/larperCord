//! Os pedidos pequenos de core/extras.zig na demonstração: o que o Discord mandaria de
//! volta. A mensagem que muda (cartões, arquivos) o app já mudou no Store na hora
//! (app_extras.zig); aqui só fica a resposta dos que esperam uma.
const std = @import("std");
const extras = @import("../core/extras.zig");
const presente = @import("../core/presente.zig");
const i18n = @import("../ui/i18n.zig");
const nowMs = @import("fake_gateway.zig").nowMs;

const alloc = std.heap.c_allocator;

pub fn execute(g: anytype, cmd: extras.Cmd) !void {
    defer extras.freeCmd(alloc, cmd);
    switch (cmd) {
        .sem_cartoes, .tirar_arquivo, .apelido_amigo => {},
        // Um mês de Nitro dado pela Ana, vencendo em três dias; o código "invalido" não existe.
        .presente => |code| {
            if (std.mem.eql(u8, code.slice(), "invalido")) return g.emit(.{ .extras = .{ .presente = .{ .code = code, .estado = .invalido } } });
            const info: presente.Presente = .{
                .nome = try alloc.dupe(u8, i18n.tr("Nitro mensal", "Nitro Monthly")),
                .plano = .{ .intervalo = 1, .quantos = 1 },
                .expira_ms = nowMs() + 3 * 86_400_000,
                .de = 1001,
                .de_nome = try alloc.dupe(u8, "ana.exe"),
            };
            g.emit(.{ .extras = .{ .presente = .{ .code = code, .estado = .ok, .info = info } } });
        },
        .resgatar => |x| g.emit(.{ .extras = .{ .resgate = .{ .code = x.code, .r = .ok } } }),
        .tirar_reacao, .recusar_pedidos => {},
        // O THREAD_MEMBER_UPDATE com as notificações novas.
        .thread_notif => |x| {
            const atual = g.threadNotif(x.thread);
            var flags = atual.flags;
            var mudo = atual.mudo;
            if (x.mudo) |m| mudo = m;
            if (x.nivel) |n| flags = (flags & ~extras.bits_nivel) | @intFromEnum(n);
            g.setThreadNotif(x.thread, flags, mudo);
            g.emit(.{ .extras = .{ .thread_notif = .{ .thread = x.thread, .flags = flags, .mudo = mudo } } });
        },
        // A figurinha de aceno chega como uma mensagem nossa, como a de verdade.
        .acenar => |x| try g.demoSticker(x.channel, x.sticker, 0, x.reply_to),
        // Os emojis da demonstração são de servidores que a conta já tem: um de fora,
        // público, para o cartão mostrar o "Entrar".
        .origem_emoji => |id| {
            const info: extras.OrigemEmoji = .{
                .guild = 900_000 + (id % 1000),
                .nome = try alloc.dupe(u8, i18n.tr("Servidor dos emojis", "Emoji Server")),
                .publico = true,
                .membros = 1200,
                .online = 300,
            };
            g.emit(.{ .extras = .{ .origem_emoji = .{ .emoji = id, .estado = .ok, .info = info } } });
        },
        .entrar_servidor => g.emit(.{ .notice = try i18n.allocPrint(alloc, "a demonstração não entra em servidores novos", "the demo doesn't join new servers", .{}) }),
        // A mensagem do link, como o `around=` do Discord: a do ID, ou nenhuma (uma depois da
        // última do canal não existe).
        .mensagem_link => |x| {
            const msg = try g.mensagemPorId(x.channel, x.id);
            g.emit(.{ .extras = .{ .mensagem_link = .{ .channel = x.channel, .id = x.id, .estado = if (msg != null) .ok else .indisponivel, .msg = msg } } });
        },
    }
}
