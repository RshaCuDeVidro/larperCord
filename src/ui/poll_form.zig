//! "Criar enquete" (o "+" da caixa de texto): a pergunta, de 1 a 10 respostas, quanto
//! tempo fica aberta e se dá para escolher mais de uma. Conferir e montar a enquete é
//! do core/polls.zig; o corpo que vai para o Discord, do net/envio_json.zig. Só abre
//! onde dá para mandar enquete (Store.canSendPoll: "Enviar enquetes", numa DM sempre).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const polls = @import("../core/polls.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

/// Os textos em bytes: cabe o limite de caracteres do Discord mesmo com 4 bytes cada.
var question: [polls.max_question * 4 + 1]u8 = @splat(0);
var answers: [polls.max_answers][polls.max_answer * 4 + 1]u8 = @splat(@splat(0));
/// Campos de resposta na tela (o Discord começa com dois).
var rows: usize = 2;
var duration: usize = polls.default_duration;
var multi = false;
/// O emoji de cada resposta (`len` 0 = sem) e a resposta com a grade de emojis aberta.
var emojis: [polls.max_answers]types.Reaction = @splat(.{});
var grade: ?usize = null;

/// A grade de emojis de uma resposta: os mais usados para enquete, e "sem emoji".
const comuns = [_][]const u8{ "👍", "👎", "❤️", "😂", "😮", "😢", "🔥", "🎉", "✅", "❌", "⭐", "🍕", "☕", "🎮", "🎵", "📚", "💻", "🐱", "🐶", "🌙", "☀️", "🌧️", "🏆", "💡", "🤔", "😴", "🍔", "🍣", "⚽", "🎬", "✈️", "🏖️" };

/// As escolhas de prazo, na ordem de `polls.durations`.
const Prazo = struct { pt: []const u8, en: []const u8 };
const prazos = [polls.durations.len]Prazo{
    .{ .pt = "1 hora", .en = "1 hour" },
    .{ .pt = "4 horas", .en = "4 hours" },
    .{ .pt = "8 horas", .en = "8 hours" },
    .{ .pt = "24 horas", .en = "24 hours" },
    .{ .pt = "3 dias", .en = "3 days" },
    .{ .pt = "1 semana", .en = "1 week" },
    .{ .pt = "2 semanas", .en = "2 weeks" },
};

/// Abre o formulário vazio para a conversa `channel`.
pub fn open(ctx: *d.Ctx, channel: Id) void {
    @memset(&question, 0);
    for (&answers) |*a| @memset(a, 0);
    rows = 2;
    duration = polls.default_duration;
    multi = false;
    emojis = @splat(.{});
    grade = null;
    ctx.st.popup = .{ .poll_create = .{ .channel = channel } };
}

fn text(buf: []const u8) []const u8 {
    return std.mem.sliceTo(buf, 0);
}

fn problemText(p: polls.Problem) []const u8 {
    return switch (p) {
        .ok => "",
        .no_question => i18n.tr("Escreva a pergunta.", "Write the question."),
        .long_question => i18n.tr("A pergunta passou de 300 caracteres.", "The question is over 300 characters."),
        .no_answers => i18n.tr("Escreva pelo menos uma resposta.", "Write at least one answer."),
        .long_answer => i18n.tr("Uma resposta passou de 55 caracteres.", "An answer is over 55 characters."),
        .too_many => i18n.tr("No máximo 10 respostas.", "10 answers at most."),
    };
}

/// "n/limite" encostado em `right`, vermelho quando passou.
fn counter(ctx: *d.Ctx, dl: *c.ImDrawList, right: f32, y: f32, n: usize, limit: usize) void {
    var b: [24]u8 = undefined;
    const t = std.fmt.bufPrint(&b, "{d}/{d}", .{ n, limit }) catch return;
    const f = ctx.ui.get(.medium);
    d.text(dl, f, 12, right - d.width(f, 12, t), y, if (n > limit) ctx.col(.danger) else ctx.col(.faint), t);
}

fn label(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, t: []const u8) void {
    d.text(dl, ctx.ui.get(.semibold), 12.5, x, y, ctx.col(.muted), t);
}

