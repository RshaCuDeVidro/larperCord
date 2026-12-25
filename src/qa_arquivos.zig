//! QA (QA_SUITE=arquivos): baixar pelo app (fila, andamento, pasta por servidor e por tipo,
//! cancelar), arrastar para fora (o arquivo que sairia; o arraste de verdade é do sistema) e
//! código como imagem (o PNG é aberto e conferido). A Downloads é de mentira.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const E = @import("qa_exportar.zig");
const ui = @import("ui/exportar.zig");
const arrastar = @import("ui/arrastar_fora.zig");
const codigo = @import("ui/codigo_imagem.zig");
const png = @import("core/png_escrita.zig");
const home = E.home;
const expect = E.expect;
const click = E.click;
const pdf = "qa-relatorio-1.pdf";
const alvo = E.attTarget(pdf);

fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}

fn lento(_: *App) void {
    E.Fake.reset(500);
}
fn rapido(_: *App) void {
    E.Fake.reset(0);
}
fn muitoLento(_: *App) void {
    E.Fake.reset(4000);
}
fn duasNaFila(_: *App) bool {
    return ui.busy() and ui.naFila() == 2;
}
fn tresSalvos(app: *App) bool {
    return !ui.busy() and ui.naFila() == 0 and E.savedFile(home ++ "/Baixados/qa-relatorio-1.pdf", .fake)(app) and
        E.savedFile(home ++ "/Baixados/qa-relatorio-2.pdf", .fake)(app) and E.savedFile(home ++ "/Baixados/qa-relatorio-3.pdf", .fake)(app);
}
/// O link do teste já venceu: cada um dos três tem que sair com o novo.
fn linksNovos(_: *App) bool {
    inline for (.{ "1", "2", "3" }) |n| {
        const a = std.heap.c_allocator;
        const b = E.load(a, home ++ "/Baixados/qa-relatorio-" ++ n ++ ".pdf") orelse return false;
        defer a.free(b);
        if (std.mem.indexOf(u8, b, "ex=") == null or std.mem.indexOf(u8, b, "ex=qa") != null) return false;
    }
    return true;
}
fn semNavegador(_: *App) bool {
    return @import("ui/attachments.zig").last_opened_len == 0;
}
fn porServidor(app: *App) void {
    app.st.settings.download_folders = 1;
}
fn porTipo(app: *App) void {
    app.st.settings.download_folders = 2;
}
fn tudoJunto(app: *App) void {
    app.st.settings.download_folders = 0;
}
fn noServidor(app: *App) bool {
    if (ui.busy()) return false;
    const ch = app.store.channel(app.st.activeChannel() orelse 0) orelse return false;
    const g = app.store.guild(ch.info.guild) orelse return false;
    var b: [600]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}/Baixados/larperCord/{s}/" ++ pdf, .{ home, g.name }, 0) catch return false;
    return E.exists(p.ptr);
}
fn paradoSemResto(_: *App) bool {
    return !ui.busy() and ui.naFila() == 0 and !E.exists(home ++ "/Baixados/larperCord/Documentos/qa-relatorio-1 (1).pdf") and
        !E.exists(home ++ "/Baixados/larperCord/Documentos/qa-relatorio-1 (1).pdf.part");
}

// --- Arrastar ----------------------------------------------------------------------------------

fn zera(_: *App) void {
    arrastar.qa_len = 0;
}
fn botao(app: *App) void {
    c.ImGuiIO_AddMouseButtonEvent(app.io, 0, true);
}
fn solta(app: *App) void {
    c.ImGuiIO_AddMouseButtonEvent(app.io, 0, false);
}
fn saiu(comptime nome: []const u8, comptime comeco: []const u8) *const fn (*App) bool {
    return struct {
        fn f(_: *App) bool {
            const p = arrastar.qa_path[0..arrastar.qa_len];
            if (p.len == 0 or !std.mem.endsWith(u8, p, nome)) return false;
            var b: [1100]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&b, "{s}", .{p}, 0) catch return false;
            const a = std.heap.c_allocator;
            const d = E.load(a, z) orelse return false;
            defer a.free(d);
            return std.mem.startsWith(u8, d, comeco);
        }
    }.f;
}
fn naoAbriu(app: *App) bool {
    return app.st.viewer == null and !c.ImGui_IsMouseDown(0);
}
fn nadaSaiu(app: *App) bool {
    return arrastar.qa_len == 0 and !c.ImGui_IsMouseDown(0) and app.st.viewer == null;
}
fn desliga(app: *App) void {
    app.st.settings.drag_out = false;
}
fn liga(app: *App) void {
    app.st.settings.drag_out = true;
}

