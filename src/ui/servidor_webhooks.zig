//! As abas Webhooks e Integrações das configurações do servidor.
//!
//! Webhooks (com "Gerenciar webhooks"): os do servidor por canal (GET
//! /guilds/{id}/webhooks), criar num canal com nome e foto, editar nome, canal e foto,
//! excluir e "Copiar URL do webhook". A URL é segredo (quem tem posta no canal): só vai
//! para a área de transferência no clique, nunca aparece na tela nem no registro (o
//! Inspetor e o registro de depuração apagam o token, platform/debug_log.zig). Os canais
//! seguidos (webhooks de canal de anúncios de outro servidor) ficam numa lista à parte,
//! com "Deixar de seguir".
//!
//! Integrações (com "Gerenciar servidor"): bots e aplicativos, Twitch, YouTube…, com
//! "Remover", que no Discord também expulsa o bot (DELETE /guilds/{id}/integrations/{id}).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const image_uri = @import("../core/image_uri.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

var hooks: []sv.Webhook = &.{};
var hooks_req: u32 = 0;
var hooks_ok = false;
var hooks_falhou = false;
var ints: []sv.Integracao = &.{};
var ints_req: u32 = 0;
var ints_ok = false;
var ints_falhou = false;
var guild_de: Id = 0;
/// O pedido de mudança em andamento (um por vez) e o que ele mexe.
var req: u32 = 0;
var alvo: Id = 0;
/// Excluir, deixar de seguir e remover pedem um segundo clique no mesmo.
var confirma: Id = 0;
var falha: ?ui.Falha = null;

pub fn limpar() void {
    sv.freeWebhooks(ca, hooks);
    hooks = &.{};
    sv.freeIntegracoes(ca, ints);
    ints = &.{};
    hooks_req = 0;
    hooks_ok = false;
    hooks_falhou = false;
    ints_req = 0;
    ints_ok = false;
    ints_falhou = false;
    guild_de = 0;
    req = 0;
    confirma = 0;
    falha = null;
    fecharForm();
}

pub fn carregarWebhooks(ctx: *d.Ctx) void {
    guild_de = ui.guild;
    hooks_req = ui.novoReq();
    hooks_falhou = false;
    ctx.act(.{ .servidor = .{ .webhooks = .{ .req = hooks_req, .guild = ui.guild } } });
}

pub fn carregarIntegracoes(ctx: *d.Ctx) void {
    guild_de = ui.guild;
    ints_req = ui.novoReq();
    ints_falhou = false;
    ctx.act(.{ .servidor = .{ .integracoes = .{ .req = ints_req, .guild = ui.guild } } });
}

/// Uma lista chegou (true = era nossa; ela passa para cá).
pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .webhooks => |x| {
            if (x.req != hooks_req) return false;
            hooks_req = 0;
            sv.freeWebhooks(ca, hooks);
            hooks = x.list;
            hooks_ok = x.ok;
            hooks_falhou = !x.ok;
            return true;
        },
        .integracoes => |x| {
            if (x.req != ints_req) return false;
            ints_req = 0;
            sv.freeIntegracoes(ca, ints);
            ints = x.list;
            ints_ok = x.ok;
            ints_falhou = !x.ok;
            return true;
        },
        else => return false,
    }
}

/// Depois de uma mudança que deu certo, a lista vem de novo do Discord.
var recarregar_hooks = false;
var recarregar_ints = false;

pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0 or f.req != req) return false;
    req = 0;
    if (!f.ok) {
        falha = ui.Falha.de(f);
        const e = sv.erro(f.status, f.code);
        st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
        return true;
    }
    falha = null;
    confirma = 0;
    fecharForm();
    switch (feito_tipo) {
        .webhook => {
            recarregar_hooks = true;
            st.showToast(now_ms, false, "webhook salvo", "webhook saved", .{});
        },
        .webhook_fora => {
            recarregar_hooks = true;
            st.showToast(now_ms, false, "webhook excluído", "webhook deleted", .{});
        },
        .integracao => {
            recarregar_ints = true;
            st.showToast(now_ms, false, "integração removida", "integration removed", .{});
        },
    }
    return true;
}

var feito_tipo: enum { webhook, webhook_fora, integracao } = .webhook;

