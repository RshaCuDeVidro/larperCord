//! Abrir com o sistema sem arquivo, registro nem SDL (testado em `zig build test`): o
//! .desktop do início automático, as aspas do Exec, onde ele mora, o que um arquivo que
//! já está lá diz, a linha de comando do Windows e quando a janela de quem abriu
//! escondido aparece. Quem lê e grava de verdade é o platform/iniciar.zig.
const std = @import("std");

/// O app_id da janela e o nome dos .desktop (o do menu de aplicativos e o do início
/// automático): as barras de tarefas acham o ícone por ele.
pub const app_id = "dev.larpercord";
pub const desktop_name = app_id ++ ".desktop";
/// Abre direto na bandeja (main.zig): o que o início automático passa com "Começar
/// minimizado na bandeja" ligado.
pub const flag_escondido = "--hidden";
/// O valor do Windows em HKCU\Software\Microsoft\Windows\CurrentVersion\Run.
pub const nome_run = "larperCord";

// --- Pastas ------------------------------------------------------------------------

/// A pasta de configurações do XDG: $XDG_CONFIG_HOME, se for um caminho absoluto (a
/// especificação manda ignorar o relativo), ou ~/.config.
pub fn configHome(buf: []u8, xdg: ?[]const u8, home: ?[]const u8) ?[]const u8 {
    return xdgDir(buf, xdg, home, ".config");
}

fn xdgDir(buf: []u8, xdg: ?[]const u8, home: ?[]const u8, rel: []const u8) ?[]const u8 {
    if (xdg) |x| if (x.len > 1 and x[0] == '/') return std.mem.trimEnd(u8, x, "/");
    const h = home orelse return null;
    if (h.len == 0 or h[0] != '/') return null;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ std.mem.trimEnd(u8, h, "/"), rel }) catch null;
}

/// <config>/autostart/dev.larpercord.desktop: o que o ambiente gráfico abre no login.
pub fn autostartPath(buf: []u8, config: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/autostart/{s}", .{ config, desktop_name }, 0) catch null;
}

// --- O Exec dos .desktop -------------------------------------------------------------

/// O caminho do executável como um argumento do Exec=, sempre entre aspas: dentro delas
/// ", `, $ e \ ganham uma barra, e o valor do .desktop ainda dobra cada barra (a regra
/// das strings vem antes da das aspas, então uma barra do caminho vira quatro); % vira
/// %%, que senão seria um código de campo. Nulo: o caminho tem quebra de linha ou outro
/// caractere de controle, que o arquivo não guarda.
pub fn execQuoted(buf: []u8, path: []const u8) ?[]const u8 {
    if (path.len == 0) return null;
    var n: usize = 0;
    const put = struct {
        fn f(b: []u8, at: *usize, s: []const u8) bool {
            if (at.* + s.len > b.len) return false;
            @memcpy(b[at.*..][0..s.len], s);
            at.* += s.len;
            return true;
        }
    }.f;
    if (!put(buf, &n, "\"")) return null;
    for (path) |ch| {
        if (ch < 0x20 or ch == 0x7f) return null;
        const ok = switch (ch) {
            '"' => put(buf, &n, "\\\\\""),
            '`' => put(buf, &n, "\\\\`"),
            '$' => put(buf, &n, "\\\\$"),
            '\\' => put(buf, &n, "\\\\\\\\"),
            '%' => put(buf, &n, "%%"),
            else => put(buf, &n, &.{ch}),
        };
        if (!ok) return null;
    }
    if (!put(buf, &n, "\"")) return null;
    return buf[0..n];
}

/// O .desktop do início automático: abre este executável no login, na bandeja com
/// `escondido`. Sem NoDisplay: a lista de programas iniciais do ambiente mostra (e
/// desliga) por ela também.
pub fn autostartDesktop(buf: []u8, exe: []const u8, escondido: bool) ?[]const u8 {
    var qb: [1400]u8 = undefined;
    const q = execQuoted(&qb, exe) orelse return null;
    return std.fmt.bufPrint(buf,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=larperCord
        \\Comment=Native Discord client
        \\Exec={s}{s}
        \\Icon=larpercord
        \\Terminal=false
        \\X-GNOME-Autostart-enabled=true
        \\
    , .{ q, if (escondido) " " ++ flag_escondido else "" }) catch null;
}

/// O valor de `key` no grupo [Desktop Entry] (o primeiro; as traduções como Name[pt]
/// são outras chaves).
pub fn desktopValue(text: []const u8, key: []const u8) ?[]const u8 {
    var group = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            group = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!group) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, std.mem.trimEnd(u8, line[0..eq], " \t"), key)) return std.mem.trim(u8, line[eq + 1 ..], " \t");
    }
    return null;
}

/// Um argumento solto (separado por espaço) da linha de comando. Basta para achar o
/// --hidden e o %u, que nunca vêm entre aspas.
fn hasToken(cmd: []const u8, token: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, cmd, " \t");
    while (it.next()) |t| if (std.mem.eql(u8, t, token)) return true;
    return false;
}

