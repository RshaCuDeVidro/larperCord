//! Os emojis favoritos no seletor (a fileira "Favoritos" em cima e a estrela de cada
//! emoji): a lista da conta, a mesma do Discord em qualquer aparelho, guardada nas
//! configurações dela (core/emoji_favoritos.zig). Só é pedida quando o seletor abre; a
//! estrela muda a lista na hora e a resposta da rede confirma (ou volta ao que está na
//! conta, se o Discord recusar).
const std = @import("std");
const d = @import("draw.zig");
const ef = @import("../core/emoji_favoritos.zig");
const types = @import("../core/types.zig");
const Id = types.Id;
const ca = std.heap.c_allocator;

pub const State = enum { none, loading, ready, failed };
pub var state: State = .none;
/// O pedido mais novo: respostas de antes dele não valem mais.
var req: u32 = 0;
/// Os nomes (ID de personalizado ou nome do Unicode), do mais velho para o mais novo.
var keys: std.ArrayList([]const u8) = .empty;
/// De qual conta é a lista (trocou de conta, pede de novo).
var owner: Id = 0;
/// Muda a cada mudança da lista: o seletor refaz a fileira.
pub var generation: u32 = 0;

fn clear() void {
    for (keys.items) |k| ca.free(k);
    keys.clearRetainingCapacity();
    generation +%= 1;
}

/// O seletor abriu (`fresh`: agora): pede a lista se ainda não tem, ou se a última
/// tentativa falhou.
pub fn want(ctx: *d.Ctx, fresh: bool) void {
    if (owner != ctx.store.me) {
        clear();
        owner = ctx.store.me;
        state = .none;
    }
    if (state == .none or (fresh and state == .failed)) {
        req +%= 1;
        state = .loading;
        ctx.act(.{ .emoji_fav = .{ .fetch = req } });
    }
}

pub fn list() []const []const u8 {
    return keys.items;
}

pub fn has(key: []const u8) bool {
    for (keys.items) |k| if (std.mem.eql(u8, k, key)) return true;
    return false;
}

/// O nome de um emoji na lista: o ID do personalizado, o nome do Unicode.
pub fn keyOf(buf: []u8, custom: Id, code: []const u8) []const u8 {
    if (custom != 0) return std.fmt.bufPrint(buf, "{d}", .{custom}) catch "";
    return code;
}

/// Liga ou desliga a estrela: a lista muda na hora e a rede grava.
pub fn toggle(ctx: *d.Ctx, key: []const u8) void {
    if (!ef.validKey(key)) return;
    const on = has(key);
    if (on) {
        for (keys.items, 0..) |k, i| if (std.mem.eql(u8, k, key)) {
            ca.free(k);
            _ = keys.orderedRemove(i);
            break;
        };
    } else {
        const own = ca.dupe(u8, key) catch return;
        keys.append(ca, own) catch return ca.free(own);
    }
    generation +%= 1;
    req +%= 1;
    const sent = ca.dupe(u8, key) catch return;
    ctx.act(.{ .emoji_fav = .{ .set = .{ .req = req, .key = sent, .add = !on } } });
    if (on)
        ctx.st.showToast(ctx.now_ms, false, "emoji tirado dos favoritos", "emoji removed from favorites", .{})
    else
        ctx.st.showToast(ctx.now_ms, false, "emoji nos favoritos", "emoji added to favorites", .{});
}

/// A resposta da rede (App.drainEvents): a lista como está na conta. Libera `l`.
pub fn deliver(l: ef.Lista) void {
    defer if (l.keys.len > 0) ca.free(l.keys);
    if (l.req != req) {
        for (l.keys) |k| ca.free(k);
        return;
    }
    if (!l.ok) {
        for (l.keys) |k| ca.free(k);
        // Uma estrela que não gravou fica como está na tela até a próxima leitura.
        if (state == .loading) state = .failed;
        return;
    }
    clear();
    for (l.keys) |k| keys.append(ca, k) catch ca.free(k);
    state = .ready;
}
