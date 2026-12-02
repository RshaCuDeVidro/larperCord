//! "Denunciar mensagem…": a janela que anda pelo menu de denúncia do Discord
//! (core/denuncia.zig). O menu é buscado quando a janela abre; cada tela mostra o título,
//! os textos e o que dá para marcar, as escolhas que levam adiante e o botão dela (seguir,
//! enviar, pronto). Enviada, aparece a tela de sucesso (ou a de falha) do próprio menu, com
//! o porquê do Discord quando ele recusa. Nada sai sem o clique em "Enviar denúncia".
//!
//! O que o menu oferece e que aqui não faria nada (bloquear, silenciar, prévias de outras
//! coisas) não aparece.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const forum = @import("forum.zig");
const inbox = @import("inbox.zig");
const icons = @import("icons.zig");
const att = @import("attachments.zig");
const types = @import("../core/types.zig");
const core = @import("../core/denuncia.zig");
const Id = types.Id;
const ca = std.heap.c_allocator;

const Estado = enum { carregando, falhou, tela, enviando, final };

var estado: Estado = .carregando;
var msg_id: Id = 0;
var req: u32 = 0;
/// O menu e o JSON dele (as fatias apontam para lá).
var arena: ?std.heap.ArenaAllocator = null;
var menu: ?core.Menu = null;
var fluxo: core.Fluxo = .{};
/// A tela de sucesso ou de falha (com o motivo do Discord).
var final_ok = false;
var motivo_buf: [300]u8 = undefined;
var motivo_len: usize = 0;
/// O texto livre da tela de agora (o ImGui escreve aqui; o fluxo copia).
var texto_buf: [4001]u8 = @splat(0);
var texto_tela: u32 = 0;

fn reset() void {
    if (arena) |*a| a.deinit();
    arena = null;
    menu = null;
    fluxo = .{};
    motivo_len = 0;
    @memset(&texto_buf, 0);
    texto_tela = 0;
}

/// Abre a janela para a mensagem `id` (o menu vem da rede).
pub fn open(ctx: *d.Ctx, id: Id) void {
    reset();
    msg_id = id;
    estado = .carregando;
    req +%= 1;
    ctx.popup(.{ .denuncia = .{ .message = id } });
    ctx.act(.{ .denuncia = .{ .menu = req } });
}

/// A resposta da rede (App.drainEvents). Libera `e`.
pub fn deliver(e: core.Event) void {
    switch (e) {
        .menu => |m| {
            if (m.req != req or estado != .carregando) return core.freeEvent(ca, e);
            if (m.status != .ok) {
                core.freeEvent(ca, e);
                estado = .falhou;
                return;
            }
            // O JSON fica com a janela (o menu aponta para ele) até ela fechar.
            var a = std.heap.ArenaAllocator.init(ca);
            const body = a.allocator().dupe(u8, m.body) catch {
                a.deinit();
                core.freeEvent(ca, e);
                estado = .falhou;
                return;
            };
            core.freeEvent(ca, e);
            const parsed = core.parse(a.allocator(), body) catch {
                a.deinit();
                estado = .falhou;
                return;
            };
            arena = a;
            menu = parsed;
            fluxo = core.Fluxo.inicio(&menu.?);
            estado = .tela;
        },
        .enviado => |x| {
            defer core.freeEvent(ca, e);
            if (x.req != req or estado != .enviando) return;
            final_ok = x.status == .ok;
            motivo_len = @min(x.motivo.len, motivo_buf.len);
            @memcpy(motivo_buf[0..motivo_len], x.motivo[0..motivo_len]);
            estado = .final;
            const m = &(menu orelse return);
            // A tela de sucesso (ou de falha) do menu, se ele tem.
            const alvo = if (final_ok) m.success else m.fail;
            if (alvo != 0) _ = fluxo.ir(m, alvo);
        },
    }
}

// --- Desenho ----------------------------------------------------------------------------------