fn nomeCanal(ctx: *d.Ctx, buf: []u8, id: Id) []const u8 {
    const cs = ctx.store.channel(id) orelse return i18n.tr("(canal sem acesso)", "(channel without access)");
    return std.fmt.bufPrint(buf, "#{s}", .{d.utf8Prefix(cs.info.name, 60)}) catch cs.info.name;
}

/// Os canais onde dá para pôr um webhook: os de texto (e anúncios, fórum) do servidor.
fn canaisDe(ctx: *d.Ctx, out: []Id) []Id {
    var n: usize = 0;
    for (ctx.store.channelsOf(ui.guild)) |id| if (ctx.store.channel(id)) |cs| if ((cs.info.kind == .text or cs.info.kind == .forum) and n < out.len) {
        out[n] = id;
        n += 1;
    };
    return out[0..n];
}

// --- O formulário (criar e editar) --------------------------------------------------------

/// 0 = fechado; `novo` = criando; senão, o webhook sendo editado.
var form_de: Id = 0;
const novo: Id = std.math.maxInt(Id);
var nome_buf: [sv.max_nome_webhook * 4 + 1]u8 = @splat(0);
var canal_form: Id = 0;
var canal_key: u8 = 0;
/// A foto escolhida (caminho) e se é para tirar a de agora.
var avatar: ?[:0]u8 = null;
var tirar_avatar = false;
var picking = false;

fn fecharForm() void {
    form_de = 0;
    if (avatar) |a| ca.free(a);
    avatar = null;
    tirar_avatar = false;
    dropdown.close();
}

fn abrirForm(ctx: *d.Ctx, wh: ?*const sv.Webhook) void {
    fecharForm();
    @memset(&nome_buf, 0);
    if (wh) |x| {
        form_de = x.id;
        const head = d.utf8Prefix(x.nome, nome_buf.len - 1);
        @memcpy(nome_buf[0..head.len], head);
        canal_form = x.canal;
    } else {
        form_de = novo;
        const t = i18n.tr("Capitão Gancho", "Captain Hook");
        @memcpy(nome_buf[0..t.len], t);
        var b: [256]Id = undefined;
        const l = canaisDe(ctx, &b);
        canal_form = if (ctx.st.activeChannel()) |a| (if (std.mem.indexOfScalar(Id, l, a) != null) a else if (l.len > 0) l[0] else 0) else if (l.len > 0) l[0] else 0;
    }
}

/// O seletor de arquivos devolveu a foto do webhook.
pub fn takePicked(st: *State, now_ms: i64, path: [:0]const u8) bool {
    if (!picking) return false;
    picking = false;
    if (!ui.aberto or ui.aba != .webhooks or form_de == 0) return false;
    if (image_uri.mimeOf(path) == null) {
        st.showToast(now_ms, true, "use PNG, JPG, GIF ou WEBP", "use PNG, JPG, GIF or WEBP", .{});
        return true;
    }
    if ((ui.fileSize(path) orelse std.math.maxInt(u64)) > image_uri.max_bytes) {
        st.showToast(now_ms, true, "a imagem passa de 10 MB", "the image is over 10 MB", .{});
        return true;
    }
    if (avatar) |a| ca.free(a);
    avatar = ca.dupeSentinel(u8, path, 0) catch null;
    tirar_avatar = false;
    return true;
}

