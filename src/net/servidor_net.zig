//! As configurações do servidor no Discord de verdade (core/servidor.zig): roda na
//! thread da rede, chamado pelo gateway de net/discord.zig (`g` é o `Gateway` de
//! lá). Cada pedido é um clique: sai uma vez e a resposta volta para a tela com o
//! mesmo `req`. O que muda no servidor (canal, cargo, emoji) chega depois pelo
//! gateway, como em qualquer cliente (CHANNEL_UPDATE, GUILD_ROLE_UPDATE…).
//!
//! Um pedido que o Discord responde pedindo autenticação (o 60003 com o `ticket`: mudar
//! o 2FA da moderação, o link personalizado…) espera a janela "Confirme que é você"
//! (net/seguranca_net.zig) e sai de novo, uma vez, com o X-Discord-MFA-Authorization
//! (`mudar`). Sem o ticket (a conta não tem 2FA), fica o erro de sempre.
const std = @import("std");
// Os testes (sem SDL nem curl) só chegam em `mudar`, que não lê arquivo.
const c = if (@import("builtin").is_test) struct {} else @import("c");
const types = @import("../core/types.zig");
const servidor = @import("../core/servidor.zig");
const image_uri = @import("../core/image_uri.zig");
const sj = @import("servidor_json.zig");
const aj = @import("servidor_admin_json.zig");
const geral = servidor.geral;
const sons = servidor.sons;
const conta_json = @import("conta_json.zig");
const seguranca = @import("../core/seguranca.zig");
const seguranca_net = @import("seguranca_net.zig");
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
        // O porquê que o Discord escreveu ("Invalid regex", o campo que faltou).
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        if (conta_json.refusal(arena.allocator(), resp.body.items, "")) |m| f.motivo = servidor.Motivo.de(m);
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
        .expressoes => |x| .{ .expressoes = .{ .req = x.req, .guild = x.guild, .figurinhas = x.figurinhas, .ok = false } },
        .regras => |x| .{ .regras = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .webhooks => |x| .{ .webhooks = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .integracoes => |x| .{ .integracoes = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .config => |x| .{ .config = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .widget => |x| .{ .widget = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .vanity => |x| .{ .vanity = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .modelos => |x| .{ .modelos = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .membros => |x| .{ .membros = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .contar_poda, .podar => .{ .poda = .{ .f = .{ .req = cmd.reqDe(), .ok = false } } },
        .tela => |x| .{ .tela = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .triagem => |x| .{ .triagem = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .onboarding => |x| .{ .onboarding = .{ .req = x.req, .guild = x.guild, .ok = false } },
        .sons => |x| .{ .sons = .{ .req = x.req, .guild = x.guild, .ok = false } },
        else => .{ .feito = .{ .req = cmd.reqDe(), .ok = false } },
    };
}

/// Lê o arquivo (até `max` bytes) como `data:` URI.
fn dataUri(path: [:0]const u8, max: u64) ![]u8 {
    const mime = image_uri.mimeOf(path) orelse return error.BadImage;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return error.ReadFailed;
    defer c.SDL_free(data);
    if (size > max) return error.TooBig;
    const bytes: [*]const u8 = @ptrCast(data);
    return image_uri.encode(alloc, mime, bytes[0..size]);
}

/// Um GET que devolve o JSON (numa arena; os textos copiados, a resposta já foi
/// liberada), ou null se não deu 200.
fn getJson(g: anytype, a: std.mem.Allocator, path: []const u8) ?Value {
    var resp = g.request("GET", path, null) orelse return null;
    defer resp.body.deinit(alloc);
    if (resp.status != 200) return null;
    return std.json.parseFromSliceLeaky(Value, a, resp.body.items, .{ .allocate = .alloc_always }) catch null;
}

/// Quem libera o pedido é o `freeCommand` do gateway, depois daqui.
pub fn execute(g: anytype, cmd: servidor.Cmd) void {
    var pb: [256]u8 = undefined;
    switch (cmd) {
        .config, .widget, .vanity, .modelos, .tela, .triagem, .onboarding, .sons => return ler(g, cmd),
        .recurso, .comunidade => recurso(g, cmd, null),
        .membros => |x| {
            const body = servidor.membros.corpoBusca(alloc, &x.busca) catch return emit(g, dropped(cmd));
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/members-search", .{x.guild}) catch return emit(g, dropped(cmd));
            var resp = g.request("POST", path, body) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            // 202: o Discord ainda monta o índice do servidor; nada veio.
            if (resp.status == 202) return emit(g, .{ .membros = .{ .req = x.req, .guild = x.guild, .ok = false, .indexando = true, .status = 202 } });
            if (resp.status != 200) return emit(g, .{ .membros = .{ .req = x.req, .guild = x.guild, .ok = false, .status = status16(resp.status), .code = sj.codeDe(resp.body.items) } });
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            // Quem veio vai para o Store (nome, foto e os cargos, para a regra de quem modera quem).
            for (j.array(j.get(v, "members"))) |sm| if (j.get(sm, "member")) |m| if (j.get(m, "user")) |u| {
                g.upsert(u);
                g.memberColor(x.guild, j.id(j.get(u, "id")) orelse 0, m);
            };
            const p = aj.membros(alloc, v) catch return emit(g, dropped(cmd));
            emit(g, .{ .membros = .{ .req = x.req, .guild = x.guild, .ok = true, .list = p.list, .veio = p.veio, .total = p.total } });
        },
        .contar_poda, .podar => {
            const p = (servidor.pedido(alloc, cmd) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            defer p.deinit(alloc);
            var resp = g.request(p.metodo, p.caminho, p.corpo) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            var f: servidor.Feito = .{ .req = cmd.reqDe(), .ok = resp.status >= 200 and resp.status < 300, .status = status16(resp.status) };
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            if (!f.ok) {
                f.code = sj.codeDe(resp.body.items);
                if (conta_json.refusal(arena.allocator(), resp.body.items, "")) |m| f.motivo = servidor.Motivo.de(m);
                return emit(g, .{ .poda = .{ .f = f } });
            }
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, .{ .poda = .{ .f = f } });
            emit(g, .{ .poda = .{ .f = f, .quantos = aj.poda(v) } });
        },
        .criar_som => |x| {
            const mime = sons.tipo(x.arquivo) orelse return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = 50035 } });
            var size: usize = 0;
            const data = c.SDL_LoadFile(x.arquivo.ptr, &size) orelse return falhou(g, x.req);
            defer c.SDL_free(data);
            if (size > sons.max_bytes) return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = 50045 } });
            const bytes: [*]const u8 = @ptrCast(data);
            // A duração é conferida aqui também (a tela já conferiu ao escolher).
            if (sons.duracaoMs(bytes[0..size])) |ms| if (ms > sons.max_ms) return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = 50035, .motivo = servidor.Motivo.de("sound longer than 5.2 seconds") } });
            const uri = image_uri.encode(alloc, mime, bytes[0..size]) catch return falhou(g, x.req);
            defer alloc.free(uri);
            const body = sons.corpo(alloc, x.nome, x.volume, .{ .nome = x.emoji }, uri) catch return falhou(g, x.req);
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/soundboard-sounds", .{x.guild}) catch return falhou(g, x.req);
            var resp = g.request("POST", path, body) orelse return falhou(g, x.req);
            defer resp.body.deinit(alloc);
            feito(g, x.req, &resp);
        },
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
        .expressoes => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/{s}", .{ x.guild, if (x.figurinhas) "stickers" else "emojis" }) catch return emit(g, dropped(cmd));
            var resp = g.request("GET", path, null) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            if (resp.status != 200) return emit(g, dropped(cmd));
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            for (j.array(v)) |ev| if (j.get(ev, "user")) |u| g.upsert(u);
            const list = sj.expressoes(alloc, v, x.figurinhas) catch return emit(g, dropped(cmd));
            emit(g, .{ .expressoes = .{ .req = x.req, .guild = x.guild, .figurinhas = x.figurinhas, .ok = true, .list = list } });
        },
        .regras => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/auto-moderation/rules", .{x.guild}) catch return emit(g, dropped(cmd));
            var resp = g.request("GET", path, null) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            if (resp.status != 200) return emit(g, dropped(cmd));
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            const list = sj.regras(alloc, v) catch return emit(g, dropped(cmd));
            emit(g, .{ .regras = .{ .req = x.req, .guild = x.guild, .ok = true, .list = list } });
        },
        .webhooks => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/webhooks", .{x.guild}) catch return emit(g, dropped(cmd));
            var resp = g.request("GET", path, null) orelse return emit(g, dropped(cmd));
            defer {
                // A resposta traz os tokens: zerada antes de devolver a memória.
                std.crypto.secureZero(u8, resp.body.items);
                resp.body.deinit(alloc);
            }
            if (resp.status != 200) return emit(g, dropped(cmd));
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            for (j.array(v)) |wv| if (j.get(wv, "user")) |u| g.upsert(u);
            const list = sj.webhooks(alloc, v) catch return emit(g, dropped(cmd));
            emit(g, .{ .webhooks = .{ .req = x.req, .guild = x.guild, .ok = true, .list = list } });
        },
        .integracoes => |x| {
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/integrations", .{x.guild}) catch return emit(g, dropped(cmd));
            var resp = g.request("GET", path, null) orelse return emit(g, dropped(cmd));
            defer resp.body.deinit(alloc);
            if (resp.status != 200) return emit(g, dropped(cmd));
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return emit(g, dropped(cmd));
            for (j.array(v)) |iv| if (j.get(iv, "user")) |u| g.upsert(u);
            const list = sj.integracoes(alloc, v) catch return emit(g, dropped(cmd));
            emit(g, .{ .integracoes = .{ .req = x.req, .guild = x.guild, .ok = true, .list = list } });
        },
        .criar_webhook => |x| {
            const av = x.avatar orelse return comum(g, cmd, null);
            const uri = dataUri(av, image_uri.max_bytes) catch |err| return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = if (err == error.TooBig) 50045 else 50035 } });
            defer alloc.free(uri);
            const body = servidor.corpoWebhook(alloc, x.nome, 0, uri) catch return falhou(g, x.req);
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/channels/{d}/webhooks", .{x.channel}) catch return falhou(g, x.req);
            var resp = g.request("POST", path, body) orelse return falhou(g, x.req);
            defer {
                std.crypto.secureZero(u8, resp.body.items);
                resp.body.deinit(alloc);
            }
            feito(g, x.req, &resp);
        },
        .editar_webhook => |x| {
            const av = x.avatar orelse return comum(g, cmd, null);
            if (av.len == 0) return comum(g, cmd, null);
            const uri = dataUri(av, image_uri.max_bytes) catch |err| return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = if (err == error.TooBig) 50045 else 50035 } });
            defer alloc.free(uri);
            const body = servidor.corpoWebhook(alloc, x.nome, x.canal, uri) catch return falhou(g, x.req);
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/webhooks/{d}", .{x.webhook}) catch return falhou(g, x.req);
            var resp = g.request("PATCH", path, body) orelse return falhou(g, x.req);
            defer {
                std.crypto.secureZero(u8, resp.body.items);
                resp.body.deinit(alloc);
            }
            feito(g, x.req, &resp);
        },
        .criar_emoji => |x| {
            const uri = dataUri(x.arquivo, servidor.max_emoji_bytes) catch |err| return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = if (err == error.TooBig) 50045 else 50035 } });
            defer alloc.free(uri);
            const body = servidor.corpoEmoji(alloc, x.nome, uri) catch return falhou(g, x.req);
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/emojis", .{x.guild}) catch return falhou(g, x.req);
            var resp = g.request("POST", path, body) orelse return falhou(g, x.req);
            defer resp.body.deinit(alloc);
            feito(g, x.req, &resp);
        },
        .criar_figurinha => |x| {
            // multipart: name, description, tags e o arquivo (`file`).
            const mime = c.curl_mime_init(g.rest) orelse return falhou(g, x.req);
            defer c.curl_mime_free(mime);
            const campos = [_]struct { [:0]const u8, []const u8 }{ .{ "name", x.nome }, .{ "description", x.descricao }, .{ "tags", x.tags } };
            for (campos) |cp| {
                const part = c.curl_mime_addpart(mime);
                _ = c.curl_mime_name(part, cp[0].ptr);
                _ = c.curl_mime_data(part, cp[1].ptr, cp[1].len);
            }
            const fp = c.curl_mime_addpart(mime);
            _ = c.curl_mime_name(fp, "file");
            _ = c.curl_mime_filedata(fp, x.arquivo.ptr);
            if (servidor.tipoFigurinha(x.arquivo)) |t| {
                var tb: [16]u8 = undefined;
                if (std.fmt.bufPrintSentinel(&tb, "{s}", .{t}, 0)) |tz| _ = c.curl_mime_type(fp, tz.ptr) else |_| {}
            }
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/stickers", .{x.guild}) catch return falhou(g, x.req);
            var resp = g.requestEx("POST", path, null, mime) orelse return falhou(g, x.req);
            defer resp.body.deinit(alloc);
            feito(g, x.req, &resp);
        },
        .criar_servidor => |x| {
            const uri: ?[]u8 = if (x.icone) |p| (dataUri(p, image_uri.max_bytes) catch return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = 50035 } })) else null;
            defer if (uri) |u| alloc.free(u);
            const body = servidor.corpoCriarServidor(alloc, x.nome, uri) catch return falhou(g, x.req);
            defer alloc.free(body);
            var resp = g.request("POST", "/guilds", body) orelse return falhou(g, x.req);
            defer resp.body.deinit(alloc);
            feito(g, x.req, &resp);
        },
        .editar_cargo => |x| {
            const ic = x.e.icone orelse return comum(g, cmd, null);
            if (ic != .imagem) return comum(g, cmd, null);
            // O ícone em imagem: lido aqui, como o de um emoji.
            const uri = dataUri(ic.imagem, servidor.max_icone_bytes) catch |err| return emit(g, .{ .feito = .{ .req = x.req, .ok = false, .code = if (err == error.TooBig) 50045 else 50035 } });
            defer alloc.free(uri);
            const body = servidor.corpoCargoCom(alloc, x.e, uri) catch return falhou(g, x.req);
            defer alloc.free(body);
            const path = std.fmt.bufPrint(&pb, "/guilds/{d}/roles/{d}", .{ x.guild, x.role }) catch return falhou(g, x.req);
            var resp = g.request("PATCH", path, body) orelse return falhou(g, x.req);
            defer resp.body.deinit(alloc);
            feito(g, x.req, &resp);
        },
        else => comum(g, cmd, null),
    }
}

