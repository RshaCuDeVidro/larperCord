//! QA dos submenus dos menus de contexto (ui/submenu.zig, ui/popup.zig), na bateria geral
//! e em QA_SUITE=submenus (tools/qa.sh roda de novo no tema terminal, em japonês e com a
//! interface em 125%): passar o mouse abre o grupo, o clique num item dele roda a ação de
//! sempre, Esc e a seta de volta para o menu fecham só o submenu, a diagonal até ele por
//! cima de outra linha não fecha (e o caminho reto fecha), ele vira para a esquerda sem
//! espaço, abre embaixo da linha do grupo numa janela estreita e rola numa janela baixa, e
//! com o interruptor de Recursos desligado o menu é a lista de sempre.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const i18n = @import("ui/i18n.zig");
const Id = @import("core/types.zig").Id;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}
fn key(k: c_int) Op {
    return .{ .key = .{ .key = k } };
}
fn hover(k: []const u8) Op {
    return .{ .hover = .{ .mark = k } };
}
/// Um ponto em relação à linha de um grupo (frações da largura e da altura dela).
fn junto(comptime g: []const u8, fx: f32, fy: f32) R.Target {
    return .{ .at = .{ .key = "menu-grupo:" ++ g, .fx = fx, .fy = fy } };
}
const esc = key(c.ImGuiKey_Escape);

// --- Alvos -------------------------------------------------------------------------

/// A mensagem de outra pessoa mais nova na conversa aberta (e a da vez, para conferir).
var alvo: Id = 0;
fn tOutra(app: *App, b: []u8) []const u8 {
    const id = app.st.activeChannel() orelse return "";
    const cs = app.store.channel(id) orelse return "";
    var i = cs.messages.items.len;
    while (i > 0) {
        i -= 1;
        const m = &cs.messages.items[i];
        if (m.msg.author != app.store.me and m.msg.author != 0 and m.msg.system == .none and m.msg.id != 0) {
            alvo = m.msg.id;
            return std.fmt.bufPrint(b, "msg:{d}", .{m.msg.id}) catch "";
        }
    }
    return "";
}
const menuDaOutra: Op = .{ .rclick = .{ .dyn = tOutra } };
/// O menu da mesma mensagem aberto num lugar fixo, perto do canto (o submenu cabe à direita
/// em qualquer tema, tamanho e idioma).
fn menuNoCanto(app: *App) void {
    var b: [32]u8 = undefined;
    _ = tOutra(app, &b);
    app.st.popup = .{ .menu = .{ .kind = .message, .id = alvo, .x = 60, .y = 60 } };
}
/// O menu de alguém aberto encostado na direita da janela (o submenu não cabe à direita).
fn menuNaDireita(app: *App) void {
    app.st.popup = .{ .menu = .{ .kind = .user, .id = 1001, .x = 100_000, .y = 80 } };
}
fn fecharPopup(app: *App) void {
    app.st.popup = .none;
}

/// "Recursos" no idioma da interface (a marca da página leva o nome traduzido).
fn tRecursos(_: *App, b: []u8) []const u8 {
    return std.fmt.bufPrint(b, "settings:{s}", .{i18n.tr("Recursos", "Features")}) catch "";
}

// --- Conferências ------------------------------------------------------------------

