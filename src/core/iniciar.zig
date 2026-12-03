//! Abrir com o sistema e os links discord:// sem arquivo, registro nem SDL (testado em
//! `zig build test`): o .desktop do início automático e o do app, as aspas do Exec, onde
//! cada um mora, o que um arquivo que já está lá diz, as linhas de comando do Windows, o
//! mimeapps.list e quando a janela de quem abriu escondido aparece. Quem lê e grava de
//! verdade é o platform/iniciar.zig.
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

// === Os links discord:// ===============================================================
// (A entrada do menu que abre os links, quem abre hoje pelo mimeapps.list e a chave do
// protocolo no Windows; o botão é o de Configurações → Avançado → Sistema.)

/// O tipo dos links discord:// no mimeapps.list e no MimeType= do .desktop.
pub const tipo_links = "x-scheme-handler/discord";

/// A pasta de dados do XDG: $XDG_DATA_HOME ou ~/.local/share.
pub fn dataHome(buf: []u8, xdg: ?[]const u8, home: ?[]const u8) ?[]const u8 {
    return xdgDir(buf, xdg, home, ".local/share");
}

/// <dados>/applications/dev.larpercord.desktop: a entrada do menu (o install.sh grava aqui).
pub fn appDesktopPath(buf: []u8, data: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/applications/{s}", .{ data, desktop_name }, 0) catch null;
}

/// A entrada do menu com os links discord:// (o mesmo do install.sh e do pacote do AUR,
/// mas com o caminho deste executável): só gravada pelo botão das Configurações, quando
/// não há uma que já abra os links.
pub fn appDesktop(buf: []u8, exe: []const u8) ?[]const u8 {
    var qb: [1400]u8 = undefined;
    const q = execQuoted(&qb, exe) orelse return null;
    return std.fmt.bufPrint(buf,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=larperCord
        \\Comment=Native Discord client
        \\Exec={s} %u
        \\Icon=larpercord
        \\Terminal=false
        \\Categories=Network;InstantMessaging;
        \\MimeType={s};
        \\StartupWMClass={s}
        \\
    , .{ q, tipo_links, app_id }) catch null;
}

/// O .desktop do menu já abre os links discord://? (MimeType com o tipo e o Exec com o
/// endereço, %u ou %U; um antigo, sem isso, abriria o app sem o link).
pub fn abreLinks(text: []const u8) bool {
    const mime = desktopValue(text, "MimeType") orelse return false;
    var has = false;
    var it = std.mem.tokenizeScalar(u8, mime, ';');
    while (it.next()) |t| {
        if (std.mem.eql(u8, std.mem.trim(u8, t, " "), tipo_links)) has = true;
    }
    const exec = desktopValue(text, "Exec") orelse return false;
    return has and (hasToken(exec, "%u") or hasToken(exec, "%U"));
}

// --- mimeapps.list -------------------------------------------------------------------

/// O primeiro app de [Default Applications] para `tipo` num mimeapps.list. Nulo: o
/// arquivo não escolhe nenhum (aí vale o próximo arquivo da lista, ou o que o sistema
/// achar).
pub fn padraoDe(text: []const u8, tipo: []const u8) ?[]const u8 {
    var group = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            group = std.mem.eql(u8, line, "[Default Applications]");
            continue;
        }
        if (!group) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), tipo)) continue;
        var apps = std.mem.tokenizeScalar(u8, line[eq + 1 ..], ';');
        while (apps.next()) |a| {
            const app = std.mem.trim(u8, a, " \t");
            if (app.len > 0) return app;
        }
        return null;
    }
    return null;
}

/// Quem abre os links discord:// hoje.
pub const Dono = union(enum) {
    /// Nenhum arquivo escolhe: o sistema pega um app que diga que abre (pode ser este).
    nenhum,
    nosso,
    outro: []const u8,
};

/// `listas`: o texto de cada mimeapps.list, na ordem em que valem (o do ambiente, o do
/// usuário, os do sistema). O primeiro que escolhe alguém decide.
pub fn donoLinks(listas: []const []const u8) Dono {
    for (listas) |t| {
        const app = padraoDe(t, tipo_links) orelse continue;
        return if (std.mem.eql(u8, app, desktop_name)) .nosso else .{ .outro = app };
    }
    return .nenhum;
}

