//! O som de um programa só no "compartilhar o som" da tela, sem sistema nem SDL (testável):
//!  - no Windows (build 20348 em diante), compartilhando uma janela, vai só o som do
//!    programa dela (o loopback de processos incluindo a árvore do pid da janela); se ele não
//!    abrir, tudo menos o larperCord, como numa tela inteira; antes do 20348 não há loopback
//!    de processos e vai a saída padrão inteira, com a call junto (`tentativasWindows`);
//!  - no Linux o portal não diz de quem é a janela, então a pessoa escolhe no painel: todo o
//!    som (o monitor da saída padrão) ou um programa dos streams de saída do PipeWire
//!    (Stream/Output/Audio: application.name e application.process.binary, `leNo`), cujas
//!    portas o app liga direto na entrada da captura (`lePorta`, `liga`). Quando o programa
//!    para de tocar ou some, o painel diz (`appEstado`) em vez de ficar calado;
//!  - a frase do painel sobre o que está indo (`rotulo`), igual ao que abriu de verdade.
const std = @import("std");
const tela_som = @import("tela_som.zig");

const Nome = tela_som.Nome;
const Tipo = tela_som.Modo.Tipo;

// --- O recurso ligado ou não --------------------------------------------------------------

/// De quem é o som que a captura pede: a janela compartilhada (Windows, o HWND; 0, uma tela
/// inteira) e o programa escolhido (Linux; vazio, todo o som).
pub const Alvo = struct { janela: u64 = 0, app: []const u8 = "" };

/// Com o recurso desligado (Configurações → Recursos), nem a janela nem o programa: o som
/// vai como na 0.8.3 (tudo menos o larperCord no Windows 11, a saída inteira no 10, todo o
/// som no Linux).
pub fn alvo(ligado: bool, janela: u64, app: []const u8) Alvo {
    if (!ligado) return .{};
    return .{ .janela = janela, .app = app };
}

// --- Windows: o que tentar abrir ---------------------------------------------------------

/// Do build 20348 em diante o Windows tem o loopback de processos (o 11 é 22000+; o 10 para
/// no 1904x).
pub const build_processos: u32 = 20348;

pub const Tentativa = enum(u8) {
    /// O loopback de processos incluindo só a árvore do programa da janela.
    so_app,
    /// O loopback de processos excluindo a árvore do larperCord (a call não volta).
    menos_nos,
    /// O loopback da saída padrão inteira (a call vai junto).
    saida_inteira,

    pub fn tipo(x: Tentativa) Tipo {
        return switch (x) {
            .so_app => .processo_app,
            .menos_nos => .processos,
            .saida_inteira => .saida_padrao,
        };
    }
};

/// O que tentar abrir no Windows, nesta ordem, até um abrir: com o build do Windows, o pid
/// do programa da janela compartilhada (0: uma tela inteira, ou a janela não disse) e o
/// nosso. Uma janela nossa não conta (seria só o som da call).
pub fn tentativasWindows(build: u32, pid_app: u32, pid_nosso: u32) []const Tentativa {
    if (build < build_processos) return &.{.saida_inteira};
    if (pid_app == 0 or pid_app == pid_nosso) return &.{ .menos_nos, .saida_inteira };
    return &.{ .so_app, .menos_nos, .saida_inteira };
}

/// O que o painel de começar diz que vai, antes de transmitir: o primeiro de
/// `tentativasWindows` (no ar, o painel diz o que abriu de verdade).
pub fn previstoWindows(build: u32, pid_app: u32, pid_nosso: u32) Tipo {
    return tentativasWindows(build, pid_app, pid_nosso)[0].tipo();
}

/// O nome que aparece para um programa do Windows: o executável sem a pasta e sem o
/// ".exe" ("C:\Program Files\Spotify\Spotify.exe" → "Spotify").
pub fn nomeDoExe(caminho: []const u8) []const u8 {
    var base = caminho;
    if (std.mem.lastIndexOfAny(u8, base, "\\/")) |i| base = base[i + 1 ..];
    if (base.len > 4 and std.ascii.eqlIgnoreCase(base[base.len - 4 ..], ".exe")) base = base[0 .. base.len - 4];
    return base;
}

/// A janela de um app da loja é do ApplicationFrameHost (a moldura): o som é do processo da
/// janela de dentro.
pub fn ehMolduraDaLoja(exe: []const u8) bool {
    return std.ascii.eqlIgnoreCase(exe, "ApplicationFrameHost");
}

/// Um processo e quem o abriu (o Toolhelp do Windows: th32ProcessID, th32ParentProcessID).
pub const Proc = struct { pid: u32, pai: u32 };