fn form(p: *ui.Pg, atual: ?*const sv.Webhook) void {
    const ctx = p.ctx;
    const box_top = p.y;
    p.y += 12;
    const x0 = p.x;
    p.x += 14;
    p.w -= 28;
    defer {
        p.x = x0;
        p.w += 28;
    }
    _ = d.textClipped(p.dl, p.font(.bold), 15, p.x, p.y, ctx.col(.text), if (atual == null) i18n.tr("Novo webhook", "New Webhook") else i18n.tr("Editar webhook", "Edit Webhook"), p.w);
    p.y += 28;
    _ = p.campo(i18n.tr("Nome", "Name"), "##sv-wh-nome", i18n.trZ("Nome do webhook", "Webhook name").ptr, &nome_buf, req == 0);
    p.cabecalho(i18n.tr("Canal", "Channel"));
    var nb: [80]u8 = undefined;
    const ar: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(320, p.w), .h = 34 };
    p.y += 44;
    qa.mark(ar, "sv-wh-canal", .{});
    if (ui.botaoEm(ctx, p.dl, 0x6d01, ar, if (canal_form != 0) nomeCanal(ctx, &nb, canal_form) else i18n.tr("Escolher canal…", "Pick a channel…"), .suave, req == 0)) dropdown.toggle(@intFromPtr(&canal_key));
    var b: [256]Id = undefined;
    const l = canaisDe(ctx, &b);
    if (dropdown.begin(ctx, @intFromPtr(&canal_key), ar, @max(ar.w, 240), @as(f32, @floatFromInt(@max(l.len, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (l) |id| {
            const row = dd.row(30, id == canal_form);
            qa.mark(row.rect, "sv-wh-canal:{d}", .{id});
            var cb: [80]u8 = undefined;
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), nomeCanal(ctx, &cb, id), row.rect.w - 16);
            if (row.hit.clicked) {
                canal_form = id;
                dropdown.close();
            }
        }
    }
    // A foto: escolher, ou tirar a de agora.
    p.cabecalho(i18n.tr("Foto", "Avatar"));
    const tem_agora = if (atual) |x| x.avatar != null else false;
    const foto_txt: []const u8 = if (avatar) |a| std.fs.path.basename(a) else if (tirar_avatar) i18n.tr("Sem foto", "No avatar") else if (tem_agora) i18n.tr("A de agora", "The current one") else i18n.tr("A padrão do Discord", "Discord's default");
    _ = d.textClipped(p.dl, p.font(.regular), 13.5, p.x, p.y + 2, ctx.col(.muted), foto_txt, p.w);
    p.y += 26;
    if (p.botao(i18n.tr("Escolher imagem…", "Choose Image…"), .suave, req == 0)) {
        picking = true;
        ctx.act(.pick_image);
    }
    if (avatar != null or tem_agora) {
        p.lado();
        if (p.botao(i18n.tr("Tirar foto", "Remove Avatar"), .suave, req == 0)) {
            if (avatar) |a| ca.free(a);
            avatar = null;
            tirar_avatar = tem_agora;
        }
    }
    const nome = std.mem.trim(u8, std.mem.sliceTo(&nome_buf, 0), " \t\r\n");
    const valido = sv.nomeWebhookValido(nome) and canal_form != 0;
    if (!sv.nomeWebhookValido(nome)) p.nota(i18n.tr("O nome tem de 1 a 80 caracteres, sem \"clyde\" nem \"discord\".", "The name is 1 to 80 characters, without \"clyde\" or \"discord\"."));
    if (falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    const sl = if (req != 0) i18n.tr("Salvando…", "Saving…") else if (atual == null) i18n.tr("Criar webhook", "Create Webhook") else i18n.tr("Salvar alterações", "Save Changes");
    if (p.botao(sl, .primario, req == 0 and valido)) salvar(ctx, atual, nome);
    p.lado();
    if (p.botao(i18n.tr("Cancelar", "Cancel"), .suave, req == 0)) fecharForm();
    const box: d.Rect = .{ .x = x0, .y = box_top, .w = p.w + 28, .h = p.y - box_top + 4 };
    d.border(p.dl, box, ctx.col(.accent).alpha(0.6), ctx.th.radius, 1);
    p.y += 14;
}

fn salvar(ctx: *d.Ctx, atual: ?*const sv.Webhook, nome: []const u8) void {
    const n = ca.dupe(u8, nome) catch return;
    const av: ?[:0]const u8 = if (avatar) |a| (ca.dupeSentinel(u8, a, 0) catch null) else if (tirar_avatar) (ca.dupeSentinel(u8, "", 0) catch null) else null;
    falha = null;
    req = ui.novoReq();
    feito_tipo = .webhook;
    if (atual) |x| {
        alvo = x.id;
        ctx.act(.{ .servidor = .{ .editar_webhook = .{ .req = req, .webhook = x.id, .nome = n, .canal = if (canal_form != x.canal) canal_form else 0, .avatar = av } } });
    } else {
        alvo = 0;
        // Criar não tem "tirar foto": só a escolhida, se houver.
        const so_foto: ?[:0]const u8 = if (av) |a| (if (a.len > 0) a else blk: {
            ca.free(a);
            break :blk null;
        }) else null;
        ctx.act(.{ .servidor = .{ .criar_webhook = .{ .req = req, .channel = canal_form, .nome = n, .avatar = so_foto } } });
    }
}

// --- Webhooks ------------------------------------------------------------------------------------

pub fn paginaWebhooks(p: *ui.Pg) void {
    const ctx = p.ctx;
    if (guild_de != ui.guild) limpar();
    if (recarregar_hooks and hooks_req == 0) {
        recarregar_hooks = false;
        carregarWebhooks(ctx);
    }
    p.titulo(i18n.tr("Webhooks", "Webhooks"));
    p.nota(i18n.tr("Um webhook deixa um serviço (um bot de CI, um feed, um formulário) postar num canal sem ser membro. Quem tem a URL posta: guarde-a como uma senha.", "A webhook lets a service (a CI bot, a feed, a form) post in a channel without being a member. Anyone with its URL can post: keep it like a password."));
    if (!hooks_ok) {
        if (hooks_falhou) {
            p.nota(i18n.tr("Não consegui ler os webhooks.", "Couldn't load the webhooks."));
            if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, hooks_req == 0)) carregarWebhooks(ctx);
        } else {
            w.typingDots(p.dl, p.x + 20, p.y + 10, ctx.col(.muted), ctx.now_ms);
            p.y += 30;
        }
        return;
    }
    if (form_de == novo) form(p, null) else if (p.botao(i18n.tr("Novo webhook", "New Webhook"), .primario, req == 0)) abrirForm(ctx, null);
    var n_entrada: usize = 0;
    var n_seguidos: usize = 0;
    for (hooks) |h| {
        if (h.tipo == 2) n_seguidos += 1 else n_entrada += 1;
    }
    p.divisoria();
    if (n_entrada == 0) p.nota(i18n.tr("Nenhum webhook ainda.", "No webhooks yet."));
    for (hooks, 0..) |*h, i| if (h.tipo != 2) linhaWebhook(p, h, i);
    // Os canais de anúncios de outros servidores que postam aqui.
    p.divisoria();
    p.cabecalho(i18n.tr("Canais seguidos", "Followed Channels"));
    if (n_seguidos == 0) p.nota(i18n.tr("Nenhum canal de anúncios de outro servidor posta aqui. Siga um pelo menu do canal de anúncios (\"Seguir canal…\").", "No announcement channel from another server posts here. Follow one from its channel menu (\"Follow Channel…\")."));
    for (hooks, 0..) |*h, i| if (h.tipo == 2) linhaSeguido(p, h, i);
}

