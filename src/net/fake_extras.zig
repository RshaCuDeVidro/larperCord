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
    }
}