/// `pid` é um ancestral nosso (quem abriu o larperCord, ou quem abriu esse, até o topo): o
/// Explorer, o terminal que o abriu. O loopback de processos incluindo a árvore dele pegaria
/// a nossa também, com a call (o eco). Um pai que já fechou pode ter o pid reusado: a
/// subida para num laço ou depois de 64 passos.
pub fn ehAncestral(pid: u32, nosso: u32, procs: []const Proc) bool {
    if (pid == 0 or nosso == 0 or pid == nosso) return false;
    var atual = nosso;
    var passos: u32 = 0;
    while (passos < 64) : (passos += 1) {
        const pai = for (procs) |p| {
            if (p.pid == atual) break p.pai;
        } else return false;
        if (pai == 0 or pai == atual) return false;
        if (pai == pid) return true;
        // O pid reusado pode fazer um laço (a -> b -> a): para ao voltar ao começo.
        if (pai == nosso) return false;
        atual = pai;
    }
    return false;
}

/// O programa cujo som vai, de uma janela compartilhada (Windows): o pid para o loopback de
/// processos incluir (0: nenhum, e vai tudo menos o larperCord) e, quando não dá, o porquê
/// para o painel avisar. `moldura_sem_app`: a janela é do ApplicationFrameHost e a de
/// dentro não apareceu (o app da loja minimizado ou suspenso): a moldura não toca nada, e
/// incluir ela mandaria silêncio.
pub const DaJanela = struct { pid: u32, recusa: tela_som.Passo = .nenhum };

pub fn daJanela(pid_janela: u32, nosso: u32, moldura_sem_app: bool, ancestral: bool) DaJanela {
    if (pid_janela == 0) return .{ .pid = 0, .recusa = .janela_sem_app };
    if (moldura_sem_app) return .{ .pid = 0, .recusa = .moldura_sem_app };
    // Uma janela nossa: só a call iria; tudo menos nós, sem aviso (como uma tela inteira).
    if (pid_janela == nosso) return .{ .pid = 0 };
    if (ancestral) return .{ .pid = 0, .recusa = .janela_ancestral };
    return .{ .pid = pid_janela };
}

/// Depois de uma ativação do loopback de processos que passou do prazo (5 s), a próxima
/// também passaria: vai direto para a saída inteira, sem esperar de novo.
pub fn pula(x: Tentativa, ativacao_demorou: bool) bool {
    return ativacao_demorou and x != .saida_inteira;
}

// --- Linux: os streams de saída do PipeWire ----------------------------------------------

/// Uma propriedade de um objeto do PipeWire (um item do spa_dict).
pub const Par = struct { k: []const u8, v: []const u8 };

fn valor(pares: []const Par, k: []const u8) ?[]const u8 {
    for (pares) |p| if (std.mem.eql(u8, p.k, k)) return p.v;
    return null;
}

pub const classe_saida = "Stream/Output/Audio";

/// O nó é um stream de saída de som de um programa (media.class, que o registro já manda).
pub fn ehSaidaDeSom(pares: []const Par) bool {
    const cl = valor(pares, "media.class") orelse return false;
    return std.mem.eql(u8, cl, classe_saida);
}

/// O que importa de um nó de saída de som (as propriedades completas, da info do nó).
pub const No = struct {
    saida: bool = false,
    /// application.process.id (0: não disse).
    pid: u32 = 0,
    /// application.name e application.process.binary.
    nome: Nome = .{},
    binario: Nome = .{},

    /// O nome que aparece: o do programa e, sem ele, o do executável.
    pub fn rotulo(n: *const No) []const u8 {
        return if (n.nome.n > 0) n.nome.slice() else n.binario.slice();
    }
};

pub fn leNo(pares: []const Par) No {
    var n: No = .{ .saida = ehSaidaDeSom(pares) };
    if (valor(pares, "application.process.id")) |p| n.pid = std.fmt.parseInt(u32, std.mem.trim(u8, p, " "), 10) catch 0;
    if (valor(pares, "application.name")) |v| n.nome = .de(std.mem.trim(u8, v, " "));
    if (valor(pares, "application.process.binary")) |v| n.binario = .de(std.mem.trim(u8, v, " "));
    return n;
}

/// O nó é do programa escolhido (pelo nome ou pelo executável, sem diferença de maiúscula).
/// Um escolhido vazio não pega nada.
pub fn doApp(n: *const No, escolhido: []const u8) bool {
    if (escolhido.len == 0) return false;
    if (n.nome.n > 0 and std.ascii.eqlIgnoreCase(n.nome.slice(), escolhido)) return true;
    return n.binario.n > 0 and std.ascii.eqlIgnoreCase(n.binario.slice(), escolhido);
}

/// De que lado do som uma porta é (audio.channel). Ligar uma saída numa entrada só quando os
/// lados se cruzam (`liga`): o FL do programa no nosso FL; um mono nos dois.
pub const Canal = enum(u2) {
    nenhum = 0,
    esquerdo = 1,
    direito = 2,
    ambos = 3,
};

