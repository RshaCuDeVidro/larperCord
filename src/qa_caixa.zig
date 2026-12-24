//! QA das ajudas da caixa (QA_SUITE=caixa; ui/caixa_ajudas.zig): colar um texto grande, uma
//! tabela e um código com Tab, a conta com Tab, a pergunta do dado sensível, e o `código` com
//! quebras de linha dentro, que ocupava uma linha só e cobria as mensagens de baixo.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const State = @import("ui/state.zig").State;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f } };
}
fn key(k: c_int) Op {
    return .{ .key = .{ .key = k } };
}
const colar: Op = .{ .key = .{ .key = c.ImGuiKey_V, .ctrl = true } };

fn copiar(comptime t: [:0]const u8) Op {
    return .{ .run = struct {
        fn f(_: *App) void {
            _ = c.SDL_SetClipboardText(t.ptr);
        }
    }.f };
}

fn input(app: *App) []const u8 {
    return std.mem.sliceTo(&app.st.input, 0);
}
fn caixaTem(comptime t: []const u8) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            return std.mem.eql(u8, input(app), t);
        }
    }.f;
}
fn vazia(app: *App) bool {
    return input(app).len == 0;
}
fn limpar(app: *App) void {
    @memset(&app.st.input, 0);
    app.st.input_sync = true;
    app.st.focus_input = true;
}

const grande: [20_000:0]u8 = blk: {
    @setEvalBranchQuota(50_000);
    var b: [20_000:0]u8 = undefined;
    for (&b, 0..) |*ch, i| ch.* = if (i % 80 == 79) '\n' else 'a' + i % 26;
    b[20_000] = 0;
    break :blk b;
};
const medio: [3000:0]u8 = blk: {
    @setEvalBranchQuota(10_000);
    var b: [3000:0]u8 = undefined;
    for (&b, 0..) |*ch, i| ch.* = if (i % 60 == 59) '\n' else 'b';
    b[3000] = 0;
    break :blk b;
};
fn copiaGrande(_: *App) void {
    _ = c.SDL_SetClipboardText(&grande);
}
fn copiaMedio(_: *App) void {
    _ = c.SDL_SetClipboardText(&medio);
}
fn umArquivo(app: *App) bool {
    return vazia(app) and app.st.uploads.items.len == 1 and app.st.uploads.items[0].size == grande.len and
        std.mem.endsWith(u8, app.st.uploads.items[0].path, ".txt");
}
fn arquivoMedio(app: *App) bool {
    return vazia(app) and app.st.uploads.items.len == 1 and app.st.uploads.items[0].size == medio.len;
}
fn voltouTexto(app: *App) bool {
    return app.st.uploads.items.len == 0 and std.mem.eql(u8, input(app), &medio);
}
fn semArquivo(app: *App) bool {
    return app.st.uploads.items.len == 0;
}

fn popupE(comptime p: std.meta.Tag(@FieldType(State, "popup"))) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            return app.st.popup == p;
        }
    }.f;
}

fn ultima(app: *App) ?[]const u8 {
    const cs = app.store.channel(app.st.activeChannel() orelse return null) orelse return null;
    if (cs.messages.items.len == 0) return null;
    return cs.messages.items[cs.messages.items.len - 1].msg.content;
}
fn mandouCartao(app: *App) bool {
    return vazia(app) and app.st.popup == .none and std.mem.eql(u8, ultima(app) orelse "", "4111 1111 1111 1111");
}

const codigo = "`Domain Name: exemplo.com\nRegistry: ok\n\nStatus: ativo\nFim`";
fn poeCodigo(app: *App) void {
    @memcpy(app.st.input[0..codigo.len], codigo);
    app.st.input[codigo.len] = 0;
    app.st.input_sync = true;
    app.st.focus_input = true;
}
fn cincoLinhas(app: *App) bool {
    const cs = app.store.channel(app.st.activeChannel() orelse return false) orelse return false;
    const m = &cs.messages.items[cs.messages.items.len - 1];
    if (!std.mem.startsWith(u8, m.msg.content, "`Domain")) return false;
    // Quatro linhas de texto e a em branco: uma mensagem de uma linha não passa de uns 50.
    return m.height >= 100;
}

pub const ops = [_]Op{
    s("caixa: texto grande"),
    click("composer"),
    .{ .run = copiaGrande },
    colar,
    expect("20 mil caracteres colados viram um .txt inteiro na bandeja", umArquivo),
    .{ .shot = "caixa-texto-grande" },
    .{ .hover = .{ .mark = "upload:0" } },
    click("upload-remove:0"),
    expect("tirar da bandeja apaga o temporário", semArquivo),
    click("composer"),
    .{ .run = copiaMedio },
    colar,
    expect("3 mil também: não cabe numa mensagem", arquivoMedio),
    .{ .shot = "caixa-colar-como-texto" },
    click("composer-paste-undo"),
    expect("\"Colar como texto\" tira o arquivo e põe o texto na caixa", voltouTexto),
    .{ .run = limpar },

    s("caixa: tabela e Tab"),
    click("composer"),
    copiar("Nome\tQtd\r\nMaçã\t5\r\nPão\t120\r\n"),
    colar,
    expect("a tabela entra alinhada", caixaTem("```\nNome │ Qtd\n─────┼────\nMaçã │   5\nPão  │ 120\n```")),
    .{ .shot = "caixa-tabela" },
    click("composer-paste-undo"),
    expect("\"Colar sem formatar\" volta ao texto da planilha", caixaTem("Nome\tQtd\nMaçã\t5\nPão\t120\n")),
    .{ .run = limpar },
    click("composer"),
    copiar("if (x)\n\treturn 1;"),
    colar,
    expect("código colado mantém o recuo de Tab", caixaTem("if (x)\n\treturn 1;")),
    .{ .run = limpar },

    s("caixa: conta"),
    click("composer"),
    .{ .text = "fica =350*12" },
    .{ .wait = 150 },
    .{ .shot = "caixa-conta" },
    key(c.ImGuiKey_Tab),
    expect("Tab troca a conta pelo resultado", caixaTem("fica 4200")),
    .{ .text = " ok" },
    expect("e o cursor fica depois dele", caixaTem("fica 4200 ok")),
    .{ .run = limpar },

    s("caixa: dado sensível"),
    click("composer"),
    .{ .text = "4111 1111 1111 1111" },
    key(c.ImGuiKey_Enter),
    expect("um cartão não sai sem perguntar", popupE(.sensivel)),
    expect("e o texto continua na caixa", caixaTem("4111 1111 1111 1111")),
    .{ .shot = "caixa-sensivel" },
    click("sensivel-voltar"),
    expect("\"Voltar e editar\" fecha, com o texto lá", caixaTem("4111 1111 1111 1111")),
    click("composer"),
    key(c.ImGuiKey_Enter),
    expect("mandar de novo pergunta de novo", popupE(.sensivel)),
    click("sensivel-enviar"),
    expect("\"Enviar\" manda", mandouCartao),

    s("caixa: código com quebras de linha"),
    .{ .run = poeCodigo },
    .{ .wait = 150 },
    click("composer"),
    key(c.ImGuiKey_Enter),
    .{ .wait = 400 },
    expect("cada linha do `código` ocupa a sua linha", cincoLinhas),
    .{ .shot = "caixa-codigo-linhas" },
};
