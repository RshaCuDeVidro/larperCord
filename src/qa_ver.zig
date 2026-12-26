//! QA de "Ver" nos arquivos da conversa (QA_SUITE=ver; ui/ver_arquivo.zig): texto com busca e
//! cópia, Markdown, planilhas e PDF (com o PDF aberto na jaula de platform/pdf_caixa.c).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const qa = @import("ui/qa.zig");
const ver = @import("ui/ver_arquivo.zig");
const pdf = @import("platform/pdf.zig");
const sys = @import("platform/sys.zig");
const R = @import("qa_runner.zig");
const Op = R.Op;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 20_000 } };
}
fn key(k: c_int) Op {
    return .{ .key = .{ .key = k } };
}
fn abre(comptime nome: []const u8, comptime bytes: []const u8) Op {
    return .{ .run = struct {
        fn f(_: *App) void {
            _ = ver.openBytes(nome, bytes);
        }
    }.f };
}
fn tem(comptime marca: []const u8) *const fn (*App) bool {
    return struct {
        fn f(_: *App) bool {
            return qa.find(marca) != null;
        }
    }.f;
}
fn fechado(_: *App) bool {
    return !ver.isOpen() and qa.find("file-view") == null;
}
/// No Windows a área de transferência devolve CRLF; os textos conferidos usam só LF.
fn clipIgual(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    for (a) |ch| {
        if (ch == '\r') continue;
        if (i >= b.len or b[i] != ch) return false;
        i += 1;
    }
    return i == b.len;
}
fn clipContem(a: []const u8, b: []const u8) bool {
    if (b.len == 0) return true;
    for (a, 0..) |ch, ini| {
        if (ch == '\r' or ch != b[0]) continue;
        var i = ini;
        var k: usize = 0;
        while (k < b.len) : (k += 1) {
            while (i < a.len and a[i] == '\r') i += 1;
            if (i >= a.len or a[i] != b[k]) break;
            i += 1;
        }
        if (k == b.len) return true;
    }
    return false;
}
fn clip(comptime quer: []const u8) *const fn (*App) bool {
    return struct {
        fn f(_: *App) bool {
            const z = c.SDL_GetClipboardText() orelse return false;
            defer c.SDL_free(z);
            return clipIgual(std.mem.span(z), quer);
        }
    }.f;
}
/// O que foi copiado contém `parte`.
fn clipTem(comptime parte: []const u8) *const fn (*App) bool {
    return struct {
        fn f(_: *App) bool {
            const z = c.SDL_GetClipboardText() orelse return false;
            defer c.SDL_free(z);
            return clipContem(std.mem.span(z), parte);
        }
    }.f;
}
fn ponto(comptime k: []const u8, fx: f32, fy: f32) R.Target {
    return .{ .at = .{ .key = k, .fx = fx, .fy = fy } };
}
fn arrasta(de: R.Target, ate: R.Target) Op {
    return .{ .drag = .{ .from = de, .to = ate } };
}
fn ctrl(k: c_int) Op {
    return .{ .key = .{ .key = k, .ctrl = true } };
}
fn escolhido(app: *App) bool {
    return ver.qaSelecao() and app.st.selection.empty();
}
fn nadaEscolhido(_: *App) bool {
    return !ver.qaSelecao();
}
/// No Windows o texto sai de leitura de imagem: as letras podem variar, e só as palavras valem.
const texto_exato = !sys.windows;
fn textoPronto(_: *App) bool {
    if (!pdf.disponivel) return true;
    const t = ver.qaTexto() orelse return false;
    return !texto_exato or std.mem.startsWith(u8, t, "web crawling & js <analysis>\n") and std.mem.indexOf(u8, t, "\n    gau --subs alvo.com\n") != null;
}
fn leuEscaneado(_: *App) bool {
    if (!pdf.disponivel) return true;
    const tess = @import("platform/tesseract.zig");
    if (texto_exato and tess.probed() and !tess.current().usable()) return true;
    const t = ver.qaTexto() orelse return false;
    return std.mem.indexOf(u8, t, "endpoints") != null;
}
fn achou(comptime n: usize) *const fn (*App) bool {
    return struct {
        fn f(_: *App) bool {
            return ver.qaAchados() == n;
        }
    }.f;
}
fn pagina(comptime n: u32) *const fn (*App) bool {
    return struct {
        fn f(_: *App) bool {
            if (!pdf.disponivel) return true;
            const p = ver.qaPagina() orelse return false;
            // A4 de pé, com o lado maior no tamanho pedido.
            return p.n == n and p.h == pdf.lado and p.w > p.h * 0.70 and p.w < p.h * 0.72;
        }
    }.f;
}