fn menuAberto(app: *App) bool {
    return app.st.popup == .menu;
}
fn menuDaMensagem(app: *App) bool {
    return switch (app.st.popup) {
        .menu => |m| m.kind == .message and m.id == alvo and qa.find("menu-grupo:Guardar") != null and qa.find("menu-grupo:Reagir") != null and qa.find("popup-submenu") == null,
        else => false,
    };
}
/// O submenu de `g` aberto ao lado da linha dele, por cima de tudo e dentro da janela.
fn aberto(comptime g: []const u8) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            if (app.st.popup != .menu) return false;
            if (qa.find("menu-grupo-aberto:" ++ g) == null) return false;
            const sr = qa.find("submenu:" ++ g) orelse return false;
            return dentroDaJanela(app, sr);
        }
    }.f;
}
fn dentroDaJanela(app: *App, r: anytype) bool {
    const io = app.io.*;
    return r.x >= -0.5 and r.y >= -0.5 and r.right() <= io.DisplaySize.x + 0.5 and r.bottom() <= io.DisplaySize.y + 0.5;
}
/// O menu continua aberto, sem nenhum submenu.
fn semSubmenu(app: *App) bool {
    return app.st.popup == .menu and qa.find("popup-submenu") == null and qa.find("popup-menu") != null;
}
fn fechado(app: *App) bool {
    return app.st.popup == .none;
}
fn salvou(app: *App) bool {
    return app.st.popup == .none and app.st.saved.find(alvo) != null;
}
fn tirou(app: *App) bool {
    return app.st.popup == .none and app.st.saved.find(alvo) == null;
}
fn editorDoLembrete(app: *App) bool {
    return switch (app.st.popup) {
        .lembrete => |l| l.message == alvo,
        else => false,
    };
}
/// O submenu de Amizade (o menu de alguém, encostado na direita da janela) virou para a
/// esquerda do menu, sem passar da janela.
fn aEsquerda(app: *App) bool {
    if (!aberto("Amizade")(app)) return false;
    const m = qa.find("popup-menu") orelse return false;
    const sr = qa.find("popup-submenu") orelse return false;
    return sr.right() <= m.x + 0.5;
}
/// Ao lado do menu (à direita, ou à esquerda se não couber), sem cobrir ele.
fn aoLado(app: *App) bool {
    if (!aberto("Guardar")(app)) return false;
    const m = qa.find("popup-menu") orelse return false;
    const sr = qa.find("popup-submenu") orelse return false;
    return sr.x >= m.right() - 0.5 or sr.right() <= m.x + 0.5;
}
/// Janela estreita: embaixo da linha do grupo, sem cobrir ela.
fn embaixoDoGrupo(app: *App) bool {
    if (!aberto("Guardar")(app)) return false;
    const g = qa.find("menu-grupo:Guardar") orelse return false;
    const sr = qa.find("popup-submenu") orelse return false;
    return sr.y >= g.bottom() - 0.5;
}
/// Perto do canto: à direita.
fn aDireita(app: *App) bool {
    if (!aberto("Guardar")(app)) return false;
    const m = qa.find("popup-menu") orelse return false;
    const sr = qa.find("popup-submenu") orelse return false;
    return sr.x >= m.right() - 0.5;
}

/// O item mais de baixo dentro do submenu (as marcas "menu:" dele, não as do menu).
fn ultimoDoSub(buf: *[56]u8) ?[]const u8 {
    const sr = qa.find("popup-submenu") orelse return null;
    var keys: [64][56]u8 = undefined;
    var lens: [64]u8 = undefined;
    const n = qa.keysWith(&.{"menu:"}, &keys, &lens);
    var best: ?usize = null;
    var best_y: f32 = -1e9;
    for (0..n) |i| {
        const r = qa.find(keys[i][0..lens[i]]) orelse continue;
        const cx = r.x + r.w / 2;
        if (cx < sr.x or cx > sr.right()) continue;
        if (r.y > best_y) {
            best_y = r.y;
            best = i;
        }
    }
    const b = best orelse return null;
    buf.* = keys[b];
    return buf[0..lens[b]];
}
/// Janela baixa: o submenu de Gerenciar fica do tamanho dela e o último item está (ao
/// menos em parte) escondido embaixo.
fn subCortado(app: *App) bool {
    if (!aberto("Gerenciar")(app)) return false;
    var b: [56]u8 = undefined;
    const last = ultimoDoSub(&b) orelse return false;
    const full = qa.find(last) orelse return false;
    const vis = qa.visiblePart(last) orelse return true;
    return vis.h < full.h;
}
fn subRolou(app: *App) bool {
    if (!aberto("Gerenciar")(app)) return false;
    var b: [56]u8 = undefined;
    const last = ultimoDoSub(&b) orelse return false;
    const full = qa.find(last) orelse return false;
    const vis = qa.visiblePart(last) orelse return false;
    return vis.h >= full.h - 0.5;
}
fn rodaAbaixo(app: *App) void {
    c.ImGuiIO_AddMouseWheelEvent(app.io, 0, -60);
}
/// A janela de antes (em pixels), para voltar a ela depois da janela baixa: o roteiro roda
/// em 100% e em 125%.
var janela: [2]c_int = .{ 0, 0 };
fn guardaJanela(app: *App) void {
    _ = c.SDL_GetWindowSize(app.win.window, &janela[0], &janela[1]);
}
/// 180 pontos de altura, a mesma largura.
fn janelaBaixa(app: *App) void {
    _ = c.SDL_SetWindowSize(app.win.window, janela[0], @intFromFloat(180 * app.uiScale()));
}
/// 400 pontos de largura, a mesma altura: o submenu não cabe de nenhum lado do menu.
fn janelaEstreita(app: *App) void {
    _ = c.SDL_SetWindowSize(app.win.window, @intFromFloat(400 * app.uiScale()), janela[1]);
}
fn voltaJanela(app: *App) void {
    _ = c.SDL_SetWindowSize(app.win.window, janela[0], janela[1]);
}
fn menuDoServidor(app: *App) void {
    app.st.popup = .{ .menu = .{ .kind = .guild, .id = 500000, .x = 200, .y = 10 } };
}

