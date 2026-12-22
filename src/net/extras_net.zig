//! Os pedidos pequenos de core/extras.zig no Discord de verdade: roda na thread da rede,
//! chamado pelo gateway de net/discord.zig (`g` é o `Gateway` de lá). Cada comando é um
//! clique: sai uma vez, sem repetir sozinho. O que muda na mensagem chega depois pelo
//! gateway (MESSAGE_UPDATE), como em qualquer cliente.
const std = @import("std");
const extras = @import("../core/extras.zig");
const presente = @import("../core/presente.zig");
const link_mensagem = @import("../core/link_mensagem.zig");
const challenge = @import("challenge.zig");
const j = @import("jsonx.zig");
const i18n = @import("../ui/i18n.zig");
const Value = std.json.Value;
const Id = @import("../core/types.zig").Id;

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
        .thread_notif => |x| {
            var bb: [96]u8 = undefined;
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/thread-members/@me/settings", .{x.thread}) catch return;
            var resp = g.request("PATCH", path, extras.corpoThreadNotif(&bb, x.mudo, x.nivel)) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para mudar as notificações da thread", "couldn't change the thread's notifications"), &resp);
            // 200 traz o membro como ficou (o THREAD_MEMBER_UPDATE também vem); 204: nada mudou.
            if (resp.status != 200) return;
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return;
            emitThreadMember(g, x.thread, v);
        },
        .acenar => |x| {
            var bb: [256]u8 = undefined;
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/greet", .{x.channel}) catch return;
            // A mensagem chega pelo gateway (MESSAGE_CREATE), como as outras.
            var resp = g.request("POST", path, extras.corpoAceno(&bb, x.sticker, x.channel, x.guild, x.reply_to)) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para acenar", "couldn't wave"), &resp);
        },
        .tirar_reacao => |x| {
            const path = extras.caminhoTirarReacao(&pb, x.channel, x.id, &x.emoji, x.user, x.todas);
            if (path.len == 0) return;
            // Quem tira da mensagem é o MESSAGE_REACTION_REMOVE(_EMOJI, _ALL) do gateway.
            var resp = g.request("DELETE", path, null) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300 and resp.status != 404) g.noticeHttp(i18n.tr("não deu para tirar a reação", "couldn't remove the reaction"), &resp);
        },
        .origem_emoji => |id| {
            const falhou: extras.Event = .{ .origem_emoji = .{ .emoji = id, .estado = .falhou } };
            const path = std.fmt.bufPrint(&pb, "/emojis/{d}/source", .{id}) catch return emit(g, falhou);
            var resp = g.request("GET", path, null) orelse return emit(g, falhou);
            defer resp.body.deinit(alloc);
            // Servidor que não é público (ou o emoji sumiu): o Discord não conta de onde.
            if (resp.status == 400 or resp.status == 403 or resp.status == 404) return emit(g, .{ .origem_emoji = .{ .emoji = id, .estado = .privado } });
            if (resp.status != 200) return emit(g, falhou);
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, falhou);
            const info = (extras.lerOrigem(alloc, v) catch return emit(g, falhou)) orelse return emit(g, .{ .origem_emoji = .{ .emoji = id, .estado = .privado } });
            emit(g, .{ .origem_emoji = .{ .emoji = id, .estado = .ok, .info = info } });
        },
        .entrar_servidor => |gid| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/members/@me?lurker=false", .{gid}) catch return;
            // O servidor aparece com o GUILD_CREATE que o gateway manda.
            var resp = g.request("PUT", path, "{}") orelse return g.notice("sem conexão: você não entrou no servidor", "no connection: you didn't join the server", .{});
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para entrar no servidor", "couldn't join the server"), &resp);
        },
        .mensagem_link => |x| {
            const falhou: extras.Event = .{ .mensagem_link = .{ .channel = x.channel, .id = x.id, .estado = .falhou } };
            const sumiu: extras.Event = .{ .mensagem_link = .{ .channel = x.channel, .id = x.id, .estado = .indisponivel } };
            // Uma mensagem só: o `around` com limite 1 (o GET da mensagem pelo ID é só de bots).
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/messages?around={d}&limit=1", .{ x.channel, x.id }) catch return emit(g, falhou);
            var resp = g.request("GET", path, null) orelse return emit(g, falhou);
            defer resp.body.deinit(alloc);
            // Canal que não existe mais, ou que a conta não pode ler.
            if (resp.status == 403 or resp.status == 404) return emit(g, sumiu);
            if (resp.status != 200) return emit(g, falhou);
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, falhou);
            const mv = link_mensagem.escolher(v, x.id) orelse return emit(g, sumiu);
            // Quem escreveu (e quem foi mencionado) entra no Store antes, para o nome e a foto.
            g.upsertUsers(mv);
            const m = (g.message(mv) catch return emit(g, falhou)) orelse return emit(g, sumiu);
            emit(g, .{ .mensagem_link = .{ .channel = x.channel, .id = x.id, .estado = .ok, .msg = m } });
        },
        .recusar_pedidos => |ids| {
            // Até 50 por pedido, como o Discord aceita; os canais saem com o CHANNEL_DELETE.
            var at: usize = 0;
            while (at < ids.len) : (at += extras.max_recusar) {
                const parte = ids[at..@min(ids.len, at + extras.max_recusar)];
                const body = extras.corpoRecusar(alloc, parte) catch return;
                defer alloc.free(body);
                var resp = g.request("PUT", "/channels/recipients/@me/batch-reject", body) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para limpar os pedidos de mensagem", "couldn't clear the message requests"), &resp);
            }
        },
    }
}

/// O membro da thread (a resposta do PATCH ou o THREAD_MEMBER_UPDATE): as notificações
/// como ficaram, para o Store.
pub fn emitThreadMember(g: anytype, thread: Id, v: Value) void {
    const flags: u32 = @intCast(std.math.clamp(j.int(j.get(v, "flags")) orelse 0, 0, std.math.maxInt(u32)));
    const mudo = if (j.get(v, "muted")) |m| m == .bool and m.bool else false;
    emit(g, .{ .thread_notif = .{ .thread = thread, .flags = flags, .mudo = mudo } });
}