/// O mimeapps.list com `app` como o padrão de `tipo` (o que o xdg-mime faria, para quando
/// ele não está instalado): troca a linha que já existe em [Default Applications] ou põe
/// uma no começo do grupo, criando o grupo no fim se faltar. O resto fica como estava.
pub fn comPadrao(out: *std.ArrayList(u8), gpa: std.mem.Allocator, text: []const u8, tipo: []const u8, app: []const u8) !void {
    var group = false;
    var done = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (it.next()) |raw| {
        // O split devolve um pedaço vazio depois do \n final: ele não vira uma linha a mais.
        if (it.index == null and raw.len == 0) break;
        if (!first) try out.append(gpa, '\n');
        first = false;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len > 0 and line[0] == '[') {
            group = std.mem.eql(u8, line, "[Default Applications]");
            try out.appendSlice(gpa, raw);
            if (group and !done) {
                try out.print(gpa, "\n{s}={s};", .{ tipo, app });
                done = true;
            }
            continue;
        }
        if (group) if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            // A linha antiga sai: a nova já foi posta logo abaixo do título do grupo.
            // (Nunca é a primeira linha: antes dela veio o título do grupo.)
            if (std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), tipo)) {
                _ = out.pop();
                continue;
            }
        };
        try out.appendSlice(gpa, raw);
    }
    if (!done) {
        if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(gpa, '\n');
        if (out.items.len > 0) try out.append(gpa, '\n');
        try out.print(gpa, "[Default Applications]\n{s}={s};", .{ tipo, app });
    }
    try out.append(gpa, '\n');
}

/// Os nomes de arquivo de mimeapps.list do ambiente (XDG_CURRENT_DESKTOP="KDE" vira
/// "kde-mimeapps.list"), antes do comum. `buf` guarda os nomes.
pub fn listasDoAmbiente(buf: []u8, out: [][]const u8, current_desktop: ?[]const u8) usize {
    var n: usize = 0;
    var used: usize = 0;
    if (current_desktop) |cd| {
        var it = std.mem.tokenizeScalar(u8, cd, ':');
        while (it.next()) |name| {
            if (n + 1 >= out.len) break;
            const need = name.len + "-mimeapps.list".len;
            if (used + need > buf.len) break;
            const dst = buf[used..][0..need];
            for (name, 0..) |ch, i| dst[i] = std.ascii.toLower(ch);
            @memcpy(dst[name.len..], "-mimeapps.list");
            out[n] = dst;
            n += 1;
            used += need;
        }
    }
    if (n < out.len) {
        out[n] = "mimeapps.list";
        n += 1;
    }
    return n;
}

/// O comando de HKCU\Software\Classes\discord\shell\open\command.
pub fn winAbrirLink(buf: []u8, exe: []const u8) ?[]const u8 {
    if (exe.len == 0 or std.mem.indexOfScalar(u8, exe, '"') != null) return null;
    return std.fmt.bufPrint(buf, "\"{s}\" \"%1\"", .{exe}) catch null;
}

/// O executável de uma linha de comando (entre aspas ou até o primeiro espaço).
pub fn winExeDe(cmd_in: []const u8) []const u8 {
    const cmd = std.mem.trimStart(u8, cmd_in, " ");
    if (cmd.len > 0 and cmd[0] == '"') {
        const end = std.mem.indexOfScalarPos(u8, cmd, 1, '"') orelse return cmd[1..];
        return cmd[1..end];
    }
    return cmd[0 .. std.mem.indexOfScalar(u8, cmd, ' ') orelse cmd.len];
}