pub fn canalDe(nome: ?[]const u8) Canal {
    const ch = nome orelse return .ambos;
    const esq = [_][]const u8{ "FL", "RL", "SL", "FLC", "FLW", "TFL", "TRL" };
    const dir = [_][]const u8{ "FR", "RR", "SR", "FRC", "FRW", "TFR", "TRR" };
    for (esq) |x| if (std.mem.eql(u8, ch, x)) return .esquerdo;
    for (dir) |x| if (std.mem.eql(u8, ch, x)) return .direito;
    // O grave vai para a caixa de graves, não para quem assiste.
    if (std.mem.eql(u8, ch, "LFE")) return .nenhum;
    // MONO, FC, AUX0...: nos dois lados.
    return .ambos;
}

pub fn liga(saida: Canal, entrada: Canal) bool {
    return @intFromEnum(saida) & @intFromEnum(entrada) != 0;
}

/// Uma porta, das propriedades que o registro manda: o nó dela, se é de saída, e o lado.
pub const Porta = struct { no: u32, saida: bool, canal: Canal };

/// null: falta o nó ou a direção, ou é a porta de monitor (a cópia do que entra num
/// dispositivo, não o som do programa).
pub fn lePorta(pares: []const Par) ?Porta {
    const no = std.fmt.parseInt(u32, valor(pares, "node.id") orelse return null, 10) catch return null;
    const dir = valor(pares, "port.direction") orelse return null;
    if (valor(pares, "port.monitor")) |m| if (std.mem.eql(u8, m, "true")) return null;
    const saida = std.mem.eql(u8, dir, "out");
    if (!saida and !std.mem.eql(u8, dir, "in")) return null;
    return .{ .no = no, .saida = saida, .canal = canalDe(valor(pares, "audio.channel")) };
}

/// Um programa da escolha do painel.
pub const App = struct {
    nome: Nome = .{},
    /// Algum stream dele está tocando agora (o nó em "running").
    tocando: bool = false,
};

/// A lista da escolha: um item por programa (dois streams do mesmo programa são um), sem o
/// larperCord, em ordem alfabética.
pub const Lista = struct {
    pub const max = 24;
    itens: [max]App = undefined,
    n: usize = 0,

    pub fn poe(l: *Lista, n: *const No, tocando: bool, pid_nosso: u32) void {
        if (!n.saida) return;
        if (n.pid != 0 and n.pid == pid_nosso) return;
        const nome = n.rotulo();
        if (nome.len == 0) return;
        for (l.itens[0..l.n]) |*x| if (std.ascii.eqlIgnoreCase(x.nome.slice(), nome)) {
            x.tocando = x.tocando or tocando;
            return;
        };
        if (l.n == max) return;
        l.itens[l.n] = .{ .nome = .de(nome), .tocando = tocando };
        l.n += 1;
    }

    pub fn ordena(l: *Lista) void {
        std.mem.sort(App, l.itens[0..l.n], {}, menor);
    }

    fn menor(_: void, a: App, b: App) bool {
        return std.ascii.lessThanIgnoreCase(a.nome.slice(), b.nome.slice());
    }

    pub fn slice(l: *const Lista) []const App {
        return l.itens[0..l.n];
    }
};

/// O programa escolhido no Linux, visto da captura.
pub const AppEstado = enum(u8) {
    /// Algum stream dele está tocando.
    tocando,
    /// Ele está tocando, mas nenhuma ligação das portas dele na nossa está de pé (o
    /// PipeWire recusou ou desfez): nada chega à captura.
    sem_ligacao,
    /// Os streams dele existem e estão parados (pausou).
    quieto,
    /// Nenhum stream dele agora (fechou o som, ou ainda não tocou nada): volta sozinho
    /// quando ele tocar de novo.
    sumiu,
};

/// Com quantos streams do programa existem agora, quantos estão tocando e quantas ligações
/// deles na nossa entrada estão de pé.
pub fn appEstado(nos: u32, tocando: u32, ligacoes: u32) AppEstado {
    if (nos == 0) return .sumiu;
    if (tocando == 0) return .quieto;
    return if (ligacoes > 0) .tocando else .sem_ligacao;
}

