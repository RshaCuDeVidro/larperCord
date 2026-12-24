//! As ajudas da caixa de mensagem:
//!   - colar um texto que não cabe numa mensagem: vira um arquivo .txt na bandeja, com
//!     "Colar como texto" para voltar atrás (antes, passando dos 16 KB da caixa, o ImGui
//!     cortava o resto sem avisar);
//!   - colar uma tabela do Excel: vira um bloco alinhado (core/tabela_texto.zig);
//!   - colar qualquer texto com Tab: o ImGui jogava os Tabs fora, e código perdia o recuo;
//!   - "=350*12" e Tab: o resultado (core/calculo.zig);
//!   - mandar um cartão, CPF, chave ou token: pergunta antes (core/sensivel.zig).
//! O Ctrl+V e o Tab são pegos antes do ImGui (`takeSdlKey`), e o texto entra pelo callback da
//! caixa (`noCallback`), que é o único jeito de mexer nela com o foco dentro.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const popup = @import("popup.zig");
const entrada = @import("entrada.zig");
const State = @import("state.zig").State;
const calculo = @import("../core/calculo.zig");
const sensivel = @import("../core/sensivel.zig");
const tabela = @import("../core/tabela_texto.zig");
const dividir = @import("../core/dividir.zig");

const alloc = std.heap.c_allocator;

/// Maior que isto não vira nem arquivo (o limite de envio de quem não tem Nitro).
const max_colar = 10 * 1024 * 1024;

// O que a caixa contou no último quadro (as teclas chegam antes de ela desenhar).
var ativa = false;
var editando = false;
var limite: usize = 2000;
var quer_arquivo = false;
var quer_tabela = false;
var cap: usize = 0;

/// O texto a pôr no lugar da seleção, no próximo callback.
var inserir: ?[]u8 = null;
/// Um texto grande esperando virar arquivo.
var virar_arquivo: ?[]u8 = null;

/// O que o último colar trocou, para desfazer pelo botão em cima da caixa.
const Troca = enum { arquivo, tabela };
var troca: ?struct { que: Troca, original: []u8, feito: []u8, canal: u64 } = null;

// A conta antes do cursor.
var res_buf: [64]u8 = undefined;
var res_len: usize = 0;
var conta_ini: usize = 0;
var conta_fim: usize = 0;
var aceitar = false;

fn soltar(s: *?[]u8) void {
    if (s.*) |x| alloc.free(x);
    s.* = null;
}

fn soltarTroca() void {
    if (troca) |t| {
        alloc.free(t.original);
        alloc.free(t.feito);
    }
    troca = null;
}

/// Uma vez por quadro, pela caixa: o que as teclas do próximo quadro precisam saber.
pub fn quadro(ctx: *d.Ctx, na_caixa: bool, ch: u64) void {
    canal_da_caixa = ch;
    agora_ms = ctx.now_ms;
    const s = &ctx.st.settings;
    ativa = na_caixa and ctx.st.popup == .none;
    editando = ctx.st.editing != 0;
    limite = dividir.limitFor(ctx.store.premium_type);
    quer_arquivo = s.paste_to_file;
    quer_tabela = s.paste_table;
    cap = ctx.st.input.len;
    if (!na_caixa) res_len = 0;
    if (virar_arquivo) |t| {
        virar_arquivo = null;
        ctx.act(.{ .paste_text_file = t });
    }
    if (troca) |t| {
        // Mandou, apagou, trocou de conversa: não há mais o que desfazer.
        const some = t.canal != ch or switch (t.que) {
            .arquivo => anexo(ctx.st, t.feito) == null,
            .tabela => std.mem.indexOf(u8, std.mem.sliceTo(&ctx.st.input, 0), t.feito) == null and inserir == null,
        };
        if (some) soltarTroca();
    }
}

fn anexo(st: *const State, path: []const u8) ?usize {
    for (st.uploads.items, 0..) |u, i| if (std.mem.eql(u8, u.path, path)) return i;
    return null;
}

/// O app pôs o texto num arquivo (`app.pasteTextFile`) e ele entrou na bandeja.
pub fn virouArquivo(texto: []u8, path: []const u8, ch: u64) void {
    soltarTroca();
    const p = alloc.dupe(u8, path) catch return alloc.free(texto);
    troca = .{ .que = .arquivo, .original = texto, .feito = p, .canal = ch };
}

// --- As teclas, antes do ImGui ---------------------------------------------------------------

