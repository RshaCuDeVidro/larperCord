//! Os pedidos pequenos de core/extras.zig no Discord de verdade: roda na thread da rede,
//! chamado pelo gateway de net/discord.zig (`g` é o `Gateway` de lá). Cada comando é um
//! clique: sai uma vez, sem repetir sozinho. O que muda na mensagem chega depois pelo
//! gateway (MESSAGE_UPDATE), como em qualquer cliente.
const std = @import("std");
const extras = @import("../core/extras.zig");
const presente = @import("../core/presente.zig");
const challenge = @import("challenge.zig");
const j = @import("jsonx.zig");
const i18n = @import("../ui/i18n.zig");
const Value = std.json.Value;

const alloc = std.heap.c_allocator;

fn emit(g: anytype, e: extras.Event) void {
    g.emit(.{ .extras = e });
}

/// O `code` de erro do Discord numa resposta (null = não veio).
fn codigo(body: []const u8) ?i64 {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return null;
    return j.int(j.get(v, "code"));
}

/// Quem libera o comando é o `freeCommand` de net/discord.zig, depois daqui.
pub fn execute(g: anytype, cmd: extras.Cmd) void {
    var pb: [160]u8 = undefined;
    switch (cmd) {
        .sem_cartoes => |x| {
            var bb: [48]u8 = undefined;
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/messages/{d}", .{ x.channel, x.id }) catch return;
            var resp = g.request("PATCH", path, extras.corpoSemCartoes(&bb, x.flags)) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para remover os embeds", "couldn't remove the embeds"), &resp);
        },
        .tirar_arquivo => |x| {
            const body = extras.corpoFicam(alloc, x.ficam) catch return;
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/messages/{d}", .{ x.channel, x.id }) catch return;
            var resp = g.request("PATCH", path, body) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para remover o anexo", "couldn't remove the attachment"), &resp);
        },
        .presente => |code| {
            const falhou: extras.Event = .{ .presente = .{ .code = code, .estado = .falhou } };
            const path = std.fmt.bufPrint(&pb, "/entitlements/gift-codes/{s}?with_application=true&with_subscription_plan=true", .{code.slice()}) catch return emit(g, falhou);
            var resp = g.request("GET", path, null) orelse return emit(g, falhou);
            defer resp.body.deinit(alloc);
            if (resp.status == 404 or (resp.status >= 400 and codigo(resp.body.items) == 10038))
                return emit(g, .{ .presente = .{ .code = code, .estado = .invalido } });
            if (resp.status != 200) return emit(g, falhou);
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, falhou);
            const info = (presente.ler(alloc, v) catch return emit(g, falhou)) orelse return emit(g, .{ .presente = .{ .code = code, .estado = .invalido } });
            emit(g, .{ .presente = .{ .code = code, .estado = .ok, .info = info } });
        },
        .resgatar => |x| {
            var bb: [48]u8 = undefined;
            const path = std.fmt.bufPrint(&pb, "/entitlements/gift-codes/{s}/redeem", .{x.code.slice()}) catch return;
            var resp = g.request("POST", path, presente.corpoResgate(&bb, x.channel)) orelse
                return emit(g, .{ .resgate = .{ .code = x.code, .r = .sem_conexao } });
            defer resp.body.deinit(alloc);
            const captcha = challenge.classify(resp.status, resp.body.items) == .captcha;
            const code: ?i64 = if (resp.status >= 300) codigo(resp.body.items) else null;
            emit(g, .{ .resgate = .{ .code = x.code, .r = presente.resgate(resp.status, code, captcha) } });
        },
        .apelido_amigo => |x| {
            const body = extras.corpoApelido(alloc, x.nome) catch return;
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/users/@me/relationships/{d}", .{x.user}) catch return;
            // O RELATIONSHIP_UPDATE que volta traz o apelido novo para o Store.
            var resp = g.request("PATCH", path, body) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para mudar o apelido do amigo", "couldn't change the friend nickname"), &resp);
        },
    }
}