const codigo = blk: {
    @setEvalBranchQuota(400_000);
    var t: []const u8 = "const std = @import(\"std\");\n/* um\n   comentário */\npub fn main() void {\n    const x = 42; // aqui\n}\n";
    for (0..200) |i| t = t ++ std.fmt.comptimePrint("// linha {d}\n", .{i});
    break :blk t ++ "const fim = \"ALVO\";\n";
};

/// O servidor de demonstração não manda o @everyone, que todo servidor de verdade tem.
fn comoTodos(app: *App) void {
    const g = app.st.guild;
    if (app.store.roles.get(g) == null) {
        const nome = app.store.gpa.dupe(u8, "@everyone") catch return;
        app.store.roles.put(app.store.gpa, g, .{ .id = g, .guild = g, .name = nome, .permissions = 1 << 10 }) catch return;
    }
    antes_perm = app.store.permissions(g);
    app.store.ver_como = .{ .guild = g, .cargo = g };
}
var antes_perm: u64 = 0;
fn soDeTodos(app: *App) bool {
    const g = app.st.guild;
    const todos = app.store.roles.get(g) orelse return false;
    const agora = app.store.permissions(g);
    return agora & ~todos.permissions == 0 and agora != antes_perm;
}
fn voltei(app: *App) bool {
    return app.store.ver_como == null and qa.find("ver-como") == null and app.store.permissions(app.st.guild) == antes_perm;
}

/// Arquivos feitos para derrubar, travar ou enganar o visualizador, um por quadro de teste.
const hostis = [_]struct { nome: []const u8, bytes: []const u8 }{
    .{ .nome = "links.md", .bytes = "[a](file:///etc/passwd) [b](javascript:alert(1)) [c](smb://x/y) ![d](https://x.example/p.png) <@123456789012345678> @everyone [e](https://discord.com@mal.example)" },
    .{ .nome = "fundo.md", .bytes = blk: {
        @setEvalBranchQuota(100_000);
        const p: [6000]u8 = @splat('>');
        const q: [6000]u8 = @splat('*');
        const r: [3000]u8 = @splat('[');
        const t: [3000]u8 = @splat('`');
        break :blk &p ++ "\n\n" ++ &q ++ "\n\n" ++ &r ++ "\n\n" ++ &t;
    } },
    .{ .nome = "canos.md", .bytes = "|" ++ &@as([3000]u8, @splat('|')) ++ "\n|---|\n|" ++ &@as([3000]u8, @splat('|')) },
    .{ .nome = "bidi.md", .bytes = "\u{202E}fdp.exe\u{202C} \u{2066}x \u{0627}\u{0644} **\u{202E}\u{0301}\u{0301}**\n" },
    .{ .nome = "invalido.md", .bytes = "# \xff\xfe\x80\xc3 \xed\xa0\x80 **\xf0\x9f** `\xe2\x80`" },
    .{ .nome = "linha.json", .bytes = &@as([200_000]u8, @splat('{')) },
    .{ .nome = "formula.csv", .bytes = "=cmd|' /C calc'!A0,@SUM(1),\"=1\n+2\"\n\"sem fim" },
    .{ .nome = "virgulas.csv", .bytes = &@as([50_000]u8, @splat(',')) },
    .{ .nome = "linhas.csv", .bytes = &@as([50_000]u8, @splat('\n')) },
    .{ .nome = "vazio.csv", .bytes = "\n" },
    .{ .nome = "zip.xlsx", .bytes = "PK\x05\x06" ++ "\x00\x00\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\x7f\x00\x00" },
    .{ .nome = "aninhado.pdf", .bytes = "%PDF-1.7\n1 0 obj " ++ &@as([20_000]u8, @splat('[')) ++ "\ntrailer<</Root 1 0 R>>" },
};
var hostil: usize = 0;
var hostil_quadros: u32 = 0;
fn passaHostis(_: *App) bool {
    // Cada um fica aberto alguns quadros, rolado e com busca, antes do próximo.
    if (hostil_quadros == 0) {
        if (hostil == hostis.len) {
            ver.close();
            return true;
        }
        if (!ver.openBytes(hostis[hostil].nome, hostis[hostil].bytes)) return false;
    }
    hostil_quadros += 1;
    if (hostil_quadros > 20 and !ver.qaTrabalhando()) {
        hostil += 1;
        hostil_quadros = 0;
    }
    return false;
}