pub const Autostart = struct {
    escondido: bool = false,
};

/// O que um .desktop de início automático diz. Nulo: ele está desligado (Hidden=true ou
/// X-GNOME-Autostart-enabled=false, o que os ambientes gravam ao desligar pela tela
/// deles) ou não abre nada.
pub fn lerAutostart(text: []const u8) ?Autostart {
    const exec = desktopValue(text, "Exec") orelse return null;
    if (exec.len == 0) return null;
    if (desktopValue(text, "Hidden")) |h| if (std.mem.eql(u8, h, "true")) return null;
    if (desktopValue(text, "X-GNOME-Autostart-enabled")) |e| if (std.mem.eql(u8, e, "false")) return null;
    return .{ .escondido = hasToken(exec, flag_escondido) };
}

// --- Windows -------------------------------------------------------------------------

/// O valor do Run: o executável entre aspas (o Windows não deixa aspas no nome) e, com
/// `escondido`, o --hidden.
pub fn winRun(buf: []u8, exe: []const u8, escondido: bool) ?[]const u8 {
    if (exe.len == 0 or std.mem.indexOfScalar(u8, exe, '"') != null) return null;
    return std.fmt.bufPrint(buf, "\"{s}\"{s}", .{ exe, if (escondido) " " ++ flag_escondido else "" }) catch null;
}

pub fn lerWinRun(valor: []const u8) ?Autostart {
    if (std.mem.trim(u8, valor, " ").len == 0) return null;
    return .{ .escondido = hasToken(valor, flag_escondido) };
}

/// O Gerenciador de Tarefas (aba Inicializar) desliga um programa sem tirar o Run: grava
/// em ...\Explorer\StartupApproved\Run um valor binário cujo primeiro byte é ímpar
/// (03 desligado, 02 ligado).
pub fn winStartupDesligado(dados: []const u8) bool {
    return dados.len > 0 and dados[0] & 1 == 1;
}

// --- Abrir escondido -------------------------------------------------------------------

pub const Inicio = enum { esperar, bandeja, mostrar };

pub const InicioIn = struct {
    /// A procura da conta guardada (chaveiro) ainda não terminou.
    procurando_conta: bool,
    /// Não há conta: a tela de login precisa de alguém.
    pede_login: bool,
    /// "Fechar para a bandeja": sem ela não há ícone, e a janela é o único caminho.
    fechar_para_bandeja: bool,
    /// Um painel mostra ícones (no login, ele pode chegar depois do app).
    painel: bool,
    /// Desde a abertura.
    passou_ms: u64,
};

/// Quanto esperar pela conta e pelo painel antes de desistir e mostrar a janela.
pub const espera_max_ms: u64 = 15_000;

/// Aberto com --hidden: a janela nasce escondida e fica assim, com o ícone na bandeja,
/// só quando dá para voltar por ele. Sem a opção da bandeja, com a tela de login ou sem
/// painel depois da espera, ela aparece: nunca fica um app invisível sem caminho de volta.
pub fn inicioEscondido(e: InicioIn) Inicio {
    if (!e.fechar_para_bandeja or e.pede_login) return .mostrar;
    if (e.procurando_conta or !e.painel) return if (e.passou_ms < espera_max_ms) .esperar else .mostrar;
    return .bandeja;
}

// --- Testes -------------------------------------------------------------------------

const tt = std.testing;

test "iniciar: pastas do XDG, com o relativo ignorado" {
    var b: [128]u8 = undefined;
    try tt.expectEqualStrings("/x/cfg", configHome(&b, "/x/cfg/", "/home/ana").?);
    try tt.expectEqualStrings("/home/ana/.config", configHome(&b, "cfg", "/home/ana").?);
    try tt.expectEqualStrings("/home/ana/.config", configHome(&b, null, "/home/ana/").?);
    try tt.expect(configHome(&b, null, null) == null);
    try tt.expect(configHome(&b, null, "rel") == null);
    var p: [160]u8 = undefined;
    try tt.expectEqualStrings("/tmp/h/.config/autostart/dev.larpercord.desktop", autostartPath(&p, configHome(&b, null, "/tmp/h").?).?);
}