fn linhaWebhook(p: *ui.Pg, h: *const sv.Webhook, i: usize) void {
    const ctx = p.ctx;
    if (form_de == h.id) return form(p, h);
    const alto: f32 = 72;
    const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = alto };
    p.y += alto + 8;
    if (!p.visivel(alto)) return;
    qa.mark(row, "sv-webhook:{s}", .{h.nome});
    d.rect(p.dl, row, ctx.col(.rail).alpha(0.5), ctx.th.radius);
    d.border(p.dl, row, ctx.col(.border), ctx.th.radius, 1);
    // A foto (no CDN fica com o ID do webhook) ou um círculo com a inicial.
    var shown = false;
    if (h.avatar) |hash| {
        var ub: [192]u8 = undefined;
        const px = 40 * ctx.io.*.DisplayFramebufferScale.x;
        const url = if (std.mem.startsWith(u8, hash, "file://")) hash else w.cdnUrl(&ub, .avatar, h.id, hash);
        switch (ctx.images.getStill(url, px, px)) {
            .ready => |t| {
                @import("embeds.zig").imageCover(p.dl, t, .{ .x = row.x + 14, .y = row.y + 16, .w = 40, .h = 40 }, 1, 20, 0);
                shown = true;
            },
            else => {},
        }
    }
    if (!shown) d.circle(p.dl, row.x + 34, row.y + 36, 20, ctx.col(.accent).alpha(0.35));
    _ = d.textClipped(p.dl, p.font(.semibold), 15, row.x + 66, row.y + 12, ctx.col(.text), h.nome, row.w - 360);
    var nb: [80]u8 = undefined;
    var sb: [200]u8 = undefined;
    const quem = if (h.autor != 0) (if (ctx.store.user(h.autor)) |u| u.name else "?") else "?";
    const sub = i18n.fmt(&sb, "{s} · criado por {s}", "{s} · created by {s}", .{ nomeCanal(ctx, &nb, h.canal), quem });
    _ = d.textClipped(p.dl, p.font(.regular), 12.5, row.x + 66, row.y + 38, ctx.col(.muted), sub, row.w - 360);
    // Da direita para a esquerda: excluir, editar e copiar a URL.
    const ocupado = req != 0;
    var x = row.right() - 10;
    const del = if (confirma == h.id) i18n.tr("Confirmar", "Confirm") else i18n.tr("Excluir", "Delete");
    const dw = d.width(p.font(.semibold), 14, del) + 28;
    x -= dw;
    if (ui.botaoEm(ctx, p.dl, 0x6d10 + i * 4, .{ .x = x, .y = row.y + 19, .w = dw, .h = 34 }, del, .perigo, !ocupado)) {
        if (confirma != h.id) confirma = h.id else {
            req = ui.novoReq();
            alvo = h.id;
            feito_tipo = .webhook_fora;
            ctx.act(.{ .servidor = .{ .apagar_webhook = .{ .req = req, .webhook = h.id } } });
        }
    }
    const ed = i18n.tr("Editar", "Edit");
    const ew = d.width(p.font(.semibold), 14, ed) + 28;
    x -= ew + 8;
    if (ui.botaoEm(ctx, p.dl, 0x6d11 + i * 4, .{ .x = x, .y = row.y + 19, .w = ew, .h = 34 }, ed, .suave, !ocupado)) abrirForm(ctx, h);
    if (h.token) |tok| {
        const cp = i18n.tr("Copiar URL", "Copy URL");
        const cw = d.width(p.font(.semibold), 14, cp) + 28;
        x -= cw + 8;
        const cr: d.Rect = .{ .x = x, .y = row.y + 19, .w = cw, .h = 34 };
        qa.mark(cr, "sv-webhook-copiar:{d}", .{h.id});
        if (ui.botaoEm(ctx, p.dl, 0x6d12 + i * 4, cr, cp, .suave, true)) {
            // Só aqui o segredo sai da lista: para a área de transferência, e mais nada.
            var ub: [256]u8 = undefined;
            if (sv.urlWebhook(&ub, h.id, tok)) |url| {
                if (ctx.st.gpa.dupe(u8, url)) |s| ctx.act(.{ .copy = s }) else |_| {}
            } else |_| {}
            std.crypto.secureZero(u8, &ub);
        }
    }
}