pub fn takeSdlKey(key: u32, mod: u32) bool {
    if (!ativa) return false;
    const ctrl = mod & c.SDL_KMOD_CTRL != 0;
    const shift = mod & c.SDL_KMOD_SHIFT != 0;
    if (mod & (c.SDL_KMOD_ALT | c.SDL_KMOD_GUI) != 0) return false;
    if (key == c.SDLK_TAB and !ctrl and !shift) return pegarTab();
    if ((key == c.SDLK_V and ctrl and !shift) or (key == c.SDLK_INSERT and shift and !ctrl)) return colar();
    return false;
}

/// O mesmo para o robô de QA, que manda as teclas direto ao ImGui.
pub fn takeImGuiKey(key: c_int, shift: bool, ctrl: bool) bool {
    if (!ativa) return false;
    if (key == c.ImGuiKey_Tab and !ctrl and !shift) return pegarTab();
    if (key == c.ImGuiKey_V and ctrl and !shift) return colar();
    return false;
}

fn pegarTab() bool {
    if (res_len == 0) return false;
    aceitar = true;
    return true;
}

fn colar() bool {
    if (!c.SDL_HasClipboardText()) return false;
    const z = c.SDL_GetClipboardText() orelse return false;
    defer c.SDL_free(z);
    return colarTexto(std.mem.span(z));
}

/// Fica com o texto? false: é um colar comum, do ImGui.
fn colarTexto(bruto: []const u8) bool {
    if (bruto.len == 0 or bruto.len > max_colar or !std.unicode.utf8ValidateSlice(bruto)) return false;
    const grande = bruto.len >= limite and (bruto.len + 1 >= cap or dividir.countChars(bruto) > limite);
    if (grande and quer_arquivo and !editando) {
        const t = alloc.dupe(u8, bruto) catch return false;
        soltar(&virar_arquivo);
        virar_arquivo = t;
        return true;
    }
    if (std.mem.indexOfScalar(u8, bruto, '\t') == null) return false;
    // O Windows separa as linhas com \r\n, e a caixa só conhece \n.
    const t = alloc.alloc(u8, bruto.len) catch return false;
    const n = std.mem.replace(u8, bruto, "\r\n", "\n", t);
    const limpo = t[0 .. bruto.len - n];
    defer alloc.free(t);
    if (quer_tabela) if (tabela.formatar(alloc, limpo) catch null) |f| {
        if (dividir.countChars(f) <= limite) {
            soltarTroca();
            const orig = alloc.dupe(u8, limpo) catch return alloc_falhou(f);
            const copia = alloc.dupe(u8, f) catch {
                alloc.free(orig);
                return alloc_falhou(f);
            };
            soltar(&inserir);
            inserir = f;
            troca = .{ .que = .tabela, .original = orig, .feito = copia, .canal = canal_da_caixa };
            return true;
        }
        alloc.free(f);
    };
    const copia = alloc.dupe(u8, limpo) catch return false;
    soltar(&inserir);
    inserir = copia;
    return true;
}

fn alloc_falhou(f: []u8) bool {
    alloc.free(f);
    return false;
}

/// A conversa da caixa, no último quadro.
var canal_da_caixa: u64 = 0;

// --- Dentro da caixa ---------------------------------------------------------------------------

/// No callback da caixa, com ela ativa.
pub fn noCallback(data: [*c]c.ImGuiInputTextCallbackData, st: *State) void {
    if (aceitar) {
        aceitar = false;
        if (res_len > 0 and conta_fim <= @as(usize, @intCast(data.*.BufTextLen))) {
            res_buf[res_len] = 0;
            c.ImGuiInputTextCallbackData_DeleteChars(data, @intCast(conta_ini), @intCast(conta_fim - conta_ini));
            c.ImGuiInputTextCallbackData_InsertChars(data, @intCast(conta_ini), res_buf[0..res_len :0], null);
            cursorEm(data, conta_ini + res_len);
        }
    }
    if (inserir) |t| {
        inserir = null;
        defer alloc.free(t);
        const a = @min(data.*.SelectionStart, data.*.SelectionEnd);
        const b = @max(data.*.SelectionStart, data.*.SelectionEnd);
        const tem: usize = @intCast(data.*.BufTextLen - (b - a));
        // (O ImGui não corta: o que não cabe não entra, sem avisar.)
        if (tem + t.len + 1 >= @as(usize, @intCast(data.*.BufSize))) {
            st.showToast(agora_ms, true, "não cabe na caixa", "it doesn't fit in the box", .{});
        } else {
            if (b > a) c.ImGuiInputTextCallbackData_DeleteChars(data, a, b - a);
            const at = if (b > a) a else data.*.CursorPos;
            c.ImGuiInputTextCallbackData_InsertChars(data, at, t.ptr, t.ptr + t.len);
            cursorEm(data, @as(usize, @intCast(at)) + t.len);
        }
    }
    // A conta que termina no cursor.
    res_len = 0;
    if (!st.settings.calc_tab or data.*.SelectionStart != data.*.SelectionEnd) return;
    const cur: usize = @intCast(@max(data.*.CursorPos, 0));
    const texto = data.*.Buf[0..@intCast(data.*.BufTextLen)];
    if (cur > texto.len or (cur < texto.len and texto[cur] != ' ' and texto[cur] != '\n')) return;
    const e = calculo.noFim(texto[0..cur]) orelse return;
    const r = calculo.resolver(res_buf[0 .. res_buf.len - 1], e, !i18n.en() and !i18n.is("ja")) orelse return;
    res_len = r.len;
    conta_ini = cur - e.len;
    conta_fim = cur;
}

