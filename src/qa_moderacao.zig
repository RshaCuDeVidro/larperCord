//! QA da moderação (QA_SUITE=moderacao): o que aparece no menu de cada pessoa
//! conforme a hierarquia, a confirmação com motivo, o pedido que sairia para o
//! Discord (método, caminho, corpo e o cabeçalho do motivo), a pessoa saindo da
//! lista, o reloginho de castigo, silenciar na call, revogar um banimento e o apelido
//! (o nosso, pelo menu do servidor e pelo nosso menu, e o de quem está abaixo).
//! No primeiro servidor somos donos; no terceiro (gw.mod_guild), da Moderação.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const gw = @import("net/fake_gateway.zig");
const mod_ui = @import("ui/moderacao.zig");
const apelido_ui = @import("ui/apelido_servidor.zig");
const fake_conta = @import("net/fake_conta.zig");
const Id = @import("core/types.zig").Id;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn rclick(k: []const u8) Op {
    return .{ .rclick = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 5000 } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}
const esc: Op = .{ .key = .{ .key = c.ImGuiKey_Escape } };

const dono = gw.guildId(0);
const moderado = gw.guildId(gw.mod_guild);

fn toDono(app: *App) void {
    app.st.popup = .none;
    app.handle(.{ .open_message = .{ .channel = gw.channelId(0, 4), .id = 0 } });
}
fn toModerado(app: *App) void {
    app.st.popup = .none;
    app.handle(.{ .open_message = .{ .channel = gw.channelId(gw.mod_guild, 4), .id = 0 } });
}
fn closePopup(app: *App) void {
    app.st.popup = .none;
}

/// O último pedido como sairia para o Discord.
fn lastReq() []const u8 {
    const n = gw.sent.mod_len.load(.acquire);
    return gw.sent.mod_req[0..@min(n, gw.sent.mod_req.len)];
}
fn reqIs(want: []const u8) bool {
    return std.mem.eql(u8, lastReq(), want);
}

fn inList(app: *App, guild: Id, user: Id) bool {
    const ml = app.store.memberList(guild) orelse return false;
    for (ml.items.items) |it| if (it == .member and it.member.user == user) return true;
    return false;
}