/// Desenha `s` quebrando nas palavras e devolve a altura. Sem `dl`, só mede.
fn wrap(font: *c.ImFont, dl: ?*c.ImDrawList, x: f32, y_in: f32, max_w: f32, fs: f32, col: d.Rgba, s: []const u8) f32 {
    const line_h = fs * 1.45;
    var rest = s;
    var y = y_in;
    while (rest.len > 0) {
        var n = d.fitBytes(font, fs, rest, max_w);
        if (n == 0) n = @min(rest.len, std.unicode.utf8ByteSequenceLength(rest[0]) catch 1);
        var skip: usize = 0;
        if (std.mem.indexOfScalar(u8, rest[0..n], '\n')) |nl| {
            n = nl;
            skip = 1;
        } else if (n < rest.len) if (std.mem.lastIndexOfScalar(u8, rest[0..n], ' ')) |sp| {
            if (sp > 0) n = sp + 1;
        };
        if (dl) |l| d.text(l, font, fs, x, y, col, std.mem.trimEnd(u8, rest[0..n], " \r"));
        rest = rest[n + skip ..];
        y += line_h;
    }
    return y - y_in;
}

fn checkbox(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, on: bool, round: bool) void {
    const box: d.Rect = .{ .x = x, .y = y, .w = 18, .h = 18 };
    const radius: f32 = if (round) 9 else 4;
    d.rect(dl, box, if (on) ctx.col(.accent) else ctx.col(.rail).mix(ctx.col(.surface), 0.25), radius);
    d.border(dl, box, if (on) ctx.col(.accent) else ctx.col(.border), radius, 1);
    if (on and round) d.circle(dl, x + 9, y + 9, 4, ctx.col(.accent_text));
    if (on and !round) {
        d.line(dl, box.x + 4, box.y + 9, box.x + 8, box.y + 13, ctx.col(.accent_text), 2);
        d.line(dl, box.x + 8, box.y + 13, box.x + 14, box.y + 5, ctx.col(.accent_text), 2);
    }
}

fn centered(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, col: d.Rgba, s: []const u8) void {
    const font = ctx.ui.get(.medium);
    const w = @min(d.width(font, 14, s), r.w - 48);
    const h = wrap(font, null, 0, 0, w + 1, 14, col, s);
    _ = wrap(font, dl, r.x + (r.w - w) / 2, r.y + (r.h - h) / 2, w + 1, 14, col, s);
}

/// O que se escolheu até aqui ("Assédio › Ameaça"): o nome de cada filho clicado.
fn caminho(m: *const core.Menu, buf: []u8) []const u8 {
    var n: usize = 0;
    for (1..fluxo.n_passos) |i| {
        const prev = m.tela(fluxo.passos[i - 1]) orelse continue;
        for (prev.filhos) |f| if (f.target == fluxo.passos[i]) {
            const sep = if (n > 0) "  ›  " else "";
            const piece = std.fmt.bufPrint(buf[n..], "{s}{s}", .{ sep, f.name }) catch break;
            n += piece.len;
            break;
        };
    }
    return buf[0..n];
}

fn enviar(ctx: *d.Ctx) void {
    const m = &(menu orelse return);
    const f = ctx.store.findAny(msg_id) orelse return;
    const body = core.corpo(ca, m, &fluxo, .{ .channel = f.cs.info.id, .message = msg_id, .guild = f.cs.info.guild }) catch return;
    estado = .enviando;
    req +%= 1;
    ctx.act(.{ .denuncia = .{ .enviar = .{ .req = req, .body = body } } });
}

/// Vai para a tela `id`; a que se envia sozinha já envia.
fn ir(ctx: *d.Ctx, id: u32) void {
    const m = &(menu orelse return);
    if (!fluxo.ir(m, id)) return;
    if (m.tela(id)) |t| if (t.envia_sozinha) enviar(ctx);
}