/// Windows: o ataque dentro da jaula, com um arquivo da pessoa de isca.
var fugas: std.ArrayList(u8) = .empty;
fn ataca(_: *App) void {
    if (comptime !sys.windows) return;
    const isca = "qa-out/isca-pdf.txt";
    _ = c.SDL_SaveFile(isca, "segredo", 7);
    var b: [1024]u8 = undefined;
    const cwd = c.SDL_GetCurrentDirectory() orelse return;
    defer c.SDL_free(cwd);
    const cam = std.fmt.bufPrint(&b, "{s}{s}", .{ std.mem.span(cwd), isca }) catch return;
    pdf.qaAtaque(cam, &fugas) catch |e| fugas.print(std.heap.c_allocator, "falhou: {t}", .{e}) catch {};
    std.debug.print("{s}\n", .{fugas.items});
}
fn ninguemFugiu(_: *App) bool {
    if (comptime !sys.windows) return true;
    return std.mem.indexOf(u8, fugas.items, "ESCAPOU") == null and std.mem.count(u8, fugas.items, "barrado") == 11 and std.mem.endsWith(u8, fugas.items, "FIM\n");
}

fn imagemAberta(_: *App) bool {
    return @import("ui/codigo_imagem.zig").isOpen() and qa.find("code-image-copy") != null;
}
fn soAImagemFechou(_: *App) bool {
    return !@import("ui/codigo_imagem.zig").isOpen() and ver.isOpen();
}
pub const ops = [_]Op{
    s("ver: arquivos hostis"),
    .{ .expect = .{ .name = "nenhum derruba nem trava o app", .check = passaHostis, .timeout_ms = 300_000 } },
    expect("e a janela fecha", fechado),
    .{ .run = ataca },
    expect("nada sai da jaula do PDF (Windows)", ninguemFugiu),
    s("ver como cargo"),
    .{ .run = comoTodos },
    expect("a faixa avisa", tem("ver-como-sair")),
    expect("as permissões ficam as do @everyone", soDeTodos),
    .{ .shot = "ver-como-cargo" },
    click("ver-como-sair"),
    expect("\"Voltar ao normal\" volta", voltei),

    s("ver: texto"),
    abre("main.zig", codigo),
    expect("o código abre com as linhas", tem("file-line:4")),
    .{ .shot = "ver-codigo" },
    click("file-search"),
    .{ .text = "alvo" },
    expect("a busca acha sem ligar para maiúsculas", achou(1)),
    expect("e rola até a linha", tem("file-line:207")),
    .{ .shot = "ver-busca" },
    click("file-copy"),
    expect("\"Copiar tudo\" copia o arquivo inteiro", clip(codigo)),
    arrasta(ponto("file-line:207", 0.3, 0.5), ponto("file-line:206", 0.3, 0.5)),
    expect("arrastar escolhe o texto do arquivo, e não o da conversa atrás", escolhido),
    .{ .shot = "ver-selecao" },
    key(c.ImGuiKey_F5), // (tira o foco da busca)
    ctrl(c.ImGuiKey_A),
    ctrl(c.ImGuiKey_C),
    expect("Ctrl+A e Ctrl+C levam tudo", clip(codigo[0 .. codigo.len - 1])),
    click("file-search"),
    ctrl(c.ImGuiKey_A),
    .{ .text = "const std" },
    expect("a busca volta ao começo", tem("file-line:1")),
    arrasta(ponto("file-line:1", 0.005, 0.5), ponto("file-line:2", 0.005, 0.5)),
    ctrl(c.ImGuiKey_C),
    expect("arrastar nos números copia as linhas inteiras", clip("const std = @import(\"std\");\n/* um\n")),
    .{ .dclick = ponto("file-line:4", 0.045, 0.5) },
    ctrl(c.ImGuiKey_C),
    expect("dois cliques copiam uma palavra", clip("pub")),
    .{ .click = ponto("file-line:12", 0.9, 0.5) },
    expect("um clique desfaz a escolha", nadaEscolhido),
    click("file-image"),
    expect("\"Imagem\" abre o arquivo como imagem", imagemAberta),
    .{ .shot = "ver-imagem" },
    key(c.ImGuiKey_Escape),
    expect("Esc fecha só a imagem", soAImagemFechou),
    key(c.ImGuiKey_Escape),
    expect("Esc fecha", fechado),
    abre("falso.txt", "MZ\x00\x01\x02"),
    expect("um binário com nome de texto é recusado", tem("file-failed")),
    click("file-close"),
    expect("o X fecha", fechado),

    s("ver: markdown"),
    abre("LEIAME.md", "# Título\n\nUm **negrito**, `código` e [um link](https://example.com).\n\n#### Fundo\n\n- [x] feito\n- [ ] falta\n\n---\n\n| Nome | Qtd |\n|---|--:|\n| Pão | 12 |\n\n```zig\nconst a = 1;\n```\n"),
    expect("o Markdown aparece em blocos", tem("file-block:6")),
    .{ .wait = 150 },
    .{ .shot = "ver-markdown" },
    arrasta(ponto("file-block:1", 0.0, 0.5), ponto("file-block:1", 0.99, 0.5)),
    expect("dá para escolher o texto formatado", escolhido),
    ctrl(c.ImGuiKey_C),
    expect("e ele vem sem as marcas", clip("Um negrito, código e um link.")),
    ctrl(c.ImGuiKey_A),
    .{ .shot = "ver-markdown-tudo" },
    ctrl(c.ImGuiKey_C),
    expect("Ctrl+A pega todos os blocos", clipTem("Título\nUm negrito")),
    key(c.ImGuiKey_Escape),
    expect("Esc fecha", fechado),

    s("ver: planilhas"),
    abre("precos.csv", "Produto;Preço;Obs\nMaçã;1,50;\"verde; pequena\"\nPão;12,00;\n"),
    expect("o .csv vira tabela", tem("file-cell:2:1")),
    .{ .shot = "ver-csv" },
    click("file-copy"),
    expect("e copia no formato do Excel", clip("Produto\tPreço\tObs\nMaçã\t1,50\tverde; pequena\nPão\t12,00\t\n")),
    click("file-cell:2:0"),
    ctrl(c.ImGuiKey_C),
    expect("uma célula clicada se copia sozinha", clip("Pão")),
    arrasta(ponto("file-cell:1:0", 0.5, 0.5), ponto("file-cell:2:1", 0.5, 0.5)),
    .{ .shot = "ver-celulas" },
    click("file-copy"),
    expect("e um quadro de células também", clip("Maçã\t1,50\nPão\t12,00\n")),
    key(c.ImGuiKey_Escape),
    abre("dados.xlsx", @embedFile("qa_arquivos/planilha.xlsx")),
    expect("o .xlsx abre com as abas", tem("file-tab:2")),
    expect("e as células da primeira", tem("file-cell:0:1")),
    .{ .shot = "ver-xlsx" },
    click("file-tab:2"),
    expect("a outra aba troca a tabela", struct {
        fn f(_: *App) bool {
            const t = ver.qaTabela();
            return t.linhas.len == 1 and t.linhas[0].len == 1 and std.mem.eql(u8, t.linhas[0][0], "7");
        }
    }.f),
    key(c.ImGuiKey_Escape),
    abre("mentira.xlsx", "PK\x03\x04 nada disso"),
    expect("um .xlsx falso é recusado", tem("file-failed")),
    key(c.ImGuiKey_Escape),

    s("ver: pdf"),
    abre("conta.pdf", @embedFile("qa_arquivos/bom.pdf")),
    expect("a primeira página aparece, desenhada fora do app", pagina(1)),
    .{ .shot = "ver-pdf" },
    key(c.ImGuiKey_RightArrow),
    expect("a seta vai para a segunda", pagina(2)),
    key(c.ImGuiKey_End),
    expect("End vai para a última", pagina(3)),
    key(c.ImGuiKey_Escape),
    expect("Esc fecha", fechado),
    abre("texto.pdf", @embedFile("qa_arquivos/texto.pdf")),
    expect("o texto da página chega com os recuos do código", textoPronto),
} ++ (if (texto_exato) [_]Op{
    arrasta(ponto("file-word:1", 0.01, 0.5), ponto("file-word:4", 0.99, 0.5)),
    expect("arrastar na página escolhe o texto dela, e não o da conversa", escolhido),
    .{ .shot = "ver-pdf-selecao" },
    ctrl(c.ImGuiKey_C),
    expect("Ctrl+C copia o que foi escolhido", clip("crawling & js <analysis>")),
    .{ .dclick = ponto("file-word:5", 0.5, 0.5) },
    click("file-copy"),
    expect("dois cliques escolhem a palavra", clip("descobrir")),
    arrasta(ponto("file-word:8", 0.99, 0.5), ponto("file-word:5", 0.01, 0.5)),
    ctrl(c.ImGuiKey_C),
    expect("de trás para a frente também", clip("descobrir todos os endpoints,")),
    ctrl(c.ImGuiKey_A),
    .{ .shot = "ver-pdf-tudo" },
    ctrl(c.ImGuiKey_C),
    expect("Ctrl+A pega a página", clipTem("def f():\n    return \"x\" + 1\ncoluna esquerda 0\ncoluna esquerda 1")),
} else [_]Op{}) ++ [_]Op{
    key(c.ImGuiKey_Escape),
    abre("escaneado.pdf", @embedFile("qa_arquivos/escaneado.pdf")),
    expect("uma página digitalizada abre", pagina(1)),
} ++ (if (texto_exato) [_]Op{
    expect("e oferece ler o texto da imagem", tem("file-ocr")),
    click("file-ocr"),
} else [_]Op{}) ++ [_]Op{
    // O Tesseract no build de debug lê esta página em vários segundos, e na CI lenta passa
    // dos 20 s de sempre (com QA_SLOW dá ainda mais folga).
    .{ .expect = .{ .name = "o texto lido da imagem dá para copiar", .check = leuEscaneado, .timeout_ms = 120_000 } },
    ctrl(c.ImGuiKey_A),
    .{ .shot = "ver-pdf-escaneado" },
    key(c.ImGuiKey_Escape),
    abre("javascript.pdf", @embedFile("qa_arquivos/js.pdf")),
    expect("um PDF com JavaScript e \"abrir programa\" só mostra a página", pagina(1)),
    key(c.ImGuiKey_Escape),
    abre("estragado.pdf", "%PDF-1.7\n1 0 obj <</Type/Catalog/Pages 1 0 R>> endobj trailer<</Root 1 0 R>>"),
    expect("um PDF estragado diz que não deu", tem("file-failed")),
    key(c.ImGuiKey_Escape),
    abre("mentira.pdf", "#!/bin/sh\necho oi"),
    expect("o que não é PDF nem chega ao leitor", tem("file-failed")),
    key(c.ImGuiKey_Escape),
    expect("e fecha", fechado),
};