// --- Código como imagem --------------------------------------------------------------------------

const exemplo =
    \\const std = @import("std");
    \\
    \\/// Soma tudo, sem estourar.
    \\pub fn soma(itens: []const u32) u64 {
    \\    var total: u64 = 0;
    \\    for (itens) |x| total += x; // acentuação também
    \\    return total;
    \\}
;
/// `run` não recebe o contexto do desenho: abre pelo caminho do teste.
fn abre(app: *App) void {
    codigo.abrir(&app.st, exemplo, .zig);
}
fn abreComprido(app: *App) void {
    var b: [40_000]u8 = undefined;
    var w: std.ArrayList(u8) = .initBuffer(&b);
    for (0..400) |i| {
        if (i == 3) for (0..300) |_| w.appendAssumeCapacity('x');
        w.printAssumeCapacity("linha {d} = \"texto\"\n", .{i});
    }
    codigo.abrir(&app.st, w.items, .none);
}
fn aberto(_: *App) bool {
    return codigo.isOpen() and qa.find("code-image-copy") != null;
}
fn fechado(_: *App) bool {
    return !codigo.isOpen();
}
fn anexo(app: *App) ?[]const u8 {
    const u = app.st.uploads.items;
    return if (u.len == 1) u[0].path else null;
}
/// O PNG anexado tem o tamanho certo, letras de várias cores e o fundo nos cantos.
fn imagemBoa(comptime vazado: bool) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            const p = anexo(app) orelse return false;
            var b: [1100]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&b, "{s}", .{p}, 0) catch return false;
            const s = c.SDL_LoadPNG(z.ptr) orelse return false;
            defer c.SDL_DestroySurface(s);
            const t = c.SDL_ConvertSurface(s, c.SDL_PIXELFORMAT_RGBA32) orelse return false;
            defer c.SDL_DestroySurface(t);
            if (t.*.w < 700 or t.*.h < 500) return false;
            const px: [*]const u8 = @ptrCast(t.*.pixels.?);
            const pitch: usize = @intCast(t.*.pitch);
            if ((px[3] == 0) != vazado) return false;
            // Cores bem saturadas de tokens diferentes, dentro da moldura.
            var vistas: std.StaticBitSet(512) = .empty;
            var y: usize = 150;
            while (y < @as(usize, @intCast(t.*.h)) - 110) : (y += 1) {
                var x: usize = 110;
                while (x < @as(usize, @intCast(t.*.w)) - 110) : (x += 1) {
                    const q = px[y * pitch + x * 4 ..][0..4];
                    if (q[3] != 255) return false;
                    vistas.set(@as(usize, q[0] >> 5) << 6 | @as(usize, q[1] >> 5) << 3 | q[2] >> 5);
                }
            }
            return vistas.count() >= 8;
        }
    }.f;
}
fn larga(app: *App) void {
    app.clearUploads();
}
fn salvouCodigo(app: *App) bool {
    return E.savedFile(home ++ "/Baixados/código.png", .png)(app) and qa.find("save-card") != null;
}