fn linhaSeguido(p: *ui.Pg, h: *const sv.Webhook, i: usize) void {
    const ctx = p.ctx;
    const alto: f32 = 60;
    const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = alto };
    p.y += alto + 8;
    if (!p.visivel(alto)) return;
    qa.mark(row, "sv-seguido:{d}", .{h.id});
    d.rect(p.dl, row, ctx.col(.rail).alpha(0.5), ctx.th.radius);
    var tb: [200]u8 = undefined;
    const de = if (h.origem_servidor.len > 0) std.fmt.bufPrint(&tb, "{s} · #{s}", .{ d.utf8Prefix(h.origem_servidor, 60), d.utf8Prefix(h.origem_canal, 60) }) catch h.nome else h.nome;
    _ = d.textClipped(p.dl, p.font(.semibold), 15, row.x + 14, row.y + 9, ctx.col(.text), de, row.w - 200);
    var nb: [80]u8 = undefined;
    var sb: [160]u8 = undefined;
    _ = d.textClipped(p.dl, p.font(.regular), 12.5, row.x + 14, row.y + 33, ctx.col(.muted), i18n.fmt(&sb, "posta em {s}", "posts in {s}", .{nomeCanal(ctx, &nb, h.canal)}), row.w - 200);
    const lbl = if (confirma == h.id) i18n.tr("Confirmar", "Confirm") else i18n.tr("Deixar de seguir", "Unfollow");
    const bw = d.width(p.font(.semibold), 14, lbl) + 28;
    if (ui.botaoEm(ctx, p.dl, 0x6d13 + i * 4, .{ .x = row.right() - bw - 10, .y = row.y + 13, .w = bw, .h = 34 }, lbl, .perigo, req == 0)) {
        if (confirma != h.id) confirma = h.id else {
            req = ui.novoReq();
            alvo = h.id;
            feito_tipo = .webhook_fora;
            ctx.act(.{ .servidor = .{ .apagar_webhook = .{ .req = req, .webhook = h.id } } });
        }
    }
}

// --- Integrações ---------------------------------------------------------------------------------