pub fn draw(ctx: *d.Ctx, message: Id) void {
    if (message != msg_id) return popup.close(ctx);
    const r = forum.dialogRect(ctx, 540, 600);
    const dl = popup.beginWindow("##report", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "report", .{});
    const fam = ctx.ui;
    d.text(dl, fam.get(.bold), 17, r.x + 18, r.y + 16, ctx.col(.text), i18n.tr("Denunciar mensagem", "Report Message"));
    _ = d.textClipped(dl, fam.get(.regular), 12.5, r.x + 18, r.y + 42, ctx.col(.muted), i18n.tr("Vai para a equipe de segurança do Discord. Quem escreveu não sabe quem denunciou.", "It goes to Discord's Trust & Safety team. The author isn't told who reported it."), r.w - 36);
    const body: d.Rect = .{ .x = r.x + 1, .y = r.y + 68, .w = r.w - 2, .h = r.h - 68 - 64 };
    d.line(dl, r.x + 18, body.y - 0.5, r.right() - 18, body.y - 0.5, ctx.col(.border), 1);

    switch (estado) {
        .carregando => centered(ctx, dl, body, ctx.col(.muted), i18n.tr("buscando o menu de denúncia do Discord…", "loading Discord's report menu…")),
        .falhou => centered(ctx, dl, body, ctx.col(.danger), i18n.tr("Não deu para buscar o menu de denúncia do Discord.", "Couldn't load Discord's report menu.")),
        .tela, .enviando, .final => if (menu) |*m| tela(ctx, body, m),
    }
    rodape(ctx, dl, r);
}

fn tela(ctx: *d.Ctx, body: d.Rect, m: *const core.Menu) void {
    const t = m.tela(fluxo.atual()) orelse return;
    const fam = ctx.ui;
    const dl = d.beginRegion(ctx, "##report-body", body, 0);
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y + 14;
    const x = body.x + 17;
    const w = body.w - 34 - 10;
    const regular = fam.get(.regular);
    const semibold = fam.get(.semibold);
    if (t.header.len > 0) y += wrap(fam.get(.bold), dl, x, y, w, 16, ctx.col(.text), t.header) + 4;
    if (t.subheader.len > 0) y += wrap(regular, dl, x, y, w, 13, ctx.col(.muted), t.subheader) + 4;
    if (t.info.len > 0) {
        const h = wrap(regular, null, 0, 0, w - 24, 12.5, ctx.col(.text), t.info) + 12;
        const box: d.Rect = .{ .x = x, .y = y + 4, .w = w, .h = h };
        d.rect(dl, box, ctx.col(.idle).alpha(0.12), @max(ctx.th.radius, 4));
        d.border(dl, box, ctx.col(.idle).alpha(0.5), @max(ctx.th.radius, 4), 1);
        _ = wrap(regular, dl, x + 12, y + 10, w - 24, 12.5, ctx.col(.text), t.info);
        y += h + 10;
    }
    // Enviada, num menu sem a tela de sucesso: diz aqui mesmo.
    if (estado == .final and final_ok and m.success == 0) y += wrap(semibold, dl, x, y + 4, w, 13.5, ctx.col(.online), i18n.tr("Denúncia enviada ao Discord.", "Report sent to Discord.")) + 10;
    // O motivo do Discord, na tela de falha.
    if (estado == .final and !final_ok) {
        const why = if (motivo_len > 0) motivo_buf[0..motivo_len] else i18n.tr("O Discord não aceitou a denúncia (ou a conexão caiu).", "Discord didn't accept the report (or the connection dropped).");
        y += wrap(semibold, dl, x, y + 4, w, 13.5, ctx.col(.danger), why) + 10;
    }
    y += 6;
    for (t.elementos, 0..) |*e, ei| y = elemento(ctx, dl, m, e, ei, x, y, w);
    // As escolhas que levam adiante.
    if (estado == .tela) for (t.filhos, 0..) |f, i| {
        if (m.tela(f.target) == null) continue;
        const row: d.Rect = .{ .x = x - 6, .y = y, .w = w + 12, .h = 40 };
        const hb = d.hit(ctx, 0x7e20 + i, row);
        qa.mark(row, "report-choice:{d}", .{i});
        d.rect(dl, row, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.35), @max(ctx.th.radius, 4));
        _ = d.textClipped(dl, fam.get(.medium), 14, row.x + 12, d.centerY(row, 14), ctx.col(.text), f.name, row.w - 40);
        icons.chevron(dl, row.right() - 16, row.y + row.h / 2, ctx.col(.muted).u(), 0);
        if (hb.clicked) ir(ctx, f.target);
        y += row.h + 6;
    };
    d.endRegion(ctx, y + 10, body.x);
}