/// A linha de comando abre este executável? (O Windows não liga para maiúsculas nem
/// para / no lugar de \.)
pub fn winMesmoExe(cmd: []const u8, exe: []const u8) bool {
    const a = winExeDe(cmd);
    if (a.len != exe.len) return false;
    for (a, exe) |x, y| {
        const nx = if (x == '/') '\\' else std.ascii.toLower(x);
        const ny = if (y == '/') '\\' else std.ascii.toLower(y);
        if (nx != ny) return false;
    }
    return true;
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

// --- Testes dos links -----------------------------------------------------------------

test "iniciar: pastas e linhas de comando dos links" {
    var b: [128]u8 = undefined;
    try tt.expectEqualStrings("/home/ana/.local/share", dataHome(&b, "", "/home/ana").?);
    try tt.expectEqualStrings("/x/d", dataHome(&b, "/x/d", "/home/ana").?);
    var p: [160]u8 = undefined;
    try tt.expectEqualStrings("/d/applications/dev.larpercord.desktop", appDesktopPath(&p, "/d").?);
    var w: [256]u8 = undefined;
    try tt.expectEqualStrings("\"C:\\l\\larpercord.exe\" \"%1\"", winAbrirLink(&w, "C:\\l\\larpercord.exe").?);
    try tt.expect(winAbrirLink(&w, "C:\\a\"b.exe") == null);
    try tt.expectEqualStrings("C:\\l\\larpercord.exe", winExeDe("\"C:\\l\\larpercord.exe\" \"%1\""));
    try tt.expectEqualStrings("C:\\l\\Discord.exe", winExeDe("C:\\l\\Discord.exe --url -- \"%1\""));
    try tt.expect(winMesmoExe("\"c:/L/LARPERCORD.EXE\" \"%1\"", "C:\\l\\larpercord.exe"));
    try tt.expect(!winMesmoExe("\"C:\\Users\\x\\AppData\\Local\\Discord\\Update.exe\" --processStart Discord.exe", "C:\\l\\larpercord.exe"));
}

test "iniciar: a entrada do menu abre os links discord://" {
    var b: [1024]u8 = undefined;
    const app = appDesktop(&b, "/home/ana/.local/bin/larpercord").?;
    try tt.expect(abreLinks(app));
    try tt.expectEqualStrings("\"/home/ana/.local/bin/larpercord\" %u", desktopValue(app, "Exec").?);
    try tt.expectEqualStrings("dev.larpercord", desktopValue(app, "StartupWMClass").?);
    // O de antes da 0.7.1 (sem MimeType nem %u) não abre: o botão grava outro.
    try tt.expect(!abreLinks("[Desktop Entry]\nExec=larpercord\nMimeType=\n"));
    try tt.expect(!abreLinks("[Desktop Entry]\nExec=larpercord\nMimeType=x-scheme-handler/discord;\n"));
    try tt.expect(!abreLinks("[Desktop Entry]\nExec=larpercord %u\n"));
    try tt.expect(abreLinks("[Desktop Entry]\nExec=larpercord %U\nMimeType=text/plain;x-scheme-handler/discord\n"));
}

test "iniciar: quem abre os links pelo mimeapps.list, na ordem dos arquivos" {
    const kde = "[Default Applications]\nx-scheme-handler/discord=discord.desktop;dev.larpercord.desktop;\n";
    const user = "[Added Associations]\nx-scheme-handler/discord=dev.larpercord.desktop;\n\n[Default Applications]\ntext/html=firefox.desktop\nx-scheme-handler/discord = dev.larpercord.desktop\n";
    try tt.expectEqualStrings("discord.desktop", padraoDe(kde, tipo_links).?);
    try tt.expectEqualStrings("dev.larpercord.desktop", padraoDe(user, tipo_links).?);
    try tt.expect(padraoDe("[Added Associations]\nx-scheme-handler/discord=dev.larpercord.desktop\n", tipo_links) == null);
    try tt.expect(padraoDe("[Default Applications]\nx-scheme-handler/discord=;\n", tipo_links) == null);
    try tt.expectEqualStrings("discord.desktop", donoLinks(&.{ kde, user }).outro);
    try tt.expect(donoLinks(&.{ "", user }) == .nosso);
    try tt.expect(donoLinks(&.{ "", "[Default Applications]\n" }) == .nenhum);
    var nb: [128]u8 = undefined;
    var names: [6][]const u8 = undefined;
    const n = listasDoAmbiente(&nb, &names, "ubuntu:GNOME");
    try tt.expectEqual(@as(usize, 3), n);
    try tt.expectEqualStrings("ubuntu-mimeapps.list", names[0]);
    try tt.expectEqualStrings("gnome-mimeapps.list", names[1]);
    try tt.expectEqualStrings("mimeapps.list", names[2]);
    try tt.expectEqual(@as(usize, 1), listasDoAmbiente(&nb, &names, null));
}

test "iniciar: o mimeapps.list com o larperCord para os links, sem mexer no resto" {
    const gpa = tt.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    // Troca a linha de outro app e mantém o resto, inclusive comentários e outros grupos.
    try comPadrao(&out, gpa, "# meu\n[Added Associations]\nx-scheme-handler/discord=discord.desktop;\n\n[Default Applications]\ntext/html=firefox.desktop\nx-scheme-handler/discord=discord.desktop;\nimage/png=eog.desktop\n", tipo_links, desktop_name);
    try tt.expectEqualStrings("# meu\n[Added Associations]\nx-scheme-handler/discord=discord.desktop;\n\n[Default Applications]\nx-scheme-handler/discord=dev.larpercord.desktop;\ntext/html=firefox.desktop\nimage/png=eog.desktop\n", out.items);
    try tt.expect(donoLinks(&.{out.items}) == .nosso);
    // Sem o grupo: ele entra no fim.
    out.clearRetainingCapacity();
    try comPadrao(&out, gpa, "[Added Associations]\ntext/plain=gedit.desktop", tipo_links, desktop_name);
    try tt.expectEqualStrings("[Added Associations]\ntext/plain=gedit.desktop\n\n[Default Applications]\nx-scheme-handler/discord=dev.larpercord.desktop;\n", out.items);
    // Arquivo vazio (ou que não existia).
    out.clearRetainingCapacity();
    try comPadrao(&out, gpa, "", tipo_links, desktop_name);
    try tt.expectEqualStrings("[Default Applications]\nx-scheme-handler/discord=dev.larpercord.desktop;\n", out.items);
    // De novo por cima: continua uma linha só.
    var again: std.ArrayList(u8) = .empty;
    defer again.deinit(gpa);
    try comPadrao(&again, gpa, out.items, tipo_links, desktop_name);
    try tt.expectEqualStrings(out.items, again.items);
}
