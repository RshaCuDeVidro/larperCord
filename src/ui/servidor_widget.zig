//! As abas Widget, Link personalizado e Modelo do servidor das configurações do
//! servidor, todas com "Gerenciar servidor" (core/servidor_geral.zig):
//!
//!  - Widget: ligar, o canal do convite (ou nenhum), e copiar o link da API JSON e o
//!    código para pôr num site (GET e PATCH /guilds/{id}/widget).
//!  - Link personalizado (discord.gg/…): só com o recurso VANITY_URL, que vem com o
//!    nível 3 de impulso; sem ele, a aba diz o que falta (e deixa tirar um link que
//!    sobrou). Mudar pede também "Criar convite" (GET e PATCH /guilds/{id}/vanity-url).
//!  - Modelo do servidor: criar (nome e descrição), copiar o link discord.new/…,
//!    sincronizar com o servidor de agora e excluir (/guilds/{id}/templates).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const geral = sv.geral;
const InviteCode = @import("../core/links.zig").InviteCode;
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const gui = @import("servidor_geral.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const bit = sv.bit;

var guild_de: Id = 0;
/// O pedido de mudança em andamento (um por vez) e a resposta dele.
var req: u32 = 0;
var falha: ?ui.Falha = null;
var feito_de: enum { widget, vanity, modelo } = .widget;

// Widget.
var wid_req: u32 = 0;
var wid_ok = false;
var wid_falhou = false;
var wid_on = false;
var wid_canal: Id = 0;
var wid_base_on = false;
var wid_base_canal: Id = 0;
var wid_key: u8 = 0;

// Link personalizado.
var van_req: u32 = 0;
var van_ok = false;
var van_falhou = false;
var van_code: InviteCode = .{};
var van_usos: u32 = 0;
var van_buf: [geral.max_vanity + 1]u8 = @splat(0);

// Modelo.
var mod_req: u32 = 0;
var mod_ok = false;
var mod_falhou = false;
var modelos: []geral.Modelo = &.{};
var nome_buf: [geral.max_nome_modelo * 4 + 1]u8 = @splat(0);
var desc_buf: [geral.max_desc_modelo * 4 + 1]u8 = @splat(0);
var apagar_confirma = false;

pub fn limpar() void {
    guild_de = 0;
    req = 0;
    falha = null;
    wid_req = 0;
    wid_ok = false;
    wid_falhou = false;
    van_req = 0;
    van_ok = false;
    van_falhou = false;
    van_code = .{};
    van_usos = 0;
    @memset(&van_buf, 0);
    mod_req = 0;
    mod_ok = false;
    mod_falhou = false;
    geral.freeModelos(ca, modelos);
    modelos = &.{};
    @memset(&nome_buf, 0);
    @memset(&desc_buf, 0);
    apagar_confirma = false;
}

fn mesmoServidor() void {
    if (guild_de != ui.guild) {
        limpar();
        guild_de = ui.guild;
    }
}

pub fn carregarWidget(ctx: *d.Ctx) void {
    mesmoServidor();
    wid_req = ui.novoReq();
    wid_falhou = false;
    ctx.act(.{ .servidor = .{ .widget = .{ .req = wid_req, .guild = ui.guild } } });
}

pub fn carregarVanity(ctx: *d.Ctx) void {
    mesmoServidor();
    // Sem o recurso não há o que ler (o Discord recusa).
    const cfg = gui.config() orelse return;
    if (!cfg.tem(.vanity)) return;
    van_req = ui.novoReq();
    van_falhou = false;
    ctx.act(.{ .servidor = .{ .vanity = .{ .req = van_req, .guild = ui.guild } } });
}

pub fn carregarModelos(ctx: *d.Ctx) void {
    mesmoServidor();
    mod_req = ui.novoReq();
    mod_falhou = false;
    ctx.act(.{ .servidor = .{ .modelos = .{ .req = mod_req, .guild = ui.guild } } });
}

pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .widget => |x| {
            if (x.req != wid_req) return false;
            wid_req = 0;
            wid_ok = x.ok;
            wid_falhou = !x.ok;
            if (x.ok) {
                wid_on = x.on;
                wid_canal = x.canal;
                wid_base_on = x.on;
                wid_base_canal = x.canal;
            }
            return true;
        },
        .vanity => |x| {
            if (x.req != van_req) return false;
            van_req = 0;
            van_ok = x.ok;
            van_falhou = !x.ok;
            if (x.ok) {
                van_code = x.code;
                van_usos = x.usos;
                @memset(&van_buf, 0);
                @memcpy(van_buf[0..x.code.len], x.code.slice());
            }
            return true;
        },
        .modelos => |x| {
            if (x.req != mod_req) return false;
            mod_req = 0;
            geral.freeModelos(ca, modelos);
            modelos = x.list;
            mod_ok = x.ok;
            mod_falhou = !x.ok;
            return true;
        },
        else => return false,
    }
}

pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0 or f.req != req) return false;
    req = 0;
    if (!f.ok) {
        falha = ui.Falha.de(f);
        const er = sv.erro(f.status, f.code);
        st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(er.pt, er.en)});
        return true;
    }
    falha = null;
    apagar_confirma = false;
    st.showToast(now_ms, false, "salvo", "saved", .{});
    recarregar = feito_de;
    return true;
}

var recarregar: ?@TypeOf(feito_de) = null;

fn manda(ctx: *d.Ctx, de: @TypeOf(feito_de), cmd: sv.Cmd) void {
    feito_de = de;
    req = cmd.reqDe();
    falha = null;
    ctx.act(.{ .servidor = cmd });
}

fn copiar(ctx: *d.Ctx, s: []const u8) void {
    if (ctx.st.gpa.dupe(u8, s)) |t| ctx.act(.{ .copy = t }) else |_| {}
}

fn espera(p: *ui.Pg, pedindo: u32, falhou: bool, ok: bool, comp: *const fn (*d.Ctx) void) bool {
    if (ok) return true;
    if (falhou) {
        p.nota(i18n.tr("Não consegui ler isso do Discord.", "Couldn't load this from Discord."));
        if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, pedindo == 0)) comp(p.ctx);
    } else {
        w.typingDots(p.dl, p.x + 20, p.y + 10, p.ctx.col(.muted), p.ctx.now_ms);
        p.y += 30;
    }
    return false;
}

// --- Widget ----------------------------------------------------------------------------------