fn tipoIntegracao(t: []const u8) []const u8 {
    if (std.mem.eql(u8, t, "discord")) return i18n.tr("Bot ou aplicativo", "Bot or app");
    if (std.mem.eql(u8, t, "twitch")) return "Twitch";
    if (std.mem.eql(u8, t, "youtube")) return "YouTube";
    if (std.mem.eql(u8, t, "guild_subscription")) return i18n.tr("Assinaturas do servidor", "Server subscriptions");
    return t;
}

pub fn paginaIntegracoes(p: *ui.Pg) void {
    const ctx = p.ctx;
    if (guild_de != ui.guild) limpar();
    if (recarregar_ints and ints_req == 0) {
        recarregar_ints = false;
        carregarIntegracoes(ctx);
    }
    p.titulo(i18n.tr("Integrações", "Integrations"));
    p.nota(i18n.tr("Bots, aplicativos e contas ligadas ao servidor. Remover um bot também o expulsa, com os webhooks dele.", "Bots, apps and connected accounts in the server. Removing a bot also kicks it, along with its webhooks."));
    if (!ints_ok) {
        if (ints_falhou) {
            p.nota(i18n.tr("Não consegui ler as integrações.", "Couldn't load the integrations."));
            if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, ints_req == 0)) carregarIntegracoes(ctx);
        } else {
            w.typingDots(p.dl, p.x + 20, p.y + 10, ctx.col(.muted), ctx.now_ms);
            p.y += 30;
        }
        return;
    }
    if (ints.len == 0) p.nota(i18n.tr("Nenhuma integração.", "No integrations."));
    for (ints, 0..) |*it, i| linhaIntegracao(p, it, i);
}

fn linhaIntegracao(p: *ui.Pg, it: *const sv.Integracao, i: usize) void {
    const ctx = p.ctx;
    const alto: f32 = 66;
    const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = alto };
    p.y += alto + 8;
    if (!p.visivel(alto)) return;
    qa.mark(row, "sv-integracao:{s}", .{it.nome});
    d.rect(p.dl, row, ctx.col(.rail).alpha(0.5), ctx.th.radius);
    d.border(p.dl, row, ctx.col(.border), ctx.th.radius, 1);
    if (it.bot != 0) w.avatarIn(ctx, p.dl, ui.guild, row.x + 34, row.y + alto / 2, 40, it.bot, .circle, null, 1) else d.circle(p.dl, row.x + 34, row.y + alto / 2, 20, ctx.col(.accent).alpha(0.35));
    _ = d.textClipped(p.dl, p.font(.semibold), 15, row.x + 66, row.y + 11, ctx.col(.text), it.nome, row.w - 260);
    var sb: [220]u8 = undefined;
    const quem = if (it.quem != 0) (if (ctx.store.user(it.quem)) |u| u.name else "?") else "";
    const sub = if (quem.len > 0)
        i18n.fmt(&sb, "{s} · adicionado por {s}{s}", "{s} · added by {s}{s}", .{ tipoIntegracao(it.tipo), quem, if (it.ligada) "" else i18n.tr(" · desligado", " · disabled") })
    else
        std.fmt.bufPrint(&sb, "{s}{s}", .{ tipoIntegracao(it.tipo), if (it.ligada) "" else i18n.tr(" · desligado", " · disabled") }) catch "";
    _ = d.textClipped(p.dl, p.font(.regular), 12.5, row.x + 66, row.y + 36, ctx.col(.muted), sub, row.w - 260);
    const bot = it.bot != 0;
    const lbl = if (confirma == it.id) (if (bot) i18n.tr("Confirmar: expulsar o bot", "Confirm: kick the bot") else i18n.tr("Confirmar", "Confirm")) else i18n.tr("Remover", "Remove");
    const bw = d.width(p.font(.semibold), 14, lbl) + 28;
    if (ui.botaoEm(ctx, p.dl, 0x6d80 + i, .{ .x = row.right() - bw - 10, .y = row.y + (alto - 34) / 2, .w = bw, .h = 34 }, lbl, .perigo, req == 0)) {
        if (confirma != it.id) confirma = it.id else {
            req = ui.novoReq();
            alvo = it.id;
            feito_tipo = .integracao;
            ctx.act(.{ .servidor = .{ .tirar_integracao = .{ .req = req, .guild = ui.guild, .integration = it.id } } });
        }
    }
}
