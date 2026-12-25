//! QA_SUITE=legenda: o estúdio da legenda (ui/legenda_gif.zig) de ponta a ponta. Os estilos
//! prontos, os textos soltos arrastados na prévia, desfazer, o trecho, o corte, o tamanho real do
//! arquivo, e um GIF da bandeja trocado pelo legendado. Os arquivos feitos ficam em
//! qa-out/legenda/, para conferir quadro a quadro com o ffmpeg.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const legenda = @import("ui/legenda_gif.zig");
const lc = @import("core/legenda_gif.zig");
const pj = @import("core/legenda_projeto.zig");
const ge = @import("core/gif_escrita.zig");
const types = @import("core/types.zig");

const exportar = @import("qa_exportar.zig");

const alloc = std.heap.c_allocator;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 4000 } };
}
fn demora(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 150000 } };
}
fn tecla(k: c_int, ctrl: bool, shift: bool) Op {
    return .{ .key = .{ .key = k, .ctrl = ctrl, .shift = shift } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}

const gif_w = 400;
const gif_h = 240;
const gif_n = 20;

/// Um GIF de 2 s em que cada décimo tem uma cor e a metade de cima é mais clara: dá para ver
/// no arquivo legendado qual quadro é qual, a ordem e o corte.
fn fazerGif() ![]u8 {
    var esc = try ge.Escritor.init(alloc, gif_w, gif_h, .{});
    defer esc.deinit();
    const px = try alloc.alloc(u8, gif_w * gif_h * 4);
    defer alloc.free(px);
    for (0..gif_n) |i| {
        const v: u8 = @intCast(i * 12);
        for (0..gif_h) |y| for (0..gif_w) |x| {
            px[(y * gif_w + x) * 4 ..][0..4].* = .{ v, if (y < gif_h / 2) 160 else 60, if (x < gif_w / 2) 200 else 40, 255 };
        };
        try esc.quadro(px, 100, .nenhuma);
    }
    return esc.fim();
}

fn caminho(buf: []u8, nome: []const u8) []const u8 {
    const cwd = c.SDL_GetCurrentDirectory() orelse return "";
    defer c.SDL_free(cwd);
    return std.fmt.bufPrint(buf, "{s}qa-out/legenda/{s}", .{ std.mem.span(cwd), nome }) catch "";
}

fn gravar(nome: [:0]const u8, dados: []const u8) void {
    _ = c.SDL_CreateDirectory("qa-out");
    _ = c.SDL_CreateDirectory("qa-out/legenda");
    _ = c.SDL_SaveFile(nome.ptr, dados.ptr, dados.len);
}

fn anexar(app: *App) void {
    const g = fazerGif() catch return;
    defer alloc.free(g);
    gravar("qa-out/legenda/original.gif", g);
    var b: [1200]u8 = undefined;
    app.attachFile(caminho(&b, "original.gif"));
}
fn naBandeja(app: *App) bool {
    return app.st.uploads.items.len == 1 and app.st.uploads.items[0].width == gif_w and qa.find("upload-caption:0") != null;
}
fn proj() ?*const pj.Projeto {
    return (legenda.qaEstado() orelse return null).p;
}
fn abriu(_: *App) bool {
    const e = legenda.qaEstado() orelse return false;
    return e.fase == .pronto;
}
fn textoFilme(_: *App) bool {
    const p = proj() orelse return false;
    return p.n == 1 and p.modo == .nenhum and std.mem.eql(u8, pj.sliceDe(&p.soltos[0].texto), "ola 1");
}
fn doisTextos(_: *App) bool {
    const p = proj() orelse return false;
    return p.n == 2 and std.mem.eql(u8, pj.sliceDe(&p.soltos[1].texto), "dois");
}
var lugar: [2]f32 = .{ 0, 0 };
fn guardarLugar(_: *App) void {
    if (proj()) |p| lugar = .{ p.soltos[1].x, p.soltos[1].y };
}
fn andou(_: *App) bool {
    const p = proj() orelse return false;
    // Arrastado do meio (0,5) para a esquerda e para cima.
    return p.soltos[1].x < lugar[0] - 0.1 and p.soltos[1].y < lugar[1] - 0.1;
}
fn voltouLugar(_: *App) bool {
    const p = proj() orelse return false;
    return p.soltos[1].x == lugar[0] and p.soltos[1].y == lugar[1];
}
fn umTexto(_: *App) bool {
    return (proj() orelse return false).n == 1;
}
fn cortou(_: *App) bool {
    const p = proj() orelse return false;
    return p.corte[2] < 0.7 and p.corte[3] > 0.99;
}
fn trechoMenor(_: *App) bool {
    const p = proj() orelse return false;
    return p.ini_ms > 300 and p.ini_ms < 700;
}
fn temArquivo(_: *App) bool {
    return (legenda.qaEstado() orelse return false).pronto != null;
}
/// Mudou: o arquivo antigo não vale mais.
fn semArquivo(_: *App) bool {
    return (legenda.qaEstado() orelse return false).pronto == null;
}
var guardados: usize = 0;
fn guardarArquivo(_: *App) void {
    const p = legenda.qaArquivo() orelse return;
    var n: usize = 0;
    const d = c.SDL_LoadFile(p.ptr, &n) orelse return;
    defer c.SDL_free(d);
    var b: [64]u8 = undefined;
    const nome = std.fmt.bufPrintSentinel(&b, "qa-out/legenda/feito-{d}{s}", .{ guardados, std.fs.path.extension(p) }, 0) catch return;
    guardados += 1;
    gravar(nome, @as([*]const u8, @ptrCast(d))[0..n]);
}
/// O GIF pronto tem as medidas do projeto, e o tamanho mostrado é o do arquivo.
fn arquivoCerto(_: *App) bool {
    const e = legenda.qaEstado() orelse return false;
    const p = legenda.qaArquivo() orelse return false;
    var n: usize = 0;
    const d = c.SDL_LoadFile(p.ptr, &n) orelse return false;
    defer c.SDL_free(d);
    const b = @as([*]const u8, @ptrCast(d))[0..n];
    if (n < 13 or n != e.pronto.? or !std.mem.eql(u8, b[0..6], "GIF89a")) return false;
    const w = std.mem.readInt(u16, b[6..8], .little);
    const h = std.mem.readInt(u16, b[8..10], .little);
    const dims = pj.dims(e.p, gif_w, gif_h, e.p.lado_gif);
    return w == dims[0] and h == dims[1];
}
fn trocouBandeja(app: *App) bool {
    if (app.st.popup != .none or app.st.uploads.items.len != 1) return false;
    const u = &app.st.uploads.items[0];
    return types.isPrivateFile(u.path) and std.mem.endsWith(u8, u.path, ".gif") and !u.editavel and u.width > 0;
}
fn limparBandeja(app: *App) void {
    app.st.uploads.clearRetainingCapacity();
}
fn semCorte(_: *App) bool {
    const p = proj() orelse return false;
    return std.meta.eql(p.corte, pj.corte_inteiro) and p.ini_ms == 0;
}
fn barraPreta(_: *App) bool {
    const p = proj() orelse return false;
    return p.modo == .meme and p.estilo.cor_fundo == 0x111116 and std.mem.eql(u8, pj.sliceDe(&p.texto), "ola 1");
}
/// Um arquivo quebrado e um que não é imagem: dá erro na janela, sem cair nem travar.
fn anexarQuebrado(app: *App) void {
    const g = fazerGif() catch return;
    defer alloc.free(g);
    // Cabeçalho dizendo 65535×65535 e os dados pela metade.
    g[6..10].* = .{ 0xFF, 0xFF, 0xFF, 0xFF };
    gravar("qa-out/legenda/quebrado.gif", g[0 .. g.len / 2]);
    var b: [1200]u8 = undefined;
    const path = alloc.dupeSentinel(u8, caminho(&b, "quebrado.gif"), 0) catch return;
    app.st.uploads.append(app.gpa, .{ .path = path, .size = g.len / 2, .width = 100, .height = 100 }) catch alloc.free(path);
}
fn quebradoNaBandeja(_: *App) bool {
    return qa.find("upload-caption:0") != null;
}
fn falhou(_: *App) bool {
    const e = legenda.qaEstado() orelse return false;
    return e.fase == .falhou;
}
fn fechouTudo(app: *App) bool {
    return app.st.popup == .none and legenda.qaEstado() == null;
}

/// Tudo junto: vai e volta, 2×, girado, espelhado, e o texto só na primeira metade.
fn tudoEscolhido(_: *App) bool {
    const p = proj() orelse return false;
    return p.giro == 1 and p.estilo.espelhar and p.estilo.reproducao == .vai_volta and p.estilo.velocidade == 2;
}
fn textoMetade(_: *App) bool {
    const e = legenda.qaEstado() orelse return false;
    const fim = if (e.p.modo == .nenhum) e.p.soltos[0].fim_ms else e.p.leg_fim;
    return fim > 850 and fim < 1150;
}
/// O PNG da imagem parada: a assinatura e o tamanho mostrado.
fn pngCerto(_: *App) bool {
    const e = legenda.qaEstado() orelse return false;
    const p = legenda.qaArquivo() orelse return false;
    if (!std.mem.endsWith(u8, p, ".png")) return false;
    var n: usize = 0;
    const d = c.SDL_LoadFile(p.ptr, &n) orelse return false;
    defer c.SDL_free(d);
    return n == e.pronto.? and n > 8 and std.mem.eql(u8, @as([*]const u8, @ptrCast(d))[0..8], "\x89PNG\r\n\x1a\n");
}
fn temLegendar(_: *App) bool {
    return qa.find("menu:Legendar…") != null;
}
fn visorLegendar(app: *App) bool {
    return app.st.viewer != null and qa.find("viewer:Legendar") != null;
}
fn abriuDoVisor(app: *App) bool {
    return app.st.viewer == null and abriu(app);
}
fn enviou(app: *App) bool {
    return app.st.popup == .none and legenda.qaEstado() == null and app.st.uploads.items.len == 0;
}
/// Na janela estreita, os botões não se atropelam nem saem da tela.
fn cabe(app: *App) bool {
    const w = app.io.*.DisplaySize.x;
    const h = app.io.*.DisplaySize.y;
    const nomes = [_][]const u8{ "gif-caption-preview", "gif-caption-text", "gif-caption-send", "gif-caption-cancel", "gif-caption-tab:0", "gif-caption-tab:4" };
    for (nomes) |n| {
        const r = qa.find(n) orelse return false;
        if (r.x < 0 or r.y < 0 or r.right() > w or r.bottom() > h) return false;
    }
    return qa.overlapping(&nomes) == null;
}

pub const ops = [_]Op{
    s("estúdio da legenda"),
    click("guild:500000"),
    run(anexar),
    demora("um GIF na bandeja ganha o Aa", naBandeja),
    click("upload-caption:0"),
    demora("o Aa da bandeja abre o arquivo do computador", abriu),
    .{ .text = "ola 1" },
    click("gif-caption-tab:0"),
    click("gif-caption-style:filme"),
    expect("num estilo de texto solto, a legenda escrita vira o texto", textoFilme),
    .{ .wait = 900 },
    .{ .shot = "legenda-estilo" },
    click("gif-caption-add"),
    .{ .wait = 150 },
    .{ .text = "dois" },
    expect("+ Texto põe outro, já com o foco no campo", doisTextos),
    .{ .wait = 600 },
    run(guardarLugar),
    .{ .drag = .{ .from = .{ .at = .{ .key = "gif-caption-preview", .fx = 0.5, .fy = 0.5 } }, .to = .{ .at = .{ .key = "gif-caption-preview", .fx = 0.25, .fy = 0.2 } } } },
    expect("o texto se arrasta na prévia", andou),
    .{ .wait = 700 },
    .{ .shot = "legenda-soltos" },
    click("gif-caption-undo"),
    expect("desfazer volta o lugar", voltouLugar),
    click("gif-caption-redo"),
    expect("refazer também", andou),
    demora("parado, o arquivo é feito e o tamanho de verdade aparece", temArquivo),
    expect("o GIF tem as medidas e o tamanho mostrados", arquivoCerto),
    run(guardarArquivo),
    click("gif-caption-tab:1"),
    .{ .wait = 200 },
    .{ .shot = "legenda-texto" },
    click("gif-caption-layer-x:2"),
    expect("o × da pílula tira o texto", umTexto),
    expect("mudou, o arquivo antigo não vale mais", semArquivo),
    s("tempo e corte"),
    click("gif-caption-tab:2"),
    .{ .drag = .{ .from = .{ .at = .{ .key = "gif-caption-timeline", .fx = 0.003, .fy = 0.5 } }, .to = .{ .at = .{ .key = "gif-caption-timeline", .fx = 0.25, .fy = 0.5 } } } },
    expect("a ponta da linha do tempo corta o começo", trechoMenor),
    .{ .wait = 200 },
    .{ .shot = "legenda-tempo" },
    click("gif-caption-tab:3"),
    click("gif-caption-crop"),
    .{ .wait = 150 },
    click("gif-caption-ratio:1"),
    expect("1:1 corta um quadrado", cortou),
    .{ .shot = "legenda-corte" },
    click("gif-caption-crop"),
    demora("cortado, o arquivo sai de novo", temArquivo),
    expect("e quadrado", arquivoCerto),
    run(guardarArquivo),
    click("gif-caption-tab:4"),
    .{ .wait = 200 },
    .{ .shot = "legenda-saida" },
    click("gif-caption-send"),
    demora("na bandeja, Enviar troca o arquivo pelo legendado", trocouBandeja),
    s("reabrir e arquivo quebrado"),
    run(limparBandeja),
    run(anexar),
    demora("outro GIF na bandeja", naBandeja),
    click("upload-caption:0"),
    demora("abre de novo, sem o corte e o trecho do outro", abriu),
    expect("o corte e o trecho começam do zero", semCorte),
    .{ .text = "ola 1" },
    click("gif-caption-tab:0"),
    click("gif-caption-style:barra-preta"),
    expect("numa barra, o texto solto vira a legenda", barraPreta),
    demora("a barra fica pronta", temArquivo),
    run(guardarArquivo),
    .{ .shot = "legenda-barra" },
    tecla(c.ImGuiKey_Escape, false, false),
    expect("Esc fecha", fechouTudo),
    run(limparBandeja),
    run(anexarQuebrado),
    expect("um GIF quebrado na bandeja", quebradoNaBandeja),
    click("upload-caption:0"),
    demora("o GIF quebrado (65535×65535 e pela metade) só diz que não deu", falhou),
    .{ .shot = "legenda-falhou" },
    tecla(c.ImGuiKey_Escape, false, false),
    expect("e fecha", fechouTudo),
    run(limparBandeja),
    s("vai e volta, girado, com emoji"),
    run(anexar),
    demora("um GIF na bandeja", naBandeja),
    click("upload-caption:0"),
    demora("abre", abriu),
    click("gif-caption-tab:0"),
    click("gif-caption-style:meme"),
    click("gif-caption-text"),
    tecla(c.ImGuiKey_A, true, false),
    .{ .text = "Olá, ação! 😂🔥" },
    click("gif-caption-tab:3"),
    click("gif-caption-rotate:right"),
    click("gif-caption-flip:h"),
    click("gif-caption-tab:2"),
    click("gif-caption-speed:5"),
    click("gif-caption-rep:vai_volta"),
    expect("girado, espelhado, 2× e vai e volta", tudoEscolhido),
    .{ .drag = .{ .from = .{ .at = .{ .key = "gif-caption-text-time", .fx = 0.998, .fy = 0.5 } }, .to = .{ .at = .{ .key = "gif-caption-text-time", .fx = 0.5, .fy = 0.5 } } } },
    expect("o texto só aparece na primeira metade", textoMetade),
    demora("o arquivo sai", temArquivo),
    run(guardarArquivo),
    .{ .shot = "legenda-tudo" },
    s("janela estreita"),
    .{ .resize = .{ 600, 800 } },
    .{ .wait = 300 },
    expect("em 600 px tudo cabe, sem atropelar", cabe),
    .{ .shot = "legenda-estreita" },
    click("gif-caption-tab:1"),
    .{ .wait = 200 },
    .{ .shot = "legenda-estreita-texto" },
    .{ .resize = .{ 400, 600 } },
    .{ .wait = 300 },
    expect("em 400×600 também", cabe),
    .{ .shot = "legenda-minima" },
    .{ .resize = .{ 1280, 800 } },
    .{ .wait = 300 },
    tecla(c.ImGuiKey_Escape, false, false),
    expect("Esc fecha", fechouTudo),
    run(limparBandeja),
    s("uma imagem da conversa"),
    click("channel:500008"),
    .{ .wait = 1500 },
    run(exportar.jumpTo("aurora.png")),
    expect("a foto aparece", exportar.attShown("aurora.png")),
    // As imagens de cima ainda chegam e empurram a conversa: pula de novo depois de assentar.
    .{ .wait = 2500 },
    run(exportar.jumpTo("aurora.png")),
    .{ .wait = 800 },
    .{ .rclick = .{ .dyn = exportar.attTarget("aurora.png") } },
    expect("o menu da imagem tem \"Legendar…\"", temLegendar),
    click("menu:Legendar…"),
    demora("abre a imagem da conversa", abriu),
    tecla(c.ImGuiKey_Escape, false, false),
    expect("Esc fecha sem mandar", fechouTudo),
    .{ .click = .{ .dyn = exportar.attTarget("aurora.png") } },
    expect("o visualizador tem \"Legendar\"", visorLegendar),
    .{ .shot = "legenda-visor" },
    click("viewer:Legendar"),
    demora("fecha o visualizador e abre a legenda", abriuDoVisor),
    click("gif-caption-text"),
    tecla(c.ImGuiKey_A, true, false),
    .{ .text = "foto ✨" },
    .{ .wait = 100 },
    demora("a imagem parada fica pronta", temArquivo),
    expect("em PNG, com o tamanho mostrado", pngCerto),
    run(guardarArquivo),
    .{ .shot = "legenda-foto" },
    tecla(c.ImGuiKey_Enter, true, false),
    demora("Ctrl+Enter manda no canal", enviou),
    .{ .wait = 500 },
    .{ .shot = "legenda-enviada" },
};