/// Tira o campo `i` e sobe os de baixo.
fn removeRow(i: usize) void {
    var k = i;
    while (k + 1 < rows) : (k += 1) {
        answers[k] = answers[k + 1];
        emojis[k] = emojis[k + 1];
    }
    @memset(&answers[rows - 1], 0);
    emojis[rows - 1] = .{};
    rows -= 1;
    grade = null;
}

pub fn draw(ctx: *d.Ctx, channel: Id) void {
    const cs = ctx.store.channel(channel) orelse return popup.close(ctx);
    // Perdeu a permissão (ou a conversa mudou de dono) com o formulário aberto.
    if (!ctx.store.canSendPoll(&cs.info)) return popup.close(ctx);
    const r = forum.dialogRect(ctx, 520, 600);
    const dl = popup.beginWindow("##poll-form", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    const fam = ctx.ui;
    icons.poll(dl, r.x + 26, r.y + 27, 0.85, ctx.col(.text).u());
    d.text(dl, fam.get(.bold), 17, r.x + 44, r.y + 16, ctx.col(.text), i18n.tr("Criar enquete", "Create Poll"));
    var sb: [140]u8 = undefined;
    _ = d.textClipped(dl, fam.get(.regular), 13, r.x + 18, r.y + 44, ctx.col(.muted), i18n.fmt(&sb, "Em {s}{s}", "In {s}{s}", .{ @import("comp_chat.zig").sigil(&cs.info), cs.info.name }), r.w - 36);

    // O meio rola quando a janela é baixa (ou com as dez respostas).
    const footer_h: f32 = 62;
    const body: d.Rect = .{ .x = r.x + 1, .y = r.y + 66, .w = r.w - 2, .h = r.bottom() - footer_h - (r.y + 66) };
    const bdl = d.beginRegion(ctx, "##poll-body", body, 0);
    popup.track(bdl);
    ctx.dl = bdl;
    const x = body.x + 17;
    const wd = body.w - 34;
    var y = c.ImGui_GetCursorScreenPos().y + 4;

    label(ctx, bdl, x, y, i18n.tr("PERGUNTA", "QUESTION"));
    counter(ctx, bdl, x + wd, y, polls.chars(text(&question)), polls.max_question);
    y += 20;
    const qr: d.Rect = .{ .x = x, .y = y, .w = wd, .h = 36 };
    qa.mark(qr, "poll-question", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    _ = forum.textInput(ctx, bdl, qr, "##poll-q", i18n.trZ("O que você quer perguntar?", "What do you want to ask?").ptr, &question, 0);
    y += 36 + 16;

    label(ctx, bdl, x, y, i18n.tr("RESPOSTAS", "ANSWERS"));
    y += 20;
    var remove: ?usize = null;
    for (0..rows) |i| {
        const xw: f32 = if (rows > 1) 34 else 0;
        // O emoji da resposta: um botão à esquerda que abre a grade embaixo.
        const er: d.Rect = .{ .x = x, .y = y, .w = 34, .h = 34 };
        const eh = d.hit(ctx, 90 + i, er);
        qa.mark(er, "poll-emoji:{d}", .{i});
        d.rect(bdl, er, if (grade == i) ctx.col(.selected) else if (eh.hovered) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2));
        if (emojis[i].len > 0)
            _ = @import("reactors.zig").drawEmoji(ctx, bdl, &emojis[i], er.x + 7, er.y + er.h / 2, 20, eh.hovered)
        else
            icons.smile(bdl, er.x + er.w / 2, er.y + er.h / 2, (if (eh.hovered) ctx.col(.text) else ctx.col(.faint)).u());
        d.tip(ctx, er, i18n.tr("Emoji da resposta", "Answer emoji"), eh.hovered);
        if (eh.clicked) grade = if (grade == i) null else i;
        const ar: d.Rect = .{ .x = x + 40, .y = y, .w = wd - xw - 44 - 40, .h = 34 };
        qa.mark(ar, "poll-answer:{d}", .{i});
        var idb: [16]u8 = undefined;
        const id = std.fmt.bufPrintSentinel(&idb, "##poll-a{d}", .{i}, 0) catch "##poll-a";
        var hb: [48]u8 = undefined;
        const hint = i18n.fmtZ(&hb, "Resposta {d}", "Answer {d}", .{i + 1});
        _ = forum.textInput(ctx, bdl, ar, id.ptr, hint.ptr, &answers[i], 0);
        counter(ctx, bdl, ar.right() + 40, d.centerY(ar, 12), polls.chars(text(&answers[i])), polls.max_answer);
        if (rows > 1) {
            const xr: d.Rect = .{ .x = x + wd - 28, .y = y + 3, .w = 28, .h = 28 };
            const h = d.hit(ctx, 20 + i, xr);
            qa.mark(xr, "poll-remove:{d}", .{i});
            const ink = if (h.hovered) ctx.col(.danger) else ctx.col(.faint);
            if (h.hovered) d.rect(bdl, xr, ctx.col(.hover), @max(ctx.th.radius - 2, 3));
            d.line(bdl, xr.x + 9, xr.y + 9, xr.x + 19, xr.y + 19, ink, 1.6);
            d.line(bdl, xr.x + 19, xr.y + 9, xr.x + 9, xr.y + 19, ink, 1.6);
            d.tip(ctx, xr, i18n.tr("Tirar resposta", "Remove answer"), h.hovered);
            if (h.clicked) remove = i;
        }
        y += 34 + 8;
        if (grade == i) y = gradeEmojis(ctx, bdl, x, y, wd, i);
    }
    if (remove) |i| removeRow(i);
    if (rows < polls.max_answers) {
        const lbl = i18n.tr("+ Adicionar resposta", "+ Add answer");
        const br: d.Rect = .{ .x = x, .y = y, .w = inbox.buttonWidth(ctx, lbl), .h = 28 };
        qa.mark(br, "poll-add", .{});
        if (inbox.button(ctx, bdl, 40, br, lbl, false)) rows += 1;
        y += 28 + 8;
    }
    y += 8;

    label(ctx, bdl, x, y, i18n.tr("DURAÇÃO", "DURATION"));
    y += 20;
    var cx = x;
    for (prazos, 0..) |pz, i| {
        const t = i18n.tr(pz.pt, pz.en);
        const f = fam.get(.medium);
        const cw = d.width(f, 13, t) + 22;
        if (cx + cw > x + wd) {
            cx = x;
            y += 34;
        }
        const chr: d.Rect = .{ .x = cx, .y = y, .w = cw, .h = 28 };
        const h = d.hit(ctx, 50 + i, chr);
        qa.mark(chr, "poll-duration:{d}", .{polls.durations[i]});
        const on = duration == i;
        if (on) qa.mark(chr, "poll-duration-on:{d}", .{polls.durations[i]});
        d.rect(bdl, chr, if (on) ctx.col(.accent) else if (h.hovered) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.surface), 0.35), chr.h / 2);
        d.text(bdl, f, 13, chr.x + 11, d.centerY(chr, 13), if (on) ctx.col(.accent_text) else ctx.col(.text), t);
        if (h.clicked) duration = i;
        cx += cw + 6;
    }
    y += 28 + 18;

    // Várias respostas: uma caixinha de marcar.
    const mt = i18n.tr("Permitir várias respostas", "Allow multiple answers");
    const mf = fam.get(.medium);
    const mr: d.Rect = .{ .x = x, .y = y, .w = 30 + d.width(mf, 14, mt), .h = 26 };
    const mh = d.hit(ctx, 70, mr);
    qa.mark(mr, "poll-multi", .{});
    if (multi) qa.mark(mr, "poll-multi-on", .{});
    const box: d.Rect = .{ .x = x, .y = y + 4, .w = 18, .h = 18 };
    if (multi) d.rect(bdl, box, ctx.col(.accent), 4) else d.border(bdl, box, if (mh.hovered) ctx.col(.text) else ctx.col(.muted), 4, 1.5);
    if (multi) {
        const ink = ctx.col(.accent_text);
        d.line(bdl, box.x + 4, box.y + 9, box.x + 7.5, box.y + 13, ink, 2);
        d.line(bdl, box.x + 7.5, box.y + 13, box.x + 14, box.y + 5, ink, 2);
    }
    d.text(bdl, mf, 14, x + 28, d.centerY(mr, 14), ctx.col(.text), mt);
    if (mh.clicked) multi = !multi;
    y += 26 + 10;
    d.endRegion(ctx, y, body.x);
    ctx.dl = dl;

    // Embaixo: o que falta, Cancelar e Publicar.
    var texts: [polls.max_answers][]const u8 = undefined;
    for (0..rows) |i| texts[i] = text(&answers[i]);
    const problem = polls.check(text(&question), texts[0..rows]);
    d.line(dl, r.x, r.bottom() - footer_h, r.right(), r.bottom() - footer_h, ctx.col(.border), 1);
    const lbl = i18n.tr("Publicar", "Post");
    const bw = d.width(fam.get(.semibold), 13.5, lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 48, .w = bw, .h = 34 };
    qa.mark(br, "poll-post", .{});
    const post = forum.primary(ctx, dl, fam, 80, br, lbl, problem == .ok);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "poll-cancel", .{});
    if (problem != .ok) _ = d.textClipped(dl, fam.get(.regular), 12.5, r.x + 18, d.centerY(br, 12.5), ctx.col(.faint), problemText(problem), cr.x - r.x - 28);
    if (inbox.button(ctx, dl, 81, cr, cancel, false)) return popup.close(ctx);
    if (post and problem == .ok) {
        const dr = polls.dupeDraftEmojis(std.heap.c_allocator, text(&question), texts[0..rows], emojis[0..rows], polls.durations[duration], multi) catch
            return ctx.st.showToast(ctx.now_ms, true, "sem memória para a enquete", "out of memory for the poll", .{});
        ctx.act(.{ .send_poll = .{ .channel = channel, .draft = dr } });
        popup.close(ctx);
    }
}