fn desligados(app: *App) bool {
    return !app.st.settings.menu_submenus;
}
fn ligados(app: *App) bool {
    return app.st.settings.menu_submenus;
}
fn semGrupos(_: *App) bool {
    var keys: [2][56]u8 = undefined;
    var lens: [2]u8 = undefined;
    return qa.keysWith(&.{"menu-grupo:"}, &keys, &lens) == 0;
}
/// Desligado: nenhuma linha de grupo, e os itens na ordem de sempre (a de antes dos
/// submenus), soltos no menu.
fn plano(app: *App) bool {
    if (!menuAberto(app) or !semGrupos(app)) return false;
    const ordem = [_][]const u8{ "menu:Responder", "menu:Adicionar reação", "menu:Encaminhar", "menu:Copiar link da mensagem", "menu:Salvar mensagem", "menu:Me lembrar…", "menu:Marcar como não lida" };
    var y: f32 = -1e9;
    for (ordem) |k| {
        const r = qa.find(k) orelse return false;
        if (r.y <= y) return false;
        y = r.y;
    }
    return true;
}

// --- 125% ------------------------------------------------------------------------------

fn escala125(app: *App) void {
    app.st.settings.ui_scale = 1.25;
}
fn escala100(app: *App) void {
    app.st.settings.ui_scale = 1;
}
fn em125(app: *App) bool {
    return app.ui_size == 1.25;
}
fn em100(app: *App) bool {
    return app.ui_size == 1;
}
fn noGeral(app: *App) void {
    app.actions.append(app.gpa, .{ .select_channel = 500005 }) catch {};
}
fn geralPronto(app: *App) bool {
    const id = app.st.activeChannel() orelse return false;
    const cs = app.store.channel(id) orelse return false;
    return id == 500005 and cs.history == .loaded;
}

// --- Roteiro -----------------------------------------------------------------------