pub const ops = [_]Op{
    .{ .section = "baixar pelo app" },
    click("guild:500000"),
    run(E.setup),
    run(vaiMidia),
    .{ .wait = 1500 },
    run(E.inject),
    .{ .wait = 300 },
    run(E.jumpTo(pdf)),
    expect("o arquivo aparece", E.attShown(pdf)),
    run(lento),
    .{ .click = .{ .dyn = alvo } },
    .{ .click = .{ .dyn = E.attTarget("qa-relatorio-2.pdf") } },
    .{ .click = .{ .dyn = E.attTarget("qa-relatorio-3.pdf") } },
    expect("três cliques: um baixa e dois esperam", duasNaFila),
    .{ .shot = "arquivos-fila" },
    .{ .expect = .{ .name = "os três ficam em Downloads, cada um com o seu nome", .check = tresSalvos, .timeout_ms = 6000 } },
    expect("cada um com o link novo, no lugar do vencido", linksNovos),
    expect("e o navegador não abriu", semNavegador),
    run(rapido),
    .{ .click = .{ .dyn = alvo } },
    expect("o mesmo de novo ganha um número, sem apagar o primeiro", E.savedFile(home ++ "/Baixados/qa-relatorio-1 (1).pdf", .fake)),
    run(porServidor),
    .{ .click = .{ .dyn = alvo } },
    expect("por servidor: a pasta tem o nome dele", noServidor),
    run(porTipo),
    .{ .click = .{ .dyn = alvo } },
    expect("por tipo: um PDF vai para Documentos", E.savedFile(home ++ "/Baixados/larperCord/Documentos/qa-relatorio-1.pdf", .fake)),
    run(muitoLento),
    .{ .click = .{ .dyn = alvo } },
    .{ .click = .{ .dyn = alvo } },
    .{ .wait = 200 },
    click("save-card:cancel"),
    expect("cancelar para tudo e não deixa resto", paradoSemResto),
    run(tudoJunto),

    .{ .section = "arrastar para fora" },
    run(rapido),
    run(zera),
    .{ .hover = .{ .dyn = alvo } },
    .{ .wait = 60 },
    run(botao),
    .{ .wait = 60 },
    .{ .hover = .{ .mark = "header-title" } },
    expect("o arquivo é baixado e sai pronto, com o nome dele", saiu(pdf, "QA-FAKE-MEDIA:https://cdn.discordapp.com/")),
    run(solta),
    expect("e o soltar não vale como clique", naoAbriu),
    run(muitoLento),
    run(zera),
    .{ .hover = .{ .dyn = alvo } },
    .{ .wait = 60 },
    run(botao),
    .{ .wait = 60 },
    .{ .hover = .{ .mark = "header-title" } },
    .{ .wait = 250 },
    .{ .shot = "arquivos-preparando" },
    run(solta),
    .{ .wait = 200 },
    expect("soltar antes da hora cancela", nadaSaiu),
    run(E.jumpTo("aurora.png")),
    .{ .wait = 1500 },
    // As imagens de cima chegam e empurram a conversa: pula de novo.
    run(E.jumpTo("aurora.png")),
    expect("a foto aparece", E.attShown("aurora.png")),
    .{ .wait = 400 },
    run(zera),
    .{ .hover = .{ .dyn = E.attTarget("aurora.png") } },
    .{ .wait = 60 },
    run(botao),
    .{ .wait = 60 },
    .{ .hover = .{ .mark = "header-title" } },
    expect("uma imagem sai inteira, em PNG", saiu("aurora.png", "\x89PNG")),
    run(solta),
    expect("sem abrir o visualizador", naoAbriu),
    run(desliga),
    run(zera),
    .{ .hover = .{ .dyn = E.attTarget("aurora.png") } },
    .{ .wait = 60 },
    run(botao),
    .{ .wait = 60 },
    .{ .hover = .{ .mark = "header-title" } },
    .{ .wait = 300 },
    run(solta),
    .{ .wait = 100 },
    expect("desligado, nada sai", nadaSaiu),
    run(liga),

    .{ .section = "código como imagem" },
    run(larga),
    run(abre),
    expect("a janela abre com a prévia", aberto),
    click("code-image-numbers"),
    .{ .wait = 150 },
    .{ .shot = "codigo-imagem" },
    click("code-image-attach"),
    .{ .expect = .{ .name = "anexar: um PNG de verdade, com as cores do código", .check = imagemBoa(false), .timeout_ms = 6000 } },
    expect("e a janela fecha", fechado),
    run(larga),
    run(abre),
    .{ .wait = 100 },
    click("code-image-bg:4"),
    click("code-image-attach"),
    .{ .expect = .{ .name = "sem fundo, o canto é transparente", .check = imagemBoa(true), .timeout_ms = 6000 } },
    run(larga),
    run(abre),
    .{ .wait = 100 },
    click("code-image-bg:1"),
    click("code-image-save"),
    .{ .expect = .{ .name = "salvar grava em Downloads", .check = salvouCodigo, .timeout_ms = 6000 } },
    run(abreComprido),
    expect("um código enorme abre cortado", aberto),
    .{ .wait = 150 },
    .{ .shot = "codigo-imagem-comprido" },
    click("code-image-attach"),
    .{ .expect = .{ .name = "e ainda vira imagem", .check = temAnexo, .timeout_ms = 8000 } },
    run(larga),
    run(E.finish),
};
fn temAnexo(app: *App) bool {
    return anexo(app) != null;
}
fn vaiMidia(app: *App) void {
    @import("ui/attachments.zig").last_opened_len = 0;
    app.handle(.{ .select_channel = @import("net/fake_gateway.zig").media_channel });
}