/// As ligações das portas do programa nas nossas (Linux), sem o PipeWire: qual saída em
/// qual entrada, em lugares fixos (o gancho de cada uma não pode mudar de lugar), e as que
/// o PipeWire recusou ou desfez. A que morre sai e é refeita na próxima mudança do grafo,
/// até `max_falhas` vezes para o mesmo par (uma que nunca vai dar não fica em laço).
pub const Ligacoes = struct {
    pub const max = 64;
    pub const max_falhas = 3;
    pub const Lugar = struct { usado: bool = false, saida: u32 = 0, entrada: u32 = 0 };
    const Falha = struct { saida: u32 = 0, entrada: u32 = 0, n: u8 = 0 };

    lugares: [max]Lugar = @splat(.{}),
    falhas: [max]Falha = @splat(.{}),
    n_falhas: usize = 0,

    pub fn acha(l: *const Ligacoes, saida: u32, entrada: u32) ?usize {
        for (&l.lugares, 0..) |*x, i| if (x.usado and x.saida == saida and x.entrada == entrada) return i;
        return null;
    }

    fn falhasDe(l: *const Ligacoes, saida: u32, entrada: u32) u8 {
        for (l.falhas[0..l.n_falhas]) |f| if (f.saida == saida and f.entrada == entrada) return f.n;
        return 0;
    }

    /// Dá para ligar: ainda não está ligada, não falhou demais e tem lugar.
    pub fn podeLigar(l: *const Ligacoes, saida: u32, entrada: u32) bool {
        if (l.acha(saida, entrada) != null) return false;
        if (l.falhasDe(saida, entrada) >= max_falhas) return false;
        for (&l.lugares) |*x| if (!x.usado) return true;
        return false;
    }

    /// Guarda a ligação feita; o lugar dela (null: sem lugar).
    pub fn poe(l: *Ligacoes, saida: u32, entrada: u32) ?usize {
        for (&l.lugares, 0..) |*x, i| if (!x.usado) {
            x.* = .{ .usado = true, .saida = saida, .entrada = entrada };
            return i;
        };
        return null;
    }

    /// O PipeWire recusou ou desfez a do lugar `i`: sai, e conta a falha do par.
    pub fn morreu(l: *Ligacoes, i: usize) void {
        const x = l.lugares[i];
        if (!x.usado) return;
        l.lugares[i] = .{};
        for (l.falhas[0..l.n_falhas]) |*f| if (f.saida == x.saida and f.entrada == x.entrada) {
            f.n +|= 1;
            return;
        };
        if (l.n_falhas == max) return;
        l.falhas[l.n_falhas] = .{ .saida = x.saida, .entrada = x.entrada, .n = 1 };
        l.n_falhas += 1;
    }

    /// Sai sem contar falha (uma das portas sumiu).
    pub fn tira(l: *Ligacoes, i: usize) void {
        l.lugares[i] = .{};
    }

    /// A porta `id` sumiu: as falhas dela são esquecidas (um id novo começa do zero).
    pub fn esquecePorta(l: *Ligacoes, id: u32) void {
        var i: usize = 0;
        while (i < l.n_falhas) {
            if (l.falhas[i].saida == id or l.falhas[i].entrada == id) {
                l.falhas[i] = l.falhas[l.n_falhas - 1];
                l.n_falhas -= 1;
            } else i += 1;
        }
    }

    pub fn vivas(l: *const Ligacoes) u32 {
        var n: u32 = 0;
        for (&l.lugares) |*x| n += @intFromBool(x.usado);
        return n;
    }
};

/// A lista da escolha no painel (Linux): no primeiro segundo da observação, o registro do
/// PipeWire ainda está chegando, e "nenhum programa tocando" seria mentira.
pub const ListaEstado = enum { carregando, vazia, com_apps };

/// `aberta_ha_ms`: há quanto tempo a observação abriu (null: nem abriu ainda).
pub fn listaEstado(n: usize, aberta_ha_ms: ?i64) ListaEstado {
    if (n > 0) return .com_apps;
    const ha = aberta_ha_ms orelse return .carregando;
    return if (ha < carregando_ms) .carregando else .vazia;
}

pub const carregando_ms: i64 = 1000;

// --- O que o painel diz -----------------------------------------------------------------

/// A frase do painel sobre o som que está indo (o texto, traduzido, é de ui/tela_ui.zig).
pub const Rotulo = enum(u8) {
    nenhum,
    /// "Som de {app}".
    som_do_app,
    /// "{app} está em silêncio agora" (pausou).
    app_quieto,
    /// "{app} não está tocando som agora".
    app_sumiu,
    /// "{app} está tocando, mas o som dele não chega à transmissão".
    app_sem_ligacao,
    /// Windows, uma janela compartilhada cujo programa não pôde ir sozinho: "Todo o som
    /// menos o larperCord", com o porquê e o tom de aviso.
    tudo_menos_nos_aviso,
    /// O mesmo, quando nem o de tudo menos o larperCord abriu: "Todo o som, com a call
    /// junto", com o porquê e o tom de aviso.
    tudo_com_call_aviso,
    /// "Todo o som menos o larperCord".
    tudo_menos_nos,
    /// "Todo o som, com a call junto".
    tudo_com_call,
    /// "O tom de teste".
    tom_teste,
};