fn elemento(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const core.Menu, e: *const core.Elemento, ei: usize, x: f32, y_in: f32, w: f32) f32 {
    const fam = ctx.ui;
    const regular = fam.get(.regular);
    var y = y_in;
    const editable = estado == .tela;
    switch (e.kind) {
        .message_preview => if (ctx.store.findAny(msg_id)) |f| {
            const gid = f.cs.info.guild;
            const name = ctx.store.nameIn(gid, f.m.msg.author) orelse "?";
            var sb: [240]u8 = undefined;
            const text = d.utf8Prefix(f.m.msg.content, 200);
            const shown = if (text.len > 0) text else i18n.tr("[sem texto]", "[no text]");
            const h = wrap(regular, null, 0, 0, w - 24, 13, ctx.col(.text), shown) + 34;
            const box: d.Rect = .{ .x = x, .y = y, .w = w, .h = h };
            d.rect(dl, box, ctx.col(.rail).mix(ctx.col(.surface), 0.25), @max(ctx.th.radius, 4));
            d.border(dl, box, ctx.col(.border), @max(ctx.th.radius, 4), 1);
            _ = d.textClipped(dl, fam.get(.semibold), 13, x + 12, y + 8, ctx.col(.text), std.fmt.bufPrint(&sb, "@{s}", .{name}) catch name, w - 24);
            _ = wrap(regular, dl, x + 12, y + 28, w - 24, 13, ctx.col(.muted), shown);
            y += h + 12;
        },
        .breadcrumbs => {
            var pb: [400]u8 = undefined;
            const path = caminho(m, &pb);
            if (path.len > 0) y += wrap(fam.get(.semibold), dl, x, y, w, 13, ctx.col(.accent).mix(ctx.col(.text), 0.4), path) + 10;
        },
        .text => {
            if (e.title.len > 0) y += wrap(fam.get(.semibold), dl, x, y, w, 14, ctx.col(.text), e.title) + 2;
            if (e.body.len > 0) y += wrap(regular, dl, x, y, w, 13, ctx.col(.muted), e.body) + 8;
        },
        .checkbox => for (e.opcoes, 0..) |op, k| {
            const dh = if (op.desc.len > 0) wrap(regular, null, 0, 0, w - 30, 12, ctx.col(.muted), op.desc) else 0;
            const row: d.Rect = .{ .x = x, .y = y, .w = w, .h = 26 + dh };
            const hb = d.hit(ctx, 0x7e40 + ei * 32 + k, row);
            qa.mark(row, "report-check:{d}:{d}", .{ ei, k });
            const on = fluxo.marcado(e.name, op.value);
            if (hb.clicked and editable) fluxo.alternar(e.name, op.value);
            checkbox(ctx, dl, x, y + 4, on, false);
            _ = d.textClipped(dl, fam.get(.medium), 13.5, x + 28, y + 4, ctx.col(.text), op.label, w - 30);
            if (dh > 0) _ = wrap(regular, dl, x + 28, y + 24, w - 30, 12, ctx.col(.muted), op.desc);
            y += row.h + 6;
        },
        .dropdown => {
            if (e.title.len > 0) y += wrap(fam.get(.semibold), dl, x, y, w, 13.5, ctx.col(.text), e.title) + 4;
            for (e.opcoes, 0..) |op, k| {
                const row: d.Rect = .{ .x = x, .y = y, .w = w, .h = 26 };
                const hb = d.hit(ctx, 0x7e40 + ei * 32 + k, row);
                qa.mark(row, "report-pick:{d}:{d}", .{ ei, k });
                const on = fluxo.marcado(e.name, op.value);
                if (hb.clicked and editable) fluxo.escolher(e.name, op.value);
                checkbox(ctx, dl, x, y + 4, on, true);
                _ = d.textClipped(dl, fam.get(.medium), 13.5, x + 28, y + 4, ctx.col(.text), op.label, w - 30);
                y += row.h + 4;
            }
            y += 6;
        },
        .free_text => {
            if (e.title.len > 0) y += wrap(fam.get(.semibold), dl, x, y, w, 13.5, ctx.col(.text), e.title) + 2;
            if (e.body.len > 0) y += wrap(regular, dl, x, y, w, 12.5, ctx.col(.muted), e.body) + 2;
            // A tela mudou: o texto começa do que o fluxo guardou (vazio numa tela nova).
            if (texto_tela != fluxo.atual()) {
                texto_tela = fluxo.atual();
                const keep = if (std.mem.eql(u8, fluxo.texto_el, e.name)) fluxo.textoS() else "";
                @memset(&texto_buf, 0);
                @memcpy(texto_buf[0..keep.len], keep);
            }
            const lines: f32 = @floatFromInt(@max(e.linhas, 2));
            const ir_: d.Rect = .{ .x = x, .y = y + 4, .w = w, .h = 16 * lines + 16 };
            d.rect(dl, ir_, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2));
            qa.mark(ir_, "report-text:{d}", .{ei});
            c.ImGui_PushFontFloat(regular, 14);
            c.ImGui_SetCursorScreenPos(d.v(ir_.x + 6, ir_.y + 6));
            const cap = @min(@as(usize, e.limite) + 1, texto_buf.len);
            const flags: c_int = if (editable) c.ImGuiInputTextFlags_WordWrap else c.ImGuiInputTextFlags_WordWrap | c.ImGuiInputTextFlags_ReadOnly;
            if (c.ImGui_InputTextMultilineEx("##report-text", &texto_buf, cap, d.v(ir_.w - 12, ir_.h - 12), flags, null, null))
                fluxo.setTexto(e.name, std.mem.sliceTo(&texto_buf, 0), e.limite);
            c.ImGui_PopFont();
            var cb: [32]u8 = undefined;
            const cnt = std.fmt.bufPrint(&cb, "{d}/{d}", .{ std.unicode.utf8CountCodepoints(std.mem.sliceTo(&texto_buf, 0)) catch 0, e.limite }) catch "";
            const cw = d.width(regular, 11.5, cnt);
            d.text(dl, regular, 11.5, ir_.right() - cw, ir_.bottom() + 3, ctx.col(.faint), cnt);
            y += ir_.h + 24;
        },
        .external_link => {
            const label = if (e.title.len > 0) e.title else e.url;
            const lw = @min(d.width(fam.get(.semibold), 13.5, label) + 30, w);
            const row: d.Rect = .{ .x = x, .y = y, .w = lw, .h = 30 };
            const hb = d.hit(ctx, 0x7e40 + ei * 32 + 31, row);
            qa.mark(row, "report-link:{d}", .{ei});
            d.rect(dl, row, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.35), 15);
            _ = d.textClipped(dl, fam.get(.semibold), 13.5, row.x + 14, d.centerY(row, 13.5), ctx.col(.accent).mix(ctx.col(.text), 0.2), label, lw - 28);
            d.tip(ctx, row, e.url, hb.hovered);
            if (hb.clicked) att.openUrl(e.url);
            y += row.h + 4;
            if (e.body.len > 0) y += wrap(regular, dl, x, y, w, 12, ctx.col(.muted), e.body) + 6;
        },
        .success, .fail, .outro => {},
    }
    return y;
}