pub const ops = [_]Op{
    s("submenus: passar o mouse abre o grupo"),
    run(noGeral),
    expect("no #geral", geralPronto),
    .{ .wait = 300 },
    menuDaOutra,
    expect("o menu da mensagem tem as linhas dos grupos, sem nenhum aberto", menuDaMensagem),
    hover("menu-grupo:Guardar"),
    expect("parado em cima de Guardar ▸, o submenu abre, dentro da janela", aberto("Guardar")),
    expect("ao lado do menu, sem cobrir ele", aoLado),
    .{ .shot = "submenu-guardar" },

    s("submenus: o clique num item dele roda a ação de sempre"),
    click("menu:Salvar mensagem"),
    expect("Salvar mensagem pelo submenu salva e fecha o menu", salvou),
    menuDaOutra,
    R.subMenu("Guardar", "Remover dos salvos"),
    expect("e Remover dos salvos tira (o clique no grupo abre na hora)", tirou),

    s("submenus: Esc, ← e →"),
    // Perto do canto: o submenu abre à direita em qualquer tema, tamanho e idioma.
    run(menuNoCanto),
    click("menu-grupo:Mais"),
    expect("o clique no grupo abre o submenu", aberto("Mais")),
    esc,
    expect("Esc fecha só o submenu", semSubmenu),
    .{ .wait = 400 },
    expect("e com o mouse parado no grupo ele não reabre sozinho", semSubmenu),
    key(c.ImGuiKey_RightArrow),
    expect("→ no grupo abre", aberto("Mais")),
    key(c.ImGuiKey_LeftArrow),
    expect("← (de volta para o menu) fecha o que abriu à direita", semSubmenu),
    esc,
    expect("o segundo Esc fecha o menu", fechado),

    s("submenus: a diagonal até o submenu não fecha"),
    run(menuNoCanto),
    hover("menu-grupo:Guardar"),
    expect("Guardar aberto, à direita", aDireita),
    // Da linha do grupo até a ponta da linha de baixo, e de lá para o segundo item do
    // submenu: o caminho passa por cima de outra linha do menu.
    .{ .glide = .{ .to = junto("Guardar", 0.92, 1.57) } },
    expect("por cima da linha de baixo, a caminho, o submenu continua", aberto("Guardar")),
    .{ .glide = .{ .to = .{ .mark = "menu:Me lembrar…" } } },
    expect("chegou no submenu, que continua aberto", aberto("Guardar")),
    click("menu:Me lembrar…"),
    expect("e o item clicado abre o lembrete da mesma mensagem", editorDoLembrete),
    esc,
    expect("fecha o lembrete", fechado),
    run(menuNoCanto),
    hover("menu-grupo:Guardar"),
    expect("Guardar aberto de novo", aDireita),
    .{ .hover = .{ .at = .{ .key = "menu-grupo:Guardar", .fx = 0.5, .fy = 1.57 } } },
    expect("reto para a linha de baixo, ele fecha", semGuardar),
    run(fecharPopup),
    expect("fecha", fechado),

    s("submenus: sem espaço à direita, abre à esquerda"),
    run(menuNaDireita),
    click("menu-grupo:Amizade"),
    expect("no menu encostado na direita da janela, o submenu vira para a esquerda", aEsquerda),
    .{ .shot = "submenu-esquerda" },
    key(c.ImGuiKey_LeftArrow),
    expect("aberto à esquerda, ← não fecha", aEsquerda),
    key(c.ImGuiKey_RightArrow),
    expect("→ (de volta para o menu) fecha", semSubmenu),
    esc,
    expect("fecha", fechado),

    s("submenus: janela estreita"),
    run(guardaJanela),
    run(janelaEstreita),
    .{ .wait = 300 },
    run(menuNoCanto),
    click("menu-grupo:Guardar"),
    expect("sem espaço dos dois lados, o submenu abre embaixo da linha do grupo, sem cobrir ela", embaixoDoGrupo),
    .{ .shot = "submenu-estreita" },
    key(c.ImGuiKey_LeftArrow),
    expect("← fecha o de baixo", semSubmenu),
    esc,
    expect("fecha", fechado),
    run(voltaJanela),
    .{ .wait = 300 },

    s("submenus: janela baixa"),
    run(guardaJanela),
    run(janelaBaixa),
    .{ .wait = 300 },
    run(menuDoServidor),
    click("menu-grupo:Gerenciar"),
    expect("o submenu fica do tamanho da janela e o resto rola", subCortado),
    .{ .shot = "submenu-janela-baixa" },
    .{ .hover = .{ .mark = "popup-submenu" } },
    run(rodaAbaixo),
    expect("a roda no submenu leva ao último item", subRolou),
    esc,
    esc,
    expect("fecha", fechado),
    run(voltaJanela),
    .{ .wait = 300 },

    s("submenus: desligados em Recursos, o menu é a lista de sempre"),
    .{ .key = .{ .key = c.ImGuiKey_Comma, .ctrl = true } },
    .{ .wait = 300 },
    .{ .click = .{ .dyn = tRecursos } },
    .{ .wait = 150 },
    click("toggle:feature:submenus"),
    expect("o interruptor desliga os submenus", desligados),
    esc,
    .{ .wait = 350 },
    menuDaOutra,
    expect("sem linhas de grupo, os itens na ordem de antes", plano),
    .{ .shot = "submenu-desligado" },
    click("menu:Salvar mensagem"),
    expect("e o item solto salva como antes", salvou),
    menuDaOutra,
    click("menu:Remover dos salvos"),
    expect("tirar dos salvos também", tirou),
    .{ .key = .{ .key = c.ImGuiKey_Comma, .ctrl = true } },
    .{ .wait = 300 },
    .{ .click = .{ .dyn = tRecursos } },
    .{ .wait = 150 },
    click("toggle:feature:submenus"),
    expect("ligar de novo", ligados),
    esc,
    .{ .wait = 350 },
    menuDaOutra,
    expect("os grupos voltam", menuDaMensagem),
    run(fecharPopup),
    expect("fecha", fechado),
};

fn semGuardar(app: *App) bool {
    return app.st.popup == .menu and qa.find("menu-grupo-aberto:Guardar") == null and qa.find("submenu:Guardar") == null;
}

/// QA_SUITE=submenus: o mesmo roteiro com a interface em 125% (no qa.sh, também no tema
/// terminal e em japonês).
pub const ops_suite = [_]Op{
    run(escala125),
    expect("interface em 125%", em125),
    .{ .wait = 300 },
} ++ ops ++ [_]Op{
    run(escala100),
    expect("volta a 100%", em100),
};