/// Do jeito que o som abriu (ou vai abrir, no painel de começar), no Linux com um programa
/// escolhido de como ele está e, no Windows, se uma janela compartilhada caiu para tudo
/// menos o larperCord (`recusa`: o porquê, `.nenhum` sem).
pub fn rotulo(tipo: Tipo, app: ?AppEstado, recusa: tela_som.Passo) Rotulo {
    return switch (tipo) {
        .nenhum => .nenhum,
        .processo_app => .som_do_app,
        .pipewire_app => switch (app orelse .tocando) {
            .tocando => .som_do_app,
            .sem_ligacao => .app_sem_ligacao,
            .quieto => .app_quieto,
            .sumiu => .app_sumiu,
        },
        .processos => if (recusa != .nenhum) .tudo_menos_nos_aviso else .tudo_menos_nos,
        .saida_padrao => if (recusa != .nenhum) .tudo_com_call_aviso else .tudo_com_call,
        .pipewire => .tudo_com_call,
        .teste => .tom_teste,
    };
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

test "som de um programa: o que o Windows tenta, pelo build, pela janela e pela tela" {
    const nosso: u32 = 4242;
    // Windows 11, uma janela do Spotify (pid 777): só ele; se não abrir, tudo menos nós;
    // se nem isso, a saída inteira.
    try t.expectEqualSlices(Tentativa, &.{ .so_app, .menos_nos, .saida_inteira }, tentativasWindows(22631, 777, nosso));
    // Windows 11, uma tela inteira (sem pid): o de hoje.
    try t.expectEqualSlices(Tentativa, &.{ .menos_nos, .saida_inteira }, tentativasWindows(22631, 0, nosso));
    // Uma janela nossa não vira "só o larperCord".
    try t.expectEqualSlices(Tentativa, &.{ .menos_nos, .saida_inteira }, tentativasWindows(22631, nosso, nosso));
    // O build 20348 já tem; o 20347 não.
    try t.expectEqual(Tentativa.so_app, tentativasWindows(20348, 777, nosso)[0]);
    // Windows 10 (19045): só a saída inteira, com janela ou sem.
    try t.expectEqualSlices(Tentativa, &.{.saida_inteira}, tentativasWindows(19045, 777, nosso));
    try t.expectEqualSlices(Tentativa, &.{.saida_inteira}, tentativasWindows(20347, 0, nosso));
    // O build que não deu para ler (0) conta como antigo.
    try t.expectEqualSlices(Tentativa, &.{.saida_inteira}, tentativasWindows(0, 777, nosso));
    // O que o painel de começar diz.
    try t.expectEqual(Tipo.processo_app, previstoWindows(22631, 777, nosso));
    try t.expectEqual(Tipo.processos, previstoWindows(22631, 0, nosso));
    try t.expectEqual(Tipo.saida_padrao, previstoWindows(19045, 777, nosso));
}

test "som de um programa: desligado em Recursos, o som vai como na 0.8.3" {
    const nosso: u32 = 4242;
    // Ligado: a janela e o programa passam.
    const on = alvo(true, 0xABCD, "Spotify");
    try t.expectEqual(@as(u64, 0xABCD), on.janela);
    try t.expectEqualStrings("Spotify", on.app);
    // Desligado: nada passa, e o Windows 11 numa janela tenta o de hoje (tudo menos nós).
    const off = alvo(false, 0xABCD, "Spotify");
    try t.expectEqual(@as(u64, 0), off.janela);
    try t.expectEqualStrings("", off.app);
    try t.expectEqualSlices(Tentativa, &.{ .menos_nos, .saida_inteira }, tentativasWindows(22631, @intCast(off.janela), nosso));
    try t.expectEqualSlices(Tentativa, &.{.saida_inteira}, tentativasWindows(19045, @intCast(off.janela), nosso));
}

test "som de um programa: o nome do executável e a moldura dos apps da loja" {
    try t.expectEqualStrings("Spotify", nomeDoExe("C:\\Users\\a\\AppData\\Roaming\\Spotify\\Spotify.exe"));
    try t.expectEqualStrings("chrome", nomeDoExe("C:\\Program Files\\Google\\Chrome\\Application\\chrome.EXE"));
    try t.expectEqualStrings("jogo", nomeDoExe("jogo"));
    try t.expectEqualStrings("a.b", nomeDoExe("D:/x/a.b"));
    // ".exe" sozinho não vira nome vazio.
    try t.expectEqualStrings(".exe", nomeDoExe("C:\\.exe"));
    try t.expect(ehMolduraDaLoja("ApplicationFrameHost"));
    try t.expect(ehMolduraDaLoja("applicationframehost"));
    try t.expect(!ehMolduraDaLoja("Spotify"));
}

test "som de um programa: as propriedades de um nó do PipeWire" {
    const firefox = [_]Par{
        .{ .k = "media.class", .v = "Stream/Output/Audio" },
        .{ .k = "application.name", .v = "Firefox" },
        .{ .k = "application.process.binary", .v = "firefox" },
        .{ .k = "application.process.id", .v = "31337" },
        .{ .k = "media.name", .v = "YouTube" },
    };
    const n = leNo(&firefox);
    try t.expect(n.saida);
    try t.expectEqual(@as(u32, 31337), n.pid);
    try t.expectEqualStrings("Firefox", n.rotulo());
    try t.expectEqualStrings("firefox", n.binario.slice());
    // Escolhido pelo nome ou pelo executável, sem diferença de maiúscula.
    try t.expect(doApp(&n, "Firefox"));
    try t.expect(doApp(&n, "FIREFOX"));
    try t.expect(!doApp(&n, "Firefox Nightly"));
    try t.expect(!doApp(&n, ""));
    // Sem application.name: o executável é o nome.
    const sem_nome = leNo(&.{ .{ .k = "media.class", .v = "Stream/Output/Audio" }, .{ .k = "application.process.binary", .v = "mpv" } });
    try t.expectEqualStrings("mpv", sem_nome.rotulo());
    try t.expectEqual(@as(u32, 0), sem_nome.pid);
    try t.expect(doApp(&sem_nome, "MPV"));
    // A entrada de um programa (um microfone, a nossa captura) e um dispositivo não são saída.
    try t.expect(!leNo(&.{.{ .k = "media.class", .v = "Stream/Input/Audio" }}).saida);
    try t.expect(!leNo(&.{.{ .k = "media.class", .v = "Audio/Sink" }}).saida);
    try t.expect(!ehSaidaDeSom(&.{}));
    // Um pid que não é número vira 0.
    try t.expectEqual(@as(u32, 0), leNo(&.{.{ .k = "application.process.id", .v = "abc" }}).pid);
}

test "som de um programa: as portas e que lado liga em qual" {
    const fl = lePorta(&.{ .{ .k = "node.id", .v = "57" }, .{ .k = "port.direction", .v = "out" }, .{ .k = "audio.channel", .v = "FL" } }).?;
    try t.expectEqual(Porta{ .no = 57, .saida = true, .canal = .esquerdo }, fl);
    const fr = lePorta(&.{ .{ .k = "node.id", .v = "90" }, .{ .k = "port.direction", .v = "in" }, .{ .k = "audio.channel", .v = "FR" } }).?;
    try t.expectEqual(Porta{ .no = 90, .saida = false, .canal = .direito }, fr);
    // A porta de monitor fica de fora; sem nó ou direção também.
    try t.expect(lePorta(&.{ .{ .k = "node.id", .v = "57" }, .{ .k = "port.direction", .v = "out" }, .{ .k = "port.monitor", .v = "true" } }) == null);
    try t.expect(lePorta(&.{.{ .k = "port.direction", .v = "out" }}) == null);
    try t.expect(lePorta(&.{.{ .k = "node.id", .v = "57" }}) == null);
    try t.expect(lePorta(&.{ .{ .k = "node.id", .v = "x" }, .{ .k = "port.direction", .v = "out" } }) == null);
    // Sem canal: mono, nos dois lados.
    try t.expectEqual(Canal.ambos, lePorta(&.{ .{ .k = "node.id", .v = "1" }, .{ .k = "port.direction", .v = "out" } }).?.canal);
    // Os lados.
    try t.expectEqual(Canal.esquerdo, canalDe("RL"));
    try t.expectEqual(Canal.direito, canalDe("SR"));
    try t.expectEqual(Canal.ambos, canalDe("MONO"));
    try t.expectEqual(Canal.ambos, canalDe("FC"));
    try t.expectEqual(Canal.nenhum, canalDe("LFE"));
    try t.expect(liga(.esquerdo, .esquerdo));
    try t.expect(!liga(.esquerdo, .direito));
    try t.expect(liga(.ambos, .direito));
    try t.expect(liga(.direito, .ambos));
    try t.expect(!liga(.nenhum, .ambos));
}

test "som de um programa: a lista da escolha junta os streams, tira o larperCord e ordena" {
    const nosso: u32 = 100;
    var l: Lista = .{};
    const saida = Par{ .k = "media.class", .v = "Stream/Output/Audio" };
    const spotify = leNo(&.{ saida, .{ .k = "application.name", .v = "Spotify" }, .{ .k = "application.process.id", .v = "5" } });
    const firefox_a = leNo(&.{ saida, .{ .k = "application.name", .v = "Firefox" }, .{ .k = "application.process.id", .v = "7" } });
    const firefox_b = leNo(&.{ saida, .{ .k = "application.name", .v = "firefox" }, .{ .k = "application.process.id", .v = "8" } });
    const nos = leNo(&.{ saida, .{ .k = "application.name", .v = "larperCord" }, .{ .k = "application.process.id", .v = "100" } });
    const anonimo = leNo(&.{saida});
    const microfone = leNo(&.{ .{ .k = "media.class", .v = "Stream/Input/Audio" }, .{ .k = "application.name", .v = "OBS" } });
    l.poe(&spotify, false, nosso);
    l.poe(&firefox_a, false, nosso);
    l.poe(&firefox_b, true, nosso);
    l.poe(&nos, true, nosso);
    l.poe(&anonimo, true, nosso);
    l.poe(&microfone, true, nosso);
    l.ordena();
    try t.expectEqual(@as(usize, 2), l.n);
    try t.expectEqualStrings("Firefox", l.slice()[0].nome.slice());
    // Um dos dois streams do Firefox toca: o programa toca.
    try t.expect(l.slice()[0].tocando);
    try t.expectEqualStrings("Spotify", l.slice()[1].nome.slice());
    try t.expect(!l.slice()[1].tocando);
    // Cheia: o resto fica de fora sem estourar.
    var cheia: Lista = .{};
    var buf: [8]u8 = undefined;
    for (0..Lista.max + 5) |i| {
        const nome = std.fmt.bufPrint(&buf, "app{d}", .{i}) catch unreachable;
        const n = leNo(&.{ saida, .{ .k = "application.name", .v = nome } });
        cheia.poe(&n, false, nosso);
    }
    try t.expectEqual(@as(usize, Lista.max), cheia.n);
}

test "som de um programa: o estado do programa escolhido e a frase do painel" {
    try t.expectEqual(AppEstado.sumiu, appEstado(0, 0, 0));
    try t.expectEqual(AppEstado.quieto, appEstado(2, 0, 0));
    try t.expectEqual(AppEstado.tocando, appEstado(2, 1, 2));
    // Tocando, mas nenhuma ligação de pé (o PipeWire recusou ou desfez): o painel avisa.
    try t.expectEqual(AppEstado.sem_ligacao, appEstado(2, 1, 0));
    try t.expectEqual(Rotulo.app_sem_ligacao, rotulo(.pipewire_app, .sem_ligacao, .nenhum));
    // O que abriu de verdade decide a frase.
    try t.expectEqual(Rotulo.som_do_app, rotulo(.processo_app, null, .nenhum));
    try t.expectEqual(Rotulo.tudo_menos_nos, rotulo(.processos, null, .nenhum));
    try t.expectEqual(Rotulo.tudo_com_call, rotulo(.saida_padrao, null, .nenhum));
    // O monitor do PipeWire leva a call junto também.
    try t.expectEqual(Rotulo.tudo_com_call, rotulo(.pipewire, null, .nenhum));
    try t.expectEqual(Rotulo.tom_teste, rotulo(.teste, null, .nenhum));
    try t.expectEqual(Rotulo.nenhum, rotulo(.nenhum, null, .nenhum));
    // Linux, um programa: tocando, pausado ou sem stream.
    try t.expectEqual(Rotulo.som_do_app, rotulo(.pipewire_app, .tocando, .nenhum));
    try t.expectEqual(Rotulo.app_quieto, rotulo(.pipewire_app, .quieto, .nenhum));
    try t.expectEqual(Rotulo.app_sumiu, rotulo(.pipewire_app, .sumiu, .nenhum));
    try t.expectEqual(Rotulo.som_do_app, rotulo(.pipewire_app, null, .nenhum));
    // O estado do programa só vale para o do Linux.
    try t.expectEqual(Rotulo.som_do_app, rotulo(.processo_app, .sumiu, .nenhum));
    try t.expectEqual(Rotulo.tudo_menos_nos, rotulo(.processos, .sumiu, .nenhum));
}

test "som de um programa: a janela de um ancestral nosso não inclui a árvore dele" {
    const nosso: u32 = 500;
    // explorer (10) abriu o terminal (20), que abriu o larperCord (500). O Spotify (30) é
    // filho do explorer também.
    const procs = [_]Proc{ .{ .pid = 4, .pai = 0 }, .{ .pid = 10, .pai = 4 }, .{ .pid = 20, .pai = 10 }, .{ .pid = nosso, .pai = 20 }, .{ .pid = 30, .pai = 10 }, .{ .pid = 31, .pai = 30 } };
    try t.expect(ehAncestral(20, nosso, &procs));
    try t.expect(ehAncestral(10, nosso, &procs));
    try t.expect(ehAncestral(4, nosso, &procs));
    try t.expect(!ehAncestral(30, nosso, &procs));
    try t.expect(!ehAncestral(31, nosso, &procs));
    try t.expect(!ehAncestral(nosso, nosso, &procs));
    try t.expect(!ehAncestral(0, nosso, &procs));
    // Um laço de pid reusado (a -> b -> a) não trava.
    const laco = [_]Proc{ .{ .pid = nosso, .pai = 7 }, .{ .pid = 7, .pai = 8 }, .{ .pid = 8, .pai = 7 } };
    try t.expect(!ehAncestral(99, nosso, &laco));
    try t.expect(ehAncestral(8, nosso, &laco));
    // Sem a gente na lista: não dá para saber, não é.
    try t.expect(!ehAncestral(10, 777, &procs));
    // A escolha: o terminal (ancestral) vai como tudo menos nós, com o porquê; o Spotify vai só ele.
    const term = daJanela(20, nosso, false, ehAncestral(20, nosso, &procs));
    try t.expectEqual(@as(u32, 0), term.pid);
    try t.expectEqual(tela_som.Passo.janela_ancestral, term.recusa);
    try t.expectEqualSlices(Tentativa, &.{ .menos_nos, .saida_inteira }, tentativasWindows(22631, term.pid, nosso));
    const spot = daJanela(30, nosso, false, ehAncestral(30, nosso, &procs));
    try t.expectEqual(DaJanela{ .pid = 30 }, spot);
    try t.expectEqual(Tentativa.so_app, tentativasWindows(22631, spot.pid, nosso)[0]);
    // A frase do painel: tudo menos o larperCord, como aviso.
    try t.expectEqual(Rotulo.tudo_menos_nos_aviso, rotulo(.processos, null, term.recusa));
    try t.expectEqual(Rotulo.tudo_com_call_aviso, rotulo(.saida_padrao, null, .initialize));
    try t.expectEqual(Rotulo.tudo_menos_nos, rotulo(.processos, null, .nenhum));
}

test "som de um programa: a moldura da loja sem o app de dentro não é programa nenhum" {
    const nosso: u32 = 500;
    const m = daJanela(900, nosso, true, false);
    try t.expectEqual(@as(u32, 0), m.pid);
    try t.expectEqual(tela_som.Passo.moldura_sem_app, m.recusa);
    try t.expectEqualSlices(Tentativa, &.{ .menos_nos, .saida_inteira }, tentativasWindows(22631, m.pid, nosso));
    // A janela que não disse o pid; a nossa (sem aviso).
    try t.expectEqual(tela_som.Passo.janela_sem_app, daJanela(0, nosso, false, false).recusa);
    try t.expectEqual(DaJanela{ .pid = 0 }, daJanela(nosso, nosso, false, false));
    for ([_]tela_som.Passo{ .janela_ancestral, .moldura_sem_app, .janela_sem_app }) |p| try t.expect(p.nome().len > 0 and !p.hresult());
}

test "som de um programa: depois de uma ativação que demorou, não espera de novo" {
    try t.expect(!pula(.so_app, false));
    try t.expect(!pula(.menos_nos, false));
    try t.expect(pula(.so_app, true));
    try t.expect(pula(.menos_nos, true));
    try t.expect(!pula(.saida_inteira, true));
}

test "som de um programa: as ligações que morrem saem e são refeitas, até um limite" {
    var l: Ligacoes = .{};
    try t.expect(l.podeLigar(1, 100));
    const a = l.poe(1, 100).?;
    const b = l.poe(2, 101).?;
    try t.expectEqual(@as(u32, 2), l.vivas());
    // Já ligada: não liga de novo.
    try t.expect(!l.podeLigar(1, 100));
    try t.expectEqual(@as(?usize, a), l.acha(1, 100));
    // O PipeWire desfez a primeira: sai das vivas e pode ser refeita.
    l.morreu(a);
    try t.expectEqual(@as(u32, 1), l.vivas());
    try t.expect(l.acha(1, 100) == null);
    try t.expect(l.podeLigar(1, 100));
    // Morrendo `max_falhas` vezes, para de tentar (nada de laço com o PipeWire).
    var k: usize = 1;
    while (k < Ligacoes.max_falhas) : (k += 1) l.morreu(l.poe(1, 100).?);
    try t.expect(!l.podeLigar(1, 100));
    // A porta sumiu e voltou com outro id: começa do zero; a de antes também é esquecida.
    l.esquecePorta(1);
    try t.expect(l.podeLigar(1, 100));
    // Tirar (a porta sumiu) não conta falha.
    l.tira(b);
    try t.expectEqual(@as(u32, 0), l.vivas());
    try t.expect(l.podeLigar(2, 101));
    // Cheia: sem lugar.
    var cheia: Ligacoes = .{};
    for (0..Ligacoes.max) |i| _ = cheia.poe(@intCast(i), 1000).?;
    try t.expect(cheia.poe(9999, 1000) == null);
    try t.expect(!cheia.podeLigar(9999, 1000));
}

test "som de um programa: a lista diz \"procurando\" no primeiro segundo" {
    try t.expectEqual(ListaEstado.carregando, listaEstado(0, null));
    try t.expectEqual(ListaEstado.carregando, listaEstado(0, 0));
    try t.expectEqual(ListaEstado.carregando, listaEstado(0, carregando_ms - 1));
    try t.expectEqual(ListaEstado.vazia, listaEstado(0, carregando_ms));
    try t.expectEqual(ListaEstado.com_apps, listaEstado(2, 10));
}
