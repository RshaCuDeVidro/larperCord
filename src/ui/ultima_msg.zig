//! A última mensagem de alguém no servidor, no perfil ("Última mensagem: há 3 dias ·
//! #geral", e o clique leva até ela; ui/profile.zig desenha). Vem da busca do Discord
//! (`GET /guilds/{id}/messages/search?author_id=…`, a mesma da busca do app), pedida só
//! quando o perfil abre num servidor, uma vez por pessoa e servidor na sessão (o
//! guardado e as regras em core/ultima_msg.zig). Sem resposta, ou num servidor que não
//! deixa buscar, o perfil não mostra nada. Configurações → Chat → "Última mensagem no
//! perfil" desliga, e então nada é pedido.
const std = @import("std");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const ev = @import("../core/event.zig");
const core = @import("../core/ultima_msg.zig");
const Id = @import("../core/types.zig").Id;

const alloc = std.heap.c_allocator;

var cache: core.Cache = .{};

pub const owns = core.owns;
pub const Found = core.Found;

pub fn get(guild: Id, user: Id) ?Found {
    return cache.get(guild, user);
}

/// O perfil está aberto (a cada quadro em que aparece): pergunta uma vez por pessoa e
/// servidor, com a conexão pronta.
pub fn want(ctx: *d.Ctx, user: Id, guild: Id) void {
    if (!ctx.st.settings.profile_last_message or guild == 0) return;
    if (ctx.store.connection != .ready or ctx.store.guild(guild) == null) return;
    if (ctx.store.user(user)) |u| if (u.webhook) return;
    const req = cache.ask(alloc, guild, user, ctx.now_ms) orelse return;
    const params = std.fmt.allocPrint(alloc, "author_id={d}&sort_by=timestamp&sort_order=desc&limit=1", .{user}) catch return;
    ctx.act(.{ .search_messages = .{ .req = req, .guild = guild, .channel = 0, .params = params } });
}

/// A resposta (da thread da interface, entre os quadros): os textos saem aqui.
pub fn deliver(r: ev.SearchResults) void {
    defer {
        for (r.hits) |h| {
            alloc.free(h.author_name);
            alloc.free(h.content);
            alloc.free(h.files);
        }
        if (r.hits.len > 0) alloc.free(r.hits);
    }
    cache.deliver(alloc, r, anim.now_ms);
}

/// Mensagem que chegou ao vivo (App.afterEvent).
pub fn seen(guild: Id, author: Id, channel: Id, id: Id) void {
    cache.seen(guild, author, channel, id);
}