/// Ligar ou desligar um recurso, ou a Comunidade: a lista de recursos de agora (o PATCH
/// manda a lista inteira) e o PATCH. `mfa`: a repetição depois da autenticação.
fn recurso(g: anytype, cmd: servidor.Cmd, mfa: ?[:0]const u8) void {
    var pb: [256]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const gid = switch (cmd) {
        inline .recurso, .comunidade => |y| y.guild,
        else => unreachable,
    };
    const path = std.fmt.bufPrint(&pb, "/guilds/{d}", .{gid}) catch return falhou(g, cmd.reqDe());
    const v = getJson(g, arena.allocator(), path) orelse return falhou(g, cmd.reqDe());
    const atuais = aj.recursos(arena.allocator(), v) catch return falhou(g, cmd.reqDe());
    const body = switch (cmd) {
        .recurso => |y| geral.corpoRecurso(alloc, atuais, y.r, y.on),
        .comunidade => |y| geral.corpoComunidade(alloc, atuais, y.c),
        else => unreachable,
    } catch return falhou(g, cmd.reqDe());
    defer alloc.free(body);
    g.mfa_linha = mfa;
    var resp = g.request("PATCH", path, body) orelse return falhou(g, cmd.reqDe());
    defer resp.body.deinit(alloc);
    if (esperaMfa(g, cmd, mfa, &resp)) return;
    feito(g, cmd.reqDe(), &resp);
}