/// A grade de emojis embaixo da resposta `i`: um clique escolhe (e fecha); "Sem emoji"
/// tira. Devolve onde o formulário continua.
fn gradeEmojis(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y0: f32, wd: f32, i: usize) f32 {
    const cell: f32 = 34;
    const cols: usize = @max(@as(usize, @intFromFloat(@floor(wd / cell))), 1);
    const linhas = (comuns.len + cols - 1) / cols;
    const area: d.Rect = .{ .x = x, .y = y0, .w = wd, .h = @as(f32, @floatFromInt(linhas)) * cell + 40 };
    d.rect(dl, area, ctx.col(.elevated), @max(ctx.th.radius, 4));
    d.border(dl, area, ctx.col(.border), @max(ctx.th.radius, 4), 1);
    qa.mark(area, "poll-emoji-grid:{d}", .{i});
    for (comuns, 0..) |e, k| {
        const cx = x + 4 + @as(f32, @floatFromInt(k % cols)) * cell;
        const cy = y0 + 4 + @as(f32, @floatFromInt(k / cols)) * cell;
        const r: d.Rect = .{ .x = cx, .y = cy, .w = cell - 2, .h = cell - 2 };
        const h = d.hit(ctx, 0x6400 + k, r);
        qa.mark(r, "poll-emoji-pick:{d}", .{k});
        const sel = std.mem.eql(u8, emojis[i].text(), e);
        if (sel or h.hovered) d.rect(dl, r, if (sel) ctx.col(.selected) else ctx.col(.hover), 6);
        const re = types.Reaction.init(e);
        _ = @import("reactors.zig").drawEmoji(ctx, dl, &re, r.x + 5, r.y + r.h / 2, 22, h.hovered);
        if (h.clicked) {
            emojis[i] = re;
            grade = null;
        }
    }
    const sem = i18n.tr("Sem emoji", "No emoji");
    const br: d.Rect = .{ .x = x + 4, .y = area.bottom() - 34, .w = inbox.buttonWidth(ctx, sem), .h = 28 };
    qa.mark(br, "poll-emoji-none:{d}", .{i});
    if (inbox.button(ctx, dl, 0x6480, br, sem, false)) {
        emojis[i] = .{};
        grade = null;
    }
    return area.bottom() + 8;
}
