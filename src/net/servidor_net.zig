//! As configurações do servidor no Discord de verdade (core/servidor.zig): roda na
//! thread da rede, chamado pelo gateway de net/discord.zig (`g` é o `Gateway` de
//! lá). Cada pedido é um clique: sai uma vez e a resposta volta para a tela com o
//! mesmo `req`. O que muda no servidor (canal, cargo, emoji) chega depois pelo
//! gateway, como em qualquer cliente (CHANNEL_UPDATE, GUILD_ROLE_UPDATE…).
const std = @import("std");
const c = @import("c");
const types = @import("../core/types.zig");
const servidor = @import("../core/servidor.zig");
const image_uri = @import("../core/image_uri.zig");
const sj = @import("servidor_json.zig");
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

const alloc = std.heap.c_allocator;

fn emit(g: anytype, e: servidor.Event) void {
    g.emit(.{ .servidor = e });
}

fn status16(s: c_long) u16 {
    return @intCast(std.math.clamp(s, 0, std.math.maxInt(u16)));
}

/// Como um pedido de mudança terminou. Deu certo: o ID do que nasceu, se a resposta traz.
fn feito(g: anytype, req: u32, resp: anytype) void {
    var f: servidor.Feito = .{ .req = req, .ok = resp.status >= 200 and resp.status < 300, .status = status16(resp.status) };
    if (!f.ok) {
        f.code = sj.codeDe(resp.body.items);
    } else if (resp.body.items.len > 0) {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |v| {
            if (v == .object) f.id = j.id(j.get(v, "id")) orelse 0;
        } else |_| {}
    }
    emit(g, .{ .feito = f });
}

fn falhou(g: anytype, req: u32) void {
    emit(g, .{ .feito = .{ .req = req, .ok = false } });
}

/// A resposta quando o pedido nem saiu (fila jogada fora, sem conexão).
pub fn dropped(cmd: servidor.Cmd) servidor.Event {
    return switch (cmd) {
        .canal => |x| .{ .canal = .{ .req = x.req, .channel = x.channel, .ok = false } },
        .convites => |x| .{ .convites = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .auditoria => |x| .{ .auditoria = .{ .req = x.req, .guild = x.guild, .ok = false } },
        else => .{ .feito = .{ .req = cmd.reqDe(), .ok = false } },
    };
}

/// Quem libera o pedido é o `freeCommand` do gateway, depois daqui.
pub fn execute(g: anytype, cmd: servidor.Cmd) void {
    var pb: [256]u8 = undefined;
    switch (cmd) {
        .canal => |x| {
            const path = std.fmt.bufPrint(&pb, "/channels/{d}", .{x.channel}) catch return emit(g, dropped(cmd));
            var resp = g.request("GET", path, null) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            if (resp.status != 200) return emit(g, dropped(cmd));
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            emit(g, .{ .canal = .{ .req = x.req, .channel = x.channel, .ok = true, .info = sj.canalInfo(v) } });
        },
        .convites => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/invites", .{x.guild}) catch return emit(g, dropped(cmd));
            var resp = g.request("GET", path, null) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            if (resp.status != 200) return emit(g, dropped(cmd));
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            // Quem convidou vai para o Store (nome e foto na lista).
            for (j.array(v)) |iv| if (j.get(iv, "inviter")) |u| g.upsert(u);
            const list = sj.convites(alloc, v) catch return emit(g, dropped(cmd));
            emit(g, .{ .convites = .{ .req = x.req, .guild = x.guild, .ok = true, .list = list } });
        },
        .auditoria => |x| {
            const path = servidor.caminhoAuditoria(&pb, x.guild, x.before, x.user, x.tipo) catch return emit(g, dropped(cmd));
            var resp = g.request("GET", path, null) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            if (resp.status != 200) return emit(g, dropped(cmd));
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            for (j.array(j.get(v, "users"))) |u| g.upsert(u);
            const list = sj.auditoria(alloc, v) catch return emit(g, dropped(cmd));
            const n = j.array(j.get(v, "audit_log_entries")).len;
            emit(g, .{ .auditoria = .{ .req = x.req, .guild = x.guild, .ok = true, .list = list, .more = n >= servidor.pagina_auditoria } });
        },
        else => {
            const p = (servidor.pedido(alloc, cmd) catch return falhou(g, cmd.reqDe())) orelse return falhou(g, cmd.reqDe());
            defer p.deinit(alloc);
            var resp = g.request(p.metodo, p.caminho, p.corpo) orelse return falhou(g, cmd.reqDe());
            defer resp.body.deinit(alloc);
            feito(g, cmd.reqDe(), &resp);
        },
    }
}