/// O Discord pediu autenticação (o 60003 com o `ticket`): o comando espera a janela
/// "Confirme que é você" e sai de novo com a autorização (`mudar`). true = ficou
/// esperando (a tela continua com o pedido em andamento até a resposta). Sem o ticket (a
/// conta não tem 2FA), na própria repetição ou num comando com textos alocados, fica o
/// erro de sempre.
fn esperaMfa(g: anytype, cmd: servidor.Cmd, mfa: ?[:0]const u8, resp: anytype) bool {
    if (mfa != null or !servidor.copiavel(cmd)) return false;
    const dm = seguranca.lerMfa(alloc, resp.status, resp.body.items) orelse return false;
    return seguranca_net.guardarServidor(g, cmd, dm);
}

/// Um pedido de mudança que pode pedir autenticação, de novo com o cabeçalho dela (o
/// comando que esperava: só os que `servidor.copiavel` aceita, que vão por aqui).
pub fn mudar(g: anytype, cmd: servidor.Cmd, mfa: ?[:0]const u8) void {
    switch (cmd) {
        .recurso, .comunidade => recurso(g, cmd, mfa),
        else => comum(g, cmd, mfa),
    }
}

/// As listas e páginas das abas novas: um GET, a resposta para a tela.
fn ler(g: anytype, cmd: servidor.Cmd) void {
    var pb: [256]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    const P = std.fmt.bufPrint;
    switch (cmd) {
        .config => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            emit(g, .{ .config = .{ .req = x.req, .guild = x.guild, .ok = true, .cfg = aj.config(v) } });
        },
        .widget => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}/widget", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            const w = aj.widget(v);
            emit(g, .{ .widget = .{ .req = x.req, .guild = x.guild, .ok = true, .on = w.on, .canal = w.canal } });
        },
        .vanity => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}/vanity-url", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            const vn = aj.vanity(v);
            emit(g, .{ .vanity = .{ .req = x.req, .guild = x.guild, .ok = true, .code = vn.code, .usos = vn.usos } });
        },
        .modelos => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}/templates", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            const list = aj.modelos(alloc, v) catch return emit(g, dropped(cmd));
            emit(g, .{ .modelos = .{ .req = x.req, .guild = x.guild, .ok = true, .list = list } });
        },
        .tela => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}/welcome-screen", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            const tl = alloc.create(servidor.comunidade.Tela) catch return emit(g, dropped(cmd));
            tl.* = aj.tela(v);
            emit(g, .{ .tela = .{ .req = x.req, .guild = x.guild, .ok = true, .tela = tl } });
        },
        .triagem => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}/member-verification", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            const f = aj.triagem(alloc, v, x.ligada) catch return emit(g, dropped(cmd));
            emit(g, .{ .triagem = .{ .req = x.req, .guild = x.guild, .ok = true, .form = f } });
        },
        .onboarding => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}/onboarding", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            const ob = alloc.create(servidor.comunidade.Onboarding) catch return emit(g, dropped(cmd));
            ob.* = aj.onboarding(alloc, v) catch {
                alloc.destroy(ob);
                return emit(g, dropped(cmd));
            };
            emit(g, .{ .onboarding = .{ .req = x.req, .guild = x.guild, .ok = true, .ob = ob } });
        },
        .sons => |x| {
            const v = getJson(g, a, P(&pb, "/guilds/{d}/soundboard-sounds", .{x.guild}) catch return emit(g, dropped(cmd))) orelse return emit(g, dropped(cmd));
            const items = if (v == .array) j.array(v) else j.array(j.get(v, "items"));
            for (items) |sv| if (j.get(sv, "user")) |u| g.upsert(u);
            const list = aj.sonsDe(alloc, v) catch return emit(g, dropped(cmd));
            emit(g, .{ .sons = .{ .req = x.req, .guild = x.guild, .ok = true, .list = list } });
        },
        else => emit(g, dropped(cmd)),
    }
}

/// Os pedidos que saem prontos de core/servidor.zig (`pedido`). `mfa`: a repetição
/// depois da autenticação.
fn comum(g: anytype, cmd: servidor.Cmd, mfa: ?[:0]const u8) void {
    const p = (servidor.pedido(alloc, cmd) catch return falhou(g, cmd.reqDe())) orelse return falhou(g, cmd.reqDe());
    defer p.deinit(alloc);
    g.mfa_linha = mfa;
    var resp = g.request(p.metodo, p.caminho, p.corpo) orelse return falhou(g, cmd.reqDe());
    defer resp.body.deinit(alloc);
    if (esperaMfa(g, cmd, mfa, &resp)) return;
    feito(g, cmd.reqDe(), &resp);
}