test "iniciar: o caminho no Exec, com as aspas e as barras da especificação" {
    var b: [256]u8 = undefined;
    try tt.expectEqualStrings("\"/usr/bin/larpercord\"", execQuoted(&b, "/usr/bin/larpercord").?);
    try tt.expectEqualStrings("\"/home/ana/meus apps/larpercord\"", execQuoted(&b, "/home/ana/meus apps/larpercord").?);
    // " ` $ \ ganham a barra das aspas, e cada barra é dobrada pela regra das strings.
    try tt.expectEqualStrings("\"/a\\\\\"b\"", execQuoted(&b, "/a\"b").?);
    try tt.expectEqualStrings("\"/a\\\\$HOME\"", execQuoted(&b, "/a$HOME").?);
    try tt.expectEqualStrings("\"/a\\\\`x\"", execQuoted(&b, "/a`x").?);
    try tt.expectEqualStrings("\"/a\\\\\\\\b\"", execQuoted(&b, "/a\\b").?);
    try tt.expectEqualStrings("\"/100%%/l\"", execQuoted(&b, "/100%/l").?);
    // Acento passa como está (o arquivo é UTF-8).
    try tt.expectEqualStrings("\"/home/joão/l\"", execQuoted(&b, "/home/joão/l").?);
    try tt.expect(execQuoted(&b, "/a\nb") == null);
    try tt.expect(execQuoted(&b, "") == null);
    var tiny: [4]u8 = undefined;
    try tt.expect(execQuoted(&tiny, "/usr/bin/larpercord") == null);
}

test "iniciar: o .desktop do início automático, ligado e escondido, lido de volta" {
    var b: [1024]u8 = undefined;
    const plain = autostartDesktop(&b, "/opt/l c/larpercord", false).?;
    try tt.expect(std.mem.startsWith(u8, plain, "[Desktop Entry]\n"));
    try tt.expectEqualStrings("\"/opt/l c/larpercord\"", desktopValue(plain, "Exec").?);
    try tt.expectEqualStrings("Application", desktopValue(plain, "Type").?);
    try tt.expect(!lerAutostart(plain).?.escondido);
    var b2: [1024]u8 = undefined;
    const hid = autostartDesktop(&b2, "/usr/bin/larpercord", true).?;
    try tt.expectEqualStrings("\"/usr/bin/larpercord\" --hidden", desktopValue(hid, "Exec").?);
    try tt.expect(lerAutostart(hid).?.escondido);
    // Desligado pela tela do ambiente, sem apagar o arquivo.
    try tt.expect(lerAutostart("[Desktop Entry]\nExec=larpercord\nHidden=true\n") == null);
    try tt.expect(lerAutostart("[Desktop Entry]\nExec=larpercord\nX-GNOME-Autostart-enabled=false\n") == null);
    try tt.expect(lerAutostart("[Desktop Entry]\nName=x\n") == null);
    // Só o grupo do Desktop Entry conta; --hidden dentro de outra palavra não é o argumento.
    try tt.expect(lerAutostart("[Other]\nExec=x --hidden\n[Desktop Entry]\nExec=x\n").?.escondido == false);
    try tt.expect(lerAutostart("[Desktop Entry]\nExec=\"/a --hidden-not\"\n").?.escondido == false);
    try tt.expect(lerAutostart("[Desktop Entry]\r\nExec = larpercord --hidden\r\n").?.escondido);
}

test "iniciar: o Run do Windows" {
    var b: [256]u8 = undefined;
    const exe = "C:\\Users\\Ana Lú\\AppData\\Local\\Programs\\larperCord\\larpercord.exe";
    const run = winRun(&b, exe, true).?;
    try tt.expectEqualStrings("\"C:\\Users\\Ana Lú\\AppData\\Local\\Programs\\larperCord\\larpercord.exe\" --hidden", run);
    try tt.expect(lerWinRun(run).?.escondido);
    try tt.expect(!lerWinRun(winRun(&b, exe, false).?).?.escondido);
    try tt.expect(lerWinRun("  ") == null);
    try tt.expect(winRun(&b, "C:\\a\"b.exe", false) == null);
    try tt.expect(winStartupDesligado(&.{ 3, 0, 0, 0 }));
    try tt.expect(!winStartupDesligado(&.{ 2, 0, 0, 0 }));
    try tt.expect(!winStartupDesligado(&.{}));
}

test "iniciar: abrir escondido só fica escondido com caminho de volta" {
    const base: InicioIn = .{ .procurando_conta = false, .pede_login = false, .fechar_para_bandeja = true, .painel = true, .passou_ms = 100 };
    try tt.expectEqual(Inicio.bandeja, inicioEscondido(base));
    var e = base;
    e.fechar_para_bandeja = false;
    try tt.expectEqual(Inicio.mostrar, inicioEscondido(e));
    e = base;
    e.pede_login = true;
    try tt.expectEqual(Inicio.mostrar, inicioEscondido(e));
    // O painel ainda não subiu (login do sistema): espera um pouco, depois mostra.
    e = base;
    e.painel = false;
    try tt.expectEqual(Inicio.esperar, inicioEscondido(e));
    e.passou_ms = espera_max_ms;
    try tt.expectEqual(Inicio.mostrar, inicioEscondido(e));
    // A conta ainda sendo procurada no chaveiro.
    e = base;
    e.procurando_conta = true;
    try tt.expectEqual(Inicio.esperar, inicioEscondido(e));
    e.passou_ms = espera_max_ms + 1;
    try tt.expectEqual(Inicio.mostrar, inicioEscondido(e));
}