fn cursorEm(data: [*c]c.ImGuiInputTextCallbackData, at: usize) void {
    data.*.CursorPos = @intCast(at);
    data.*.SelectionStart = @intCast(at);
    data.*.SelectionEnd = @intCast(at);
}

var agora_ms: i64 = 0;

// --- A linha em cima da caixa ------------------------------------------------------------------

pub fn temLinha() bool {
    return res_len > 0 or troca != null;
}

/// Na linha do "digitando", à direita (até `right`). Devolve o que sobrou para quem vem à
/// esquerda (o contador).
pub fn linha(ctx: *d.Ctx, fam: *d.Family, right: f32, y: f32) f32 {
    var x = right;
    var b: [160]u8 = undefined;
    if (res_len > 0) {
        const t = std.fmt.bufPrint(&b, "= {s}   Tab", .{res_buf[0..res_len]}) catch "";
        if (botao(ctx, fam, &x, y, 0x0B21, "composer-calc", t, i18n.tr("Tab troca a conta pelo resultado", "Tab replaces the math with the result"))) {
            aceitar = true;
            ctx.st.focus_input = true;
        }
    }
    if (troca) |t| {
        const cabe = t.original.len + 1 < cap;
        if (t.que == .tabela or cabe) {
            const rot = if (t.que == .tabela) i18n.tr("Colar sem formatar", "Paste unformatted") else i18n.tr("Colar como texto", "Paste as text");
            const dica = if (t.que == .tabela) i18n.tr("A tabela virou um bloco alinhado", "The table became an aligned block") else i18n.tr("O texto passava do limite de uma mensagem e virou arquivo", "The text was over a message's limit and became a file");
            if (botao(ctx, fam, &x, y, 0x0B22, "composer-paste-undo", rot, dica)) desfazer(ctx);
        }
    }
    return x;
}

fn botao(ctx: *d.Ctx, fam: *d.Family, x: *f32, y: f32, id: usize, comptime marca: []const u8, rot: []const u8, dica: []const u8) bool {
    const f = fam.get(.semibold);
    const w = d.width(f, 12, rot) + 18;
    const r: d.Rect = .{ .x = x.* - w, .y = y - 1, .w = w, .h = 20 };
    const h = d.hit(ctx, id, r);
    qa.mark(r, marca, .{});
    d.rect(ctx.dl, r, ctx.col(.accent).alpha(if (h.hovered) 0.3 else 0.18), 10);
    d.text(ctx.dl, f, 12, r.x + 9, d.centerY(r, 12), ctx.col(.text), rot);
    d.tip(ctx, r, dica, h.hovered);
    x.* = r.x - 8;
    return h.clicked;
}

fn desfazer(ctx: *d.Ctx) void {
    const t = troca orelse return;
    const st = ctx.st;
    switch (t.que) {
        .arquivo => {
            if (anexo(st, t.feito)) |i| ctx.act(.{ .remove_upload = i });
            soltar(&inserir);
            inserir = alloc.dupe(u8, t.original) catch null;
        },
        .tabela => {
            const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
            const at = std.mem.indexOf(u8, st.input[0..len], t.feito) orelse return soltarTroca();
            // O bloco sai daqui e o texto de antes entra no lugar dele. (Ele é sempre menor.)
            const resto = len - at - t.feito.len;
            if (at + t.original.len + resto + 1 > st.input.len) return;
            std.mem.copyForwards(u8, st.input[at + t.original.len ..][0..resto], st.input[at + t.feito.len ..][0..resto]);
            @memcpy(st.input[at..][0..t.original.len], t.original);
            @memset(st.input[at + t.original.len + resto ..], 0);
            st.input_sync = true;
        },
    }
    st.focus_input = true;
    soltarTroca();
}

// --- Dado sensível ----------------------------------------------------------------------------

var visto: u64 = 0;
var enviar_ja = false;
var serial: u32 = 0;
var tipo: sensivel.Tipo = .token;
var mostra: [32]u8 = undefined;
var mostra_len: usize = 0;
var nao_avisar = false;