pub fn paginaWidget(p: *ui.Pg) void {
    const ctx = p.ctx;
    mesmoServidor();
    if (recarregar) |r| if (r == .widget and wid_req == 0) {
        recarregar = null;
        carregarWidget(ctx);
    };
    p.titulo(i18n.tr("Widget do servidor", "Server Widget"));
    p.nota(i18n.tr("Um quadro com o servidor, quem está online e um botão de entrar, para pôr num site.", "A box with the server, who's online and a join button, to put on a website."));
    if (!espera(p, wid_req, wid_falhou, wid_ok, carregarWidget)) return;
    const on = req == 0;
    _ = p.interruptor(i18n.tr("Ligar o widget do servidor", "Enable Server Widget"), "", &wid_on, on);
    p.cabecalho(i18n.tr("Canal do convite", "Invite Channel"));
    if (gui.seletorCanal(p, &wid_key, 0x4600, "sv-widget-canal", wid_canal, .qualquer, i18n.tr("Sem convite", "No Invite"), false, on)) |id| wid_canal = id;
    if (feito_de == .widget) if (falha) |f| {
        p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    };
    const mudou = wid_on != wid_base_on or wid_canal != wid_base_canal;
    if (p.botao(if (req != 0 and feito_de == .widget) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar o widget", "Save Widget"), .primario, on and mudou)) {
        manda(ctx, .widget, .{ .salvar_widget = .{ .req = ui.novoReq(), .guild = ui.guild, .on = wid_on, .canal = wid_canal } });
    }
    p.divisoria();
    p.cabecalho(i18n.tr("ID do servidor", "Server ID"));
    var ib: [32]u8 = undefined;
    const ids = std.fmt.bufPrint(&ib, "{d}", .{ui.guild}) catch "";
    _ = d.textClipped(p.dl, ctx.mono.get(.regular), 14, p.x, p.y, ctx.col(.text), ids, p.w);
    p.y += 26;
    var b: [400]u8 = undefined;
    if (p.botao(i18n.tr("Copiar o ID", "Copy ID"), .suave, true)) copiar(ctx, ids);
    p.lado();
    if (p.botao(i18n.tr("Copiar o link da API JSON", "Copy JSON API Link"), .suave, true)) copiar(ctx, geral.jsonWidget(&b, ui.guild) catch "");
    p.lado();
    if (p.botao(i18n.tr("Copiar o código para um site", "Copy Embed Code"), .suave, true)) copiar(ctx, geral.codigoWidget(&b, ui.guild) catch "");
    if (!wid_base_on) p.nota(i18n.tr("O link e o código só mostram algo com o widget ligado e salvo.", "The link and the code only show something once the widget is enabled and saved."));
}

// --- Link personalizado -----------------------------------------------------------------------

pub fn paginaVanity(p: *ui.Pg) void {
    const ctx = p.ctx;
    mesmoServidor();
    p.titulo(i18n.tr("Link de convite personalizado", "Custom Invite Link"));
    if (!gui.esperaConfig(p)) return;
    const cfg = gui.config().?;
    if (recarregar) |r| if (r == .vanity and van_req == 0) {
        recarregar = null;
        carregarVanity(ctx);
        gui.carregar(ctx);
    };
    if (!cfg.tem(.vanity)) {
        var sb: [200]u8 = undefined;
        p.nota(i18n.tr("Um endereço fácil de lembrar, como discord.gg/seu-servidor. Vem com o nível 3 de impulso do servidor.", "An easy-to-remember address like discord.gg/your-server. It comes with server boost level 3."));
        p.nota(i18n.fmt(&sb, "Este servidor está no nível {d}.", "This server is at level {d}.", .{cfg.nivel}));
        // Sem o recurso, um link que sobrou só dá para tirar.
        if (cfg.vanity.len > 0) {
            var vb: [64]u8 = undefined;
            p.nota(i18n.fmt(&vb, "Ainda há um link: discord.gg/{s}", "There's still a link: discord.gg/{s}", .{cfg.vanity.slice()}));
            if (feito_de == .vanity) if (falha) |f| {
                p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
            };
            if (p.botao(i18n.tr("Tirar o link", "Remove Link"), .perigo, req == 0)) manda(ctx, .vanity, .{ .salvar_vanity = .{ .req = ui.novoReq(), .guild = ui.guild, .code = .{} } });
        }
        return;
    }
    if (!van_ok and van_req == 0 and !van_falhou) carregarVanity(ctx);
    if (!espera(p, van_req, van_falhou, van_ok, carregarVanity)) return;
    const e = ui.euEm(ctx.store, ui.guild);
    const pode = e.tem(bit.manage_guild) and e.tem(bit.create_instant_invite);
    if (!pode) p.nota(i18n.tr("Mudar o link pede também \"Criar convite\".", "Changing the link also needs \"Create Invite\"."));
    const on = req == 0 and pode;
    _ = p.campo(i18n.tr("discord.gg/", "discord.gg/"), "##sv-vanity", i18n.trZ("seu-servidor", "your-server").ptr, &van_buf, on);
    const novo = std.mem.trim(u8, std.mem.sliceTo(&van_buf, 0), " ");
    const valido = geral.vanityValido(novo) and novo.len > 0;
    if (!geral.vanityValido(novo)) p.nota(i18n.tr("De 2 a 25 letras, números ou \"-\".", "2 to 25 letters, numbers or \"-\"."));
    if (van_code.len > 0) {
        var ub: [80]u8 = undefined;
        p.nota(i18n.fmt(&ub, "Agora: discord.gg/{s} · {d} usos", "Now: discord.gg/{s} · {d} uses", .{ van_code.slice(), van_usos }));
    }
    if (feito_de == .vanity) if (falha) |f| {
        p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    };
    const igual = std.ascii.eqlIgnoreCase(novo, van_code.slice());
    if (p.botao(if (req != 0 and feito_de == .vanity) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar o link", "Save Link"), .primario, on and valido and !igual)) {
        manda(ctx, .vanity, .{ .salvar_vanity = .{ .req = ui.novoReq(), .guild = ui.guild, .code = InviteCode.init(novo) } });
    }
    if (van_code.len > 0) {
        p.lado();
        if (p.botao(i18n.tr("Copiar o link", "Copy Link"), .suave, true)) {
            var lb: [64]u8 = undefined;
            copiar(ctx, std.fmt.bufPrint(&lb, "https://discord.gg/{s}", .{van_code.slice()}) catch "");
        }
        p.lado();
        if (p.botao(i18n.tr("Tirar o link", "Remove Link"), .perigo, on)) manda(ctx, .vanity, .{ .salvar_vanity = .{ .req = ui.novoReq(), .guild = ui.guild, .code = .{} } });
    }
}

// --- Modelo ------------------------------------------------------------------------------------

pub fn paginaModelo(p: *ui.Pg) void {
    const ctx = p.ctx;
    mesmoServidor();
    if (recarregar) |r| if (r == .modelo and mod_req == 0) {
        recarregar = null;
        carregarModelos(ctx);
    };
    p.titulo(i18n.tr("Modelo do servidor", "Server Template"));
    p.nota(i18n.tr("Um link que cria um servidor novo com os mesmos canais, cargos e permissões deste (sem as mensagens nem as pessoas).", "A link that creates a new server with this one's channels, roles and permissions (no messages, no members)."));
    if (!espera(p, mod_req, mod_falhou, mod_ok, carregarModelos)) return;
    const on = req == 0;
    if (modelos.len == 0) {
        _ = p.campo(i18n.tr("Nome do modelo", "Template name"), "##sv-modelo-nome", i18n.trZ("Até 100 caracteres", "Up to 100 characters").ptr, &nome_buf, on);
        _ = p.campo(i18n.tr("Descrição (opcional)", "Description (optional)"), "##sv-modelo-desc", i18n.trZ("Até 120 caracteres", "Up to 120 characters").ptr, &desc_buf, on);
        const nome = std.mem.sliceTo(&nome_buf, 0);
        const desc = std.mem.sliceTo(&desc_buf, 0);
        const valido = geral.modeloValido(nome, desc);
        if (falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
        if (p.botao(if (req != 0) i18n.tr("Criando…", "Creating…") else i18n.tr("Criar o modelo", "Generate Template"), .primario, on and valido)) {
            const n = ca.dupe(u8, nome) catch return;
            const dsc = ca.dupe(u8, desc) catch {
                ca.free(n);
                return;
            };
            manda(ctx, .modelo, .{ .criar_modelo = .{ .req = ui.novoReq(), .guild = ui.guild, .nome = n, .descricao = dsc } });
        }
        return;
    }
    const m = &modelos[0];
    _ = d.textClipped(p.dl, p.font(.bold), 16, p.x, p.y, ctx.col(.text), m.nome, p.w);
    p.y += 26;
    if (m.descricao.len > 0) p.nota(m.descricao);
    var lb: [80]u8 = undefined;
    const link = geral.urlModelo(&lb, m.code.slice()) catch "";
    const lr: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 22 };
    qa.mark(lr, "sv-modelo-link", .{});
    _ = d.textClipped(p.dl, ctx.mono.get(.regular), 14, p.x, p.y, ctx.col(.accent), link, p.w);
    p.y += 28;
    var sb: [200]u8 = undefined;
    var tb: [64]u8 = undefined;
    const now_s = @divTrunc(ctx.now_ms, 1000);
    p.nota(i18n.fmt(&sb, "Usado {d} vezes · sincronizado {s}", "Used {d} times · synced {s}", .{ m.usos, if (m.atualizado_s != 0) w.stamp(&tb, m.atualizado_s, now_s) else "—" }));
    if (m.desatualizado) p.nota(i18n.tr("O servidor mudou depois da última sincronização: quem usar o link recebe o servidor de antes.", "The server changed since the last sync: whoever uses the link gets the older version."));
    if (falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    if (p.botao(i18n.tr("Copiar o link", "Copy Link"), .primario, true)) copiar(ctx, link);
    p.lado();
    if (p.botao(i18n.tr("Sincronizar", "Sync Template"), .suave, on)) manda(ctx, .modelo, .{ .sincronizar_modelo = .{ .req = ui.novoReq(), .guild = ui.guild, .code = m.code } });
    p.lado();
    const al = if (apagar_confirma) i18n.tr("Clique de novo para excluir", "Click again to delete") else i18n.tr("Excluir o modelo", "Delete Template");
    if (p.botao(al, .perigo, on)) {
        if (!apagar_confirma) apagar_confirma = true else manda(ctx, .modelo, .{ .apagar_modelo = .{ .req = ui.novoReq(), .guild = ui.guild, .code = m.code } });
    }
}