fn rodape(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const fam = ctx.ui;
    const t: ?*const core.Tela = if (menu) |*m| m.tela(fluxo.atual()) else null;
    // O botão principal: o da tela (seguir, enviar, pronto), ou "Fechar".
    var ok_lbl: []const u8 = i18n.tr("Fechar", "Close");
    var ok_on = true;
    var acao: enum { fechar, seguir, enviar, nada } = .fechar;
    switch (estado) {
        .carregando => {
            ok_lbl = i18n.tr("Carregando…", "Loading…");
            ok_on = false;
            acao = .nada;
        },
        .falhou, .final => {},
        .enviando => {
            ok_lbl = i18n.tr("Enviando…", "Sending…");
            ok_on = false;
            acao = .nada;
        },
        .tela => if (t) |tt| if (tt.botao) |b| switch (b) {
            .next => {
                ok_lbl = i18n.tr("Seguir", "Next");
                ok_on = fluxo.podeSeguir(tt) and menu.?.tela(tt.botao_alvo) != null;
                acao = .seguir;
            },
            .submit => {
                ok_lbl = i18n.tr("Enviar denúncia", "Submit Report");
                ok_on = fluxo.podeSeguir(tt);
                acao = .enviar;
            },
            .done, .cancel => {},
        } else {
            // Sem botão: escolha uma das opções acima.
            ok_lbl = i18n.tr("Escolha uma opção", "Pick an option");
            ok_on = false;
            acao = .nada;
        },
    }
    const bw = d.width(fam.get(.semibold), 13.5, ok_lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 50, .w = bw, .h = 34 };
    qa.mark(br, "report-ok", .{});
    const go = forum.primary(ctx, dl, fam, 0x7e00, br, ok_lbl, ok_on) and ok_on;
    var left = br.x - 10;
    // Cancelar (menos na tela final, onde o principal já fecha).
    if (estado != .final and estado != .falhou) {
        const lbl = i18n.tr("Cancelar", "Cancel");
        const cw = inbox.buttonWidth(ctx, lbl);
        const cr: d.Rect = .{ .x = left - cw, .y = br.y + 3, .w = cw, .h = 28 };
        qa.mark(cr, "report-cancel", .{});
        if (inbox.button(ctx, dl, 0x7e01, cr, lbl, false)) return popup.close(ctx);
        left = cr.x - 10;
    }
    if (estado == .falhou) {
        const lbl = i18n.tr("Tentar de novo", "Try again");
        const cw = inbox.buttonWidth(ctx, lbl);
        const cr: d.Rect = .{ .x = left - cw, .y = br.y + 3, .w = cw, .h = 28 };
        qa.mark(cr, "report-retry", .{});
        if (inbox.button(ctx, dl, 0x7e03, cr, lbl, false)) return open(ctx, msg_id);
    }
    // Voltar uma tela.
    if (estado == .tela and fluxo.n_passos > 1) {
        const lbl = i18n.tr("Voltar", "Back");
        const cw = inbox.buttonWidth(ctx, lbl);
        const cr: d.Rect = .{ .x = r.x + 18, .y = br.y + 3, .w = cw, .h = 28 };
        qa.mark(cr, "report-back", .{});
        if (inbox.button(ctx, dl, 0x7e02, cr, lbl, false)) {
            if (menu) |*m| _ = fluxo.voltar(m);
            texto_tela = 0;
        }
    }
    if (!go) return;
    switch (acao) {
        .fechar => popup.close(ctx),
        .seguir => if (t) |tt| ir(ctx, tt.botao_alvo),
        .enviar => enviar(ctx),
        .nada => {},
    }
}