fn listaModerado(app: *App) bool {
    return app.st.guild == moderado and qa.find("member:1002") != null and qa.find("member:1001") != null;
}
fn listaDono(app: *App) bool {
    return app.st.guild == dono and qa.find("member:1002") != null and qa.find("member:1007") != null;
}
fn menuOpen(app: *App) bool {
    return app.st.popup == .menu and qa.find("menu:Perfil") != null;
}
fn modItemsAbaixo(app: *App) bool {
    return menuOpen(app) and qa.find("menu-has:Expulsar…") != null and qa.find("menu-has:Banir…") != null and qa.find("menu-has:Castigar…") != null;
}
/// O cargo não deixa: nada de expulsar, banir nem castigar.
fn semCastigos(app: *App) bool {
    return menuOpen(app) and qa.find("menu-has:Expulsar…") == null and qa.find("menu-has:Banir…") == null and qa.find("menu-has:Castigar…") == null;
}
/// Silenciar e ensurdecer no servidor (ou tirar) não olham cargo: aparecem para quem
/// está na call do servidor, seja quem for.
fn vozSemCargo(app: *App, user: Id) bool {
    if (app.store.voiceChannelOf(user, moderado) == 0) return false;
    const mudo = qa.find("menu-has:Silenciar no servidor") != null or qa.find("menu-has:Tirar silêncio do servidor") != null;
    const surdo = qa.find("menu-has:Ensurdecer no servidor") != null or qa.find("menu-has:Tirar surdez do servidor") != null;
    return semCastigos(app) and mudo and surdo;
}
fn donoSoVoz(app: *App) bool {
    return vozSemCargo(app, 1001);
}
fn mesmoCargoSoVoz(app: *App) bool {
    return vozSemCargo(app, 1003);
}
fn mutouDono(app: *App) bool {
    var b: [96]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1001\n{{\"mute\":true}}\n", .{moderado}) catch return false;
    return reqIs(want) and app.store.voiceFlags(1001).mute;
}
fn vozItems(app: *App) bool {
    return menuOpen(app) and qa.find("menu-has:Silenciar no servidor") != null and qa.find("menu-has:Ensurdecer no servidor") != null;
}
fn mutou(app: *App) bool {
    var b: [96]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1005\n{{\"mute\":true}}\n", .{moderado}) catch return false;
    return reqIs(want) and app.store.voiceFlags(1005).mute;
}
fn desmutarAparece(app: *App) bool {
    return menuOpen(app) and qa.find("menu-has:Tirar silêncio do servidor") != null;
}
fn desmutou(app: *App) bool {
    var b: [96]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1005\n{{\"mute\":false}}\n", .{moderado}) catch return false;
    return reqIs(want) and !app.store.voiceFlags(1005).mute;
}
/// Os menus sem submenus (o de quem está na call, com a moderação, volta a ser o mais
/// comprido que há) e de volta com eles.
fn menusPlanos(app: *App) void {
    app.st.settings.menu_submenus = false;
}
fn menusAgrupados(app: *App) void {
    app.st.settings.menu_submenus = true;
}
/// O menu de quem está na call, com a moderação (o mais comprido que há), aberto
/// direto: numa janela baixa a lista de membros nem mostra essa pessoa.
fn openLongMenu(app: *App) void {
    app.st.popup = .{ .menu = .{ .kind = .user, .id = 1005, .x = 600, .y = 120 } };
}
fn wheelDown(app: *App) void {
    c.ImGuiIO_AddMouseWheelEvent(app.io, 0, -60);
}
/// O item mais de baixo do menu aberto.
fn lastItem(buf: *[56]u8) ?[]const u8 {
    var keys: [48][56]u8 = undefined;
    var lens: [48]u8 = undefined;
    const n = qa.keysWith(&.{"menu:"}, &keys, &lens);
    var best: ?usize = null;
    var best_y: f32 = -1e9;
    for (0..n) |i| {
        const r = qa.find(keys[i][0..lens[i]]) orelse continue;
        if (r.y > best_y) {
            best_y = r.y;
            best = i;
        }
    }
    const b = best orelse return null;
    buf.* = keys[b];
    return buf[0..lens[b]];
}
fn menuFits(app: *App) bool {
    if (app.st.popup != .menu) return false;
    const r = qa.find("popup-menu") orelse return false;
    if (r.y < 0 or r.bottom() > app.io.*.DisplaySize.y) return false;
    var b: [56]u8 = undefined;
    const last = lastItem(&b) orelse return false;
    const full = qa.find(last) orelse return false;
    // Não coube tudo: o último item ainda está (ao menos em parte) escondido embaixo.
    const vis = qa.visiblePart(last) orelse return true;
    return vis.h < full.h;
}
fn menuScrolled(app: *App) bool {
    if (app.st.popup != .menu) return false;
    var b: [56]u8 = undefined;
    const last = lastItem(&b) orelse return false;
    const full = qa.find(last) orelse return false;
    const vis = qa.visiblePart(last) orelse return false;
    return vis.h >= full.h - 0.5;
}
fn bansNoMenu(app: *App) bool {
    return app.st.popup == .menu and qa.find("menu-has:Banimentos") != null;
}
fn semBansNoMenu(app: *App) bool {
    return app.st.popup == .menu and qa.find("menu:Marcar como lido") != null and qa.find("menu-has:Banimentos") == null;
}

fn cartao(app: *App) bool {
    return app.st.popup == .profile and qa.find("profile-more") != null;
}

fn dialogo(app: *App) bool {
    return app.st.popup == .moderacao and qa.find("mod-dialog") != null and qa.find("mod-motivo") != null and qa.find("mod-confirm") != null;
}
fn expulsou(app: *App) bool {
    var b: [128]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "DELETE /guilds/{d}/members/1002\n\nX-Audit-Log-Reason: flood%20no%20%23geral", .{dono}) catch return false;
    return reqIs(want) and app.st.popup == .none and !inList(app, dono, 1002) and qa.find("member:1002") == null;
}
var mods_before: u64 = 0;
fn noteMods(_: *App) void {
    mods_before = gw.sent.mods.load(.acquire);
}
fn cancelou(app: *App) bool {
    return app.st.popup == .none and gw.sent.mods.load(.acquire) == mods_before and inList(app, dono, 1007);
}
fn recusou(app: *App) bool {
    return app.st.popup == .moderacao and qa.find("mod-erro") != null and inList(app, dono, gw.bot_user);
}
fn castigou(app: *App) bool {
    var b: [96]u8 = undefined;
    const head = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1007\n{{\"communication_disabled_until\":\"", .{dono}) catch return false;
    const mi = app.store.memberInfo(dono, 1007) orelse return false;
    const now_s = @divTrunc(gw.nowMs(), 1000);
    // Uma hora a partir de agora (com folga para o tempo do QA).
    const ok_time = @as(i64, mi.timeout_s) > now_s + 3500 and @as(i64, mi.timeout_s) <= now_s + 3600;
    return std.mem.startsWith(u8, lastReq(), head) and std.mem.endsWith(u8, lastReq(), ".000Z\"}\n") and ok_time and
        app.st.popup == .none and qa.find("timeout-badge") != null;
}
fn removerAparece(app: *App) bool {
    return menuOpen(app) and qa.find("menu-has:Remover castigo…") != null and qa.find("menu-has:Castigar…") == null;
}
fn descastigou(app: *App) bool {
    var b: [96]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1007\n{{\"communication_disabled_until\":null}}\n", .{dono}) catch return false;
    const mi = app.store.memberInfo(dono, 1007) orelse return false;
    return reqIs(want) and mi.timeout_s == 0 and qa.find("timeout-badge") == null;
}
fn baniu(app: *App) bool {
    var b: [128]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PUT /guilds/{d}/bans/1004\n{{\"delete_message_seconds\":86400}}\nX-Audit-Log-Reason: spam", .{dono}) catch return false;
    return reqIs(want) and app.st.popup == .none and !inList(app, dono, 1004);
}
fn banido(list: []const @import("core/event.zig").Ban, user: Id) bool {
    for (list) |b| if (b.user == user) return true;
    return false;
}
fn bansAbertos(app: *App) bool {
    const list = mod_ui.banidos();
    return app.st.popup == .moderacao and qa.find("bans-panel") != null and banido(list, gw.banned_user) and banido(list, 1004) and
        qa.find("ban:1010") != null and qa.find("unban:1004") != null;
}
fn revogou(app: *App) bool {
    var b: [96]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "DELETE /guilds/{d}/bans/1010\n\n", .{dono}) catch return false;
    return reqIs(want) and !banido(mod_ui.banidos(), gw.banned_user) and qa.find("ban:1010") == null and
        app.st.popup == .moderacao and banido(mod_ui.banidos(), 1004);
}
fn fechou(app: *App) bool {
    return app.st.popup == .none;
}

// --- Apelido ------------------------------------------------------------------------

fn apelidoDe(app: *App, guild: Id, user: Id) ?[]const u8 {
    const f = app.store.face(guild, user) orelse return null;
    return f.nick;
}
fn semApelidoDe(app: *App, guild: Id, user: Id) bool {
    return apelidoDe(app, guild, user) == null;
}
/// Solto no menu (fora de um grupo): a linha dele tem a marca "menu:".
fn apelidoSolto(app: *App) bool {
    return app.st.popup == .menu and qa.find("menu:Mudar apelido…") != null;
}
fn apelidoNoServidor(app: *App) bool {
    return apelidoSolto(app) and app.st.popup.menu.kind == .guild and qa.find("menu:Marcar como lido") != null;
}
fn apelidoNoNossoMenu(app: *App) bool {
    return apelidoSolto(app) and menuOpen(app) and app.st.popup.menu.id == gw.me_id;
}
fn apelidoNaModeracao(app: *App) bool {
    return menuOpen(app) and qa.find("menu-has:Mudar apelido…") != null and qa.find("menu:Mudar apelido…") == null and
        qa.find("menu-has:Expulsar…") != null;
}
fn semItemApelido(app: *App) bool {
    return menuOpen(app) and qa.find("menu-has:Mudar apelido…") == null;
}
fn janela(app: *App, user: Id) bool {
    return app.st.popup == .apelido_servidor and app.st.popup.apelido_servidor.user == user and
        qa.find("apelido-servidor") != null and qa.find("apelido-servidor-input") != null and qa.find("apelido-servidor:salvar") != null;
}
fn janelaPropria(app: *App) bool {
    return janela(app, gw.me_id) and app.st.popup.apelido_servidor.guild == moderado and apelido_ui.qaApelido().len == 0 and
        qa.find("apelido-servidor-motivo") == null and qa.find("apelido-servidor:tirar") == null;
}
fn proprioMudou(app: *App) bool {
    const n = apelidoDe(app, moderado, gw.me_id) orelse return false;
    return app.st.popup == .none and std.mem.eql(u8, fake_conta.sent.body(), "{\"nick\":\"Moderadora\"}") and std.mem.eql(u8, n, "Moderadora") and
        std.mem.eql(u8, app.store.nameIn(moderado, gw.me_id) orelse "", "Moderadora");
}
fn janelaPropriaCom(app: *App) bool {
    return janela(app, gw.me_id) and std.mem.eql(u8, apelido_ui.qaApelido(), "Moderadora") and qa.find("apelido-servidor:tirar") != null;
}
fn proprioTirou(app: *App) bool {
    return app.st.popup == .none and std.mem.eql(u8, fake_conta.sent.body(), "{\"nick\":null}") and semApelidoDe(app, moderado, gw.me_id) and
        std.mem.eql(u8, app.store.nameIn(moderado, gw.me_id) orelse "", "rsha");
}
fn janelaOutro(app: *App) bool {
    return janela(app, 1002) and apelido_ui.qaApelido().len == 0 and qa.find("apelido-servidor-motivo") != null;
}
fn outroMudou(app: *App) bool {
    var b: [160]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1002\n{{\"nick\":\"Novato\"}}\nX-Audit-Log-Reason: nome%20ofensivo", .{moderado}) catch return false;
    const n = apelidoDe(app, moderado, 1002) orelse return false;
    return reqIs(want) and app.st.popup == .none and std.mem.eql(u8, n, "Novato") and qa.find("member:1002") != null;
}
fn janelaOutroCom(app: *App) bool {
    return janela(app, 1002) and std.mem.eql(u8, apelido_ui.qaApelido(), "Novato") and qa.find("apelido-servidor:tirar") != null;
}
fn escFechouSemPedido(app: *App) bool {
    return app.st.popup == .none and gw.sent.mods.load(.acquire) == mods_before and std.mem.eql(u8, apelidoDe(app, moderado, 1002) orelse "", "Novato");
}
fn outroTirou(app: *App) bool {
    var b: [128]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1002\n{{\"nick\":null}}\n", .{moderado}) catch return false;
    return reqIs(want) and app.st.popup == .none and semApelidoDe(app, moderado, 1002);
}
fn janelaBot(app: *App) bool {
    return janela(app, gw.bot_user) and qa.find("apelido-servidor-motivo") != null;
}
fn escala125(app: *App) void {
    app.st.settings.ui_scale = 1.25;
}
fn escala100(app: *App) void {
    app.st.settings.ui_scale = 1;
}
/// O erro, os botões e a caixa dentro da janela, e a janela dentro da tela.
fn apelidoRecusadoGrande(app: *App) bool {
    if (app.ui_size != 1.25 or !janela(app, gw.bot_user)) return false;
    const w = qa.find("apelido-servidor") orelse return false;
    if (w.y < 0 or w.bottom() > app.io.*.DisplaySize.y) return false;
    for ([_][]const u8{ "apelido-servidor-erro", "apelido-servidor-input", "apelido-servidor-motivo", "apelido-servidor:salvar", "apelido-servidor:cancelar" }) |k| {
        const r = qa.find(k) orelse return false;
        if (r.x < w.x or r.right() > w.right() or r.y < w.y or r.bottom() > w.bottom()) return false;
    }
    // O erro acaba antes dos botões.
    const e = qa.find("apelido-servidor-erro").?;
    return e.bottom() <= qa.find("apelido-servidor:salvar").?.y;
}
fn listaDonoBot(app: *App) bool {
    return app.st.guild == dono and qa.find("member:1012") != null;
}
fn apelidoRecusado(app: *App) bool {
    var b: [128]u8 = undefined;
    const want = std.fmt.bufPrint(&b, "PATCH /guilds/{d}/members/1012\n{{\"nick\":\"robo\"}}\n", .{dono}) catch return false;
    return reqIs(want) and janela(app, gw.bot_user) and qa.find("apelido-servidor-erro") != null and
        !std.mem.eql(u8, apelidoDe(app, dono, gw.bot_user) orelse "", "robo");
}

fn abrirNoTema(app: *App) void {
    mod_ui.qaAbrirExpulsar(&app.st, dono, 1002);
}

/// No QA de cada tema: o diálogo de confirmação, para ver se combina com o tema.
pub const ops_theme = [_]Op{
    run(abrirNoTema),
    expect("o diálogo de moderação abre", dialogo),
    .{ .wait = 250 },
    .{ .shot = "tema-moderacao" },
    click("mod-cancel"),
    expect("cancelar fecha o diálogo de moderação", fechou),
};

pub const ops = [_]Op{
    s("moderação: o que aparece conforme a hierarquia"),
    run(toModerado),
    expect("no servidor em que somos da Moderação, a lista de membros carrega", listaModerado),
    rclick("member:1002"),
    expect("alguém de cargo abaixo: expulsar, banir e castigar aparecem", modItemsAbaixo),
    click("menu-grupo:Moderação"),
    .{ .shot = "moderacao-menu" },
    esc,
    esc,
    rclick("member:1001"),
    expect("o dono, na call: nada de expulsar, banir nem castigar, mas silenciar e ensurdecer no servidor sim", donoSoVoz),
    esc,
    rclick("member:1003"),
    expect("mesmo cargo que o nosso, na call: só silenciar e ensurdecer no servidor", mesmoCargoSoVoz),
    esc,
    rclick("voice-member:502014:1001"),
    R.subMenu("Moderação", "Silenciar no servidor"),
    expect("silenciar o dono manda PATCH {\"mute\":true} (como no app do celular)", mutouDono),
    rclick("voice-member:502014:1005"),
    expect("na call, abaixo de nós: silenciar e ensurdecer no servidor", vozItems),
    R.subMenu("Moderação", "Silenciar no servidor"),
    expect("silenciar manda PATCH {\"mute\":true} e o ícone da call muda", mutou),
    rclick("voice-member:502014:1005"),
    expect("silenciada: o menu oferece tirar o silêncio", desmutarAparece),
    R.subMenu("Moderação", "Tirar silêncio do servidor"),
    expect("tirar o silêncio manda {\"mute\":false}", desmutou),
    rclick("voice-member:502014:1003"),
    expect("na call, com o mesmo cargo: silenciar e ensurdecer no servidor aparecem", mesmoCargoSoVoz),
    esc,
    .{ .resize = .{ 1280, 380 } },
    .{ .wait = 300 },
    run(menusPlanos),
    run(openLongMenu),
    expect("janela baixa: o menu comprido (sem submenus) para na altura da janela", menuFits),
    .{ .shot = "moderacao-menu-janela-baixa" },
    .{ .hover = .{ .mark = "popup-menu" } },
    run(wheelDown),
    expect("e os itens rolam até o último", menuScrolled),
    esc,
    run(menusAgrupados),
    .{ .resize = .{ 1280, 800 } },
    .{ .wait = 300 },
    rclick("guild-header"),
    expect("quem pode banir vê os banimentos no menu do servidor", bansNoMenu),
    esc,
    rclick("guild:501000"),
    expect("sem permissão de banir, o menu do servidor não tem banimentos", semBansNoMenu),
    esc,

    s("moderação: expulsar, com confirmação e motivo"),
    run(toDono),
    expect("no nosso servidor, a lista de membros carrega", listaDono),
    click("member:1007"),
    expect("o cartão de perfil tem o botão de mais opções", cartao),
    click("profile-more"),
    expect("o ⋯ do cartão abre o menu com a moderação", modItemsAbaixo),
    esc,
    rclick("member:1007"),
    R.subMenu("Moderação", "Expulsar…"),
    expect("expulsar pede confirmação, com o campo de motivo", dialogo),
    run(noteMods),
    click("mod-cancel"),
    expect("cancelar não manda nada e a pessoa fica", cancelou),
    rclick("member:1002"),
    R.subMenu("Moderação", "Expulsar…"),
    expect("o diálogo abre de novo", dialogo),
    .{ .text = "flood no #geral" },
    .{ .wait = 100 },
    .{ .shot = "moderacao-expulsar" },
    click("mod-confirm"),
    expect("manda DELETE com o motivo em URL, fecha e a pessoa sai da lista", expulsou),

    s("moderação: o Discord recusa"),
    rclick("member:1012"),
    R.subMenu("Moderação", "Expulsar…"),
    click("mod-confirm"),
    expect("sem permissão (50013): o diálogo explica e a pessoa fica", recusou),
    .{ .shot = "moderacao-erro" },
    click("mod-cancel"),
    expect("cancelar fecha", fechou),

    s("moderação: castigo"),
    rclick("member:1007"),
    R.subMenu("Moderação", "Castigar…"),
    expect("castigar abre o diálogo", dialogo),
    click("mod-castigo:3600"),
    click("mod-confirm"),
    expect("1 h: PATCH com a hora ISO e o reloginho aparece na lista", castigou),
    .{ .shot = "moderacao-castigo" },
    rclick("member:1007"),
    expect("de castigo: o menu oferece remover", removerAparece),
    R.subMenu("Moderação", "Remover castigo…"),
    expect("remover abre o diálogo", dialogo),
    click("mod-confirm"),
    expect("remover manda null e o reloginho some", descastigou),

    s("moderação: banir e revogar"),
    rclick("member:1004"),
    R.subMenu("Moderação", "Banir…"),
    expect("banir abre o diálogo", dialogo),
    click("mod-apagar:86400"),
    click("mod-motivo"),
    .{ .text = "spam" },
    click("mod-confirm"),
    expect("manda PUT com as mensagens a apagar e o motivo, e a pessoa sai", baniu),
    rclick("guild:500000"),
    R.subMenu("Gerenciar", "Banimentos"),
    expect("a lista de banimentos mostra quem já estava e quem acabou de ser banido", bansAbertos),
    .{ .wait = 150 },
    .{ .shot = "moderacao-banimentos" },
    click("unban:1010"),
    expect("revogar manda DELETE e tira da lista", revogou),
    click("bans-close"),
    expect("fechar", fechou),

    s("moderação: o nosso apelido, solto no menu do servidor e no nosso"),
    run(toModerado),
    expect("no servidor em que somos da Moderação, a lista de membros carrega", listaModerado),
    rclick("guild-header"),
    expect("o menu do servidor tem \"Mudar apelido…\" solto, fora dos grupos", apelidoNoServidor),
    .{ .shot = "apelido-menu-servidor" },
    click("menu:Mudar apelido…"),
    expect("a janela pequena abre vazia (sem apelido), sem motivo e sem \"Tirar apelido\"", janelaPropria),
    .{ .text = "  Moderadora " },
    .{ .wait = 100 },
    .{ .shot = "apelido-proprio" },
    .{ .key = .{ .key = c.ImGuiKey_Enter } },
    expect("Enter manda PATCH /members/@me com o apelido sem os espaços, fecha e o nome muda na hora", proprioMudou),
    rclick("member:1000"),
    expect("no nosso menu, \"Mudar apelido…\" solto", apelidoNoNossoMenu),
    click("menu:Mudar apelido…"),
    expect("abre com o apelido de agora e o botão de tirar", janelaPropriaCom),
    click("apelido-servidor:tirar"),
    expect("tirar manda {\"nick\":null} e o nome de sempre volta", proprioTirou),

    s("moderação: o apelido dos outros, conforme a hierarquia"),
    rclick("member:1002"),
    expect("alguém de cargo abaixo: \"Mudar apelido…\" em Moderação", apelidoNaModeracao),
    R.subMenu("Moderação", "Mudar apelido…"),
    expect("a janela abre vazia, com o campo do motivo", janelaOutro),
    .{ .text = "Novato" },
    click("apelido-servidor-motivo"),
    .{ .text = "nome ofensivo" },
    .{ .wait = 100 },
    .{ .shot = "apelido-outro" },
    click("apelido-servidor:salvar"),
    expect("manda PATCH /members/1002 com o apelido e o motivo em URL, e a lista mostra o novo", outroMudou),
    rclick("member:1001"),
    expect("o dono: sem \"Mudar apelido…\"", semItemApelido),
    esc,
    rclick("member:1003"),
    expect("mesmo cargo que o nosso: sem \"Mudar apelido…\"", semItemApelido),
    esc,
    rclick("member:1002"),
    R.subMenu("Moderação", "Mudar apelido…"),
    expect("abre com o apelido novo e o botão de tirar", janelaOutroCom),
    run(noteMods),
    esc,
    expect("Esc fecha sem mandar nada", escFechouSemPedido),
    rclick("member:1002"),
    R.subMenu("Moderação", "Mudar apelido…"),
    expect("abre de novo", janelaOutroCom),
    click("apelido-servidor:tirar"),
    expect("tirar manda {\"nick\":null} e o nome de sempre volta", outroTirou),

    s("moderação: o Discord recusa o apelido"),
    run(toDono),
    expect("no nosso servidor, o bot está na lista", listaDonoBot),
    rclick("member:1012"),
    R.subMenu("Moderação", "Mudar apelido…"),
    expect("somos o dono: o apelido do bot também", janelaBot),
    .{ .text = "robo" },
    click("apelido-servidor:salvar"),
    expect("sem permissão (50013): a janela explica e o apelido não muda", apelidoRecusado),
    .{ .shot = "apelido-erro" },
    // A janela com o erro em 125% (no QA em japonês, o texto mais largo).
    run(escala125),
    expect("em 125%, a janela continua com o erro e os botões", apelidoRecusadoGrande),
    .{ .wait = 200 },
    .{ .shot = "apelido-erro-125" },
    run(escala100),
    click("apelido-servidor:cancelar"),
    expect("cancelar fecha", fechou),
    run(closePopup),
};