/// Antes de mandar: true = achou alguma coisa e abriu a pergunta (o texto fica na caixa).
pub fn segurar(ctx: *d.Ctx, texto: []const u8) bool {
    if (!ctx.st.settings.sensitive_warning) return false;
    const h = std.hash.Wyhash.hash(0, texto);
    if (h == visto) {
        visto = 0;
        return false;
    }
    const a = sensivel.achar(texto) orelse return false;
    tipo = a.tipo;
    const m = if (a.tipo == .chave_privada) "PRIVATE KEY" else sensivel.disfarcar(&mostra, texto[a.ini..a.fim]);
    if (m.ptr != &mostra) @memcpy(mostra[0..m.len], m);
    mostra_len = m.len;
    visto = h;
    nao_avisar = false;
    serial +%= 1;
    ctx.st.popup = .sensivel;
    return true;
}

/// A pessoa confirmou: a caixa manda o texto que segurou.
pub fn tomarEnvio() bool {
    const e = enviar_ja;
    enviar_ja = false;
    return e;
}

pub fn chave() u64 {
    return serial;
}

pub fn drawPergunta(ctx: *d.Ctx) void {
    const fam = ctx.ui;
    const r = forum.dialogRect(ctx, 440, 236);
    const dl = popup.beginWindow("##sensivel", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sensivel", .{});
    const x = r.x + 18;
    const w = r.w - 36;
    var y = r.y + 16;
    d.text(dl, fam.get(.bold), 17, x, y, ctx.col(.text), i18n.tr("Enviar mesmo assim?", "Send anyway?"));
    y += 32;
    const que = switch (tipo) {
        .cartao => i18n.tr("um número de cartão", "a card number"),
        .cpf => i18n.tr("um CPF", "a CPF (Brazilian ID number)"),
        .cnpj => i18n.tr("um CNPJ", "a CNPJ (Brazilian company number)"),
        .chave_privada => i18n.tr("uma chave privada", "a private key"),
        .token => i18n.tr("um token ou chave de acesso", "an access token or key"),
    };
    var tb: [256]u8 = undefined;
    y += inbox.wrapText(dl, fam.get(.regular), 13.5, x, y, w, i18n.fmt(&tb, "A mensagem parece ter {s}. Quem está na conversa vai poder ver e copiar.", "The message seems to contain {s}. Everyone in this chat will be able to see and copy it.", .{que}), 3, ctx.col(.muted)) + 10;
    const box: d.Rect = .{ .x = x, .y = y, .w = w, .h = 32 };
    d.rect(dl, box, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 4));
    _ = d.textClipped(dl, fam.get(.semibold), 14, box.x + 10, d.centerY(box, 14), ctx.col(.text), mostra[0..mostra_len], box.w - 20);
    y = box.bottom() + 10;
    const cb: d.Rect = .{ .x = x, .y = y, .w = w, .h = 26 };
    qa.mark(cb, "sensivel-nao-avisar", .{});
    if (d.hit(ctx, 0x73A0, cb).clicked) nao_avisar = !nao_avisar;
    entrada.checkbox(ctx, dl, cb.x, cb.y + 4, nao_avisar);
    d.text(dl, fam.get(.regular), 13, cb.x + 26, d.centerY(cb, 13), ctx.col(.muted), i18n.tr("Não avisar mais", "Don't warn me again"));

    const vai = i18n.tr("Enviar", "Send");
    const gw = d.width(fam.get(.semibold), 13.5, vai) + 36;
    const gr: d.Rect = .{ .x = r.right() - 18 - gw, .y = r.bottom() - 50, .w = gw, .h = 34 };
    qa.mark(gr, "sensivel-enviar", .{});
    const enviar = forum.primary(ctx, dl, fam, 0x73A1, gr, vai, true);
    const volta = i18n.tr("Voltar e editar", "Go back and edit");
    const cw = inbox.buttonWidth(ctx, volta);
    const cr: d.Rect = .{ .x = gr.x - cw - 10, .y = gr.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "sensivel-voltar", .{});
    if (inbox.button(ctx, dl, 0x73A2, cr, volta, false)) {
        visto = 0;
        ctx.st.focus_input = true;
        return popup.close(ctx);
    }
    if (!enviar) return;
    if (nao_avisar) {
        ctx.st.settings.sensitive_warning = false;
        ctx.act(.save_settings);
    }
    enviar_ja = true;
    popup.close(ctx);
}

/// Ao fechar o app.
pub fn shutdown() void {
    soltar(&inserir);
    soltar(&virar_arquivo);
    soltarTroca();
}
