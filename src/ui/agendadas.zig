//! Mensagens agendadas (core/agendadas.zig) na tela: a linha "Enviar depois…" no menu de
//! opções da caixa, a janelinha de agendar (as escolhas prontas, outro horário, a hora
//! escrita e, editando, o texto), a faixa em cima da caixa do canal ("2 mensagens
//! agendadas"), a aba Agendadas do painel das salvas, o aviso no canto quando uma precisa
//! da pessoa (atrasou com o app fechado, ou o Discord recusou) e o arquivo
//! (~/.config/larpercord/agendadas-<conta>.json, com permissão 600, como o das salvas; a
//! pasta das configurações, não o cache: "Apagar cache" não leva).
//!
//! Tudo diz a verdade: o Discord não agenda mensagens de usuário, quem manda é o
//! larperCord, aberto e conectado na hora.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const anim = @import("anim.zig");
const mascote = @import("mascote.zig");
const horario = @import("horario.zig");
const lembretes = @import("lembretes.zig");
const core = @import("../core/agendadas.zig");
const cal = @import("../core/lembretes.zig");
const Store = @import("../core/store.zig").Store;
const Id = @import("../core/types.zig").Id;
const fsutil = @import("../platform/fsutil.zig");

const zone = lembretes.zone;

// --- Arquivo --------------------------------------------------------------------------

fn path(buf: []u8, owner: Id) ?[:0]const u8 {
    // O QA nunca mexe na configuração de verdade.
    if (qa.on()) return std.fmt.bufPrintSentinel(buf, "qa-out/agendadas-{d}.json", .{owner}, 0) catch null;
    var nbuf: [48]u8 = undefined;
    return fsutil.configPath(buf, std.fmt.bufPrint(&nbuf, "agendadas-{d}.json", .{owner}) catch return null);
}

/// Troca para a lista da conta que entrou. `read_file` false: começa vazia (QA e prints).
pub fn load(l: *core.Lista, gpa: std.mem.Allocator, owner: Id, read_file: bool) void {
    if (l.owner == owner) return;
    l.clear(gpa);
    l.owner = owner;
    if (!read_file) return;
    var buf: [512]u8 = undefined;
    const p = path(&buf, owner) orelse return;
    var size: usize = 0;
    const data = c.SDL_LoadFile(p.ptr, &size) orelse return;
    defer c.SDL_free(data);
    l.read(gpa, @as([*]const u8, @ptrCast(data))[0..size]) catch |err| {
        std.log.warn("agendadas: não consegui ler {s} ({t})", .{ p, err });
        fsutil.keepBroken(p);
    };
}

/// Grava a lista (num temporário com permissão 600 e depois troca: uma queda no meio não
/// estraga o que já estava salvo). Sem nenhuma, o arquivo vazio fica (`[]`).
pub fn persist(l: *const core.Lista, gpa: std.mem.Allocator) void {
    if (l.owner == 0) return;
    var buf: [512]u8 = undefined;
    const p = path(&buf, l.owner) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    l.write(gpa, &out) catch return;
    if (!fsutil.writePrivate(p, out.items)) std.log.warn("agendadas: não consegui gravar {s}", .{p});
}

// --- Textos -------------------------------------------------------------------------------

/// O idioma escreve o dia antes do mês ("25/12")? O mesmo jeito que a hora dos lembretes
/// mostra a data, para a hora escrita valer como a que aparece.
fn diaPrimeiro() bool {
    var b: [48]u8 = undefined;
    const t = i18n.fmt(&b, "{d:0>2}/{d:0>2} {s}", "{1d:0>2}/{0d:0>2} {2s}", .{ 31, 12, "" });
    return std.mem.startsWith(u8, t, "31");
}

fn conectado(ctx: *const d.Ctx) bool {
    return ctx.store.ready and ctx.store.connection == .ready;
}

/// O texto para mostrar: as menções (<@id>, <@!id>, <@&id>, <#id>) com o nome, o emoji do
/// servidor como :nome:, as quebras de linha como espaço.
pub fn previewText(buf: []u8, store: *const Store, guild: Id, text: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    var tmp: [120]u8 = undefined;
    while (i < text.len) {
        if (text[i] == '<') if (marca(&tmp, store, guild, text[i..])) |m| {
            if (n + m.texto.len > buf.len) break;
            @memcpy(buf[n..][0..m.texto.len], m.texto);
            n += m.texto.len;
            i += m.len;
            continue;
        };
        const ch = text[i];
        if (ch == '\n' or ch == '\r' or ch == '\t' or ch == ' ') {
            i += 1;
            if (n > 0 and buf[n - 1] != ' ' and n < buf.len) {
                buf[n] = ' ';
                n += 1;
            }
            continue;
        }
        // Um caractere inteiro, ou nada (nunca pela metade).
        const k: usize = std.unicode.utf8ByteSequenceLength(ch) catch 1;
        const len = @min(k, text.len - i);
        if (n + len > buf.len) break;
        @memcpy(buf[n..][0..len], text[i..][0..len]);
        n += len;
        i += len;
    }
    return std.mem.trim(u8, buf[0..n], " ");
}

const Marca = struct { texto: []const u8, len: usize };

/// `<@123>` e companhia no começo de `s`: o nome e quantos bytes ela ocupa.
fn marca(tmp: []u8, store: *const Store, guild: Id, s: []const u8) ?Marca {
    const fim = std.mem.indexOfScalar(u8, s, '>') orelse return null;
    if (fim > 80) return null;
    const dentro = s[1..fim];
    // Emoji do servidor: <:nome:id> ou <a:nome:id>.
    if (dentro.len > 2 and (dentro[0] == ':' or (dentro[0] == 'a' and dentro[1] == ':'))) {
        const resto = if (dentro[0] == ':') dentro[1..] else dentro[2..];
        const dois = std.mem.indexOfScalar(u8, resto, ':') orelse return null;
        return .{ .texto = std.fmt.bufPrint(tmp, ":{s}:", .{resto[0..dois]}) catch return null, .len = fim + 1 };
    }
    const tipo: u8 = if (std.mem.startsWith(u8, dentro, "@&")) '&' else if (std.mem.startsWith(u8, dentro, "@!")) '!' else if (std.mem.startsWith(u8, dentro, "@")) '@' else if (std.mem.startsWith(u8, dentro, "#")) '#' else return null;
    const digitos = switch (tipo) {
        '&', '!' => dentro[2..],
        else => dentro[1..],
    };
    const id = std.fmt.parseInt(Id, digitos, 10) catch return null;
    const t = switch (tipo) {
        '#' => std.fmt.bufPrint(tmp, "#{s}", .{if (store.channel(id)) |cs| cs.info.name else "?"}) catch return null,
        '&' => std.fmt.bufPrint(tmp, "@{s}", .{if (store.roles.get(id)) |r| r.name else "?"}) catch return null,
        else => std.fmt.bufPrint(tmp, "@{s}", .{store.nameIn(guild, id) orelse "?"}) catch return null,
    };
    return .{ .texto = t, .len = fim + 1 };
}

/// "#geral · Zig Brasil" ou "@ana": do canal carregado, ou o que ficou guardado.
fn destino(buf: []u8, ctx: *const d.Ctx, it: *const core.Item) []const u8 {
    if (ctx.store.channel(it.channel) != null) return inbox.channelLabel(buf, ctx, it.channel);
    if (it.guild == 0) return std.fmt.bufPrint(buf, "@{s}", .{it.channel_name}) catch it.channel_name;
    return std.fmt.bufPrint(buf, "#{s}  ·  {s}", .{ it.channel_name, it.guild_name }) catch it.channel_name;
}

/// Por que não saiu (a recusa) ou por que está esperando a pessoa (atrasou).
fn motivo(buf: []u8, it: *const core.Item, now: i64) []const u8 {
    if (it.estado == .atrasada) {
        if (it.tentou) return i18n.tr("Estava saindo quando o app fechou (ou a confirmação não chegou): pode já estar no canal. Confira antes de enviar de novo.", "It was being sent when the app closed (or the confirmation never came): it may already be in the channel. Check before sending it again.");
        var wb: [48]u8 = undefined;
        return i18n.fmt(buf, "Era para {s}, com o larperCord fechado ou sem conexão.", "It was due {s}, while larperCord was closed or offline.", .{lembretes.whenLabel(&wb, it.due_ms, now)});
    }
    return switch (it.erro) {
        .nenhum => "",
        .sem_permissao => i18n.tr("Você não tem permissão para enviar mensagens neste canal.", "You don't have permission to send messages in this channel."),
        .castigo => i18n.tr("Você está de castigo (ou em quarentena) neste servidor.", "You're timed out (or quarantined) in this server."),
        .modo_lento => i18n.tr("Modo lento: o Discord pediu para esperar antes de enviar de novo.", "Slowmode: Discord asked to wait before sending again."),
        .canal_sumiu => i18n.tr("O canal não existe mais, ou você não tem mais acesso a ele.", "The channel no longer exists, or you lost access to it."),
        .sessao => i18n.tr("O Discord recusou a sessão (401): entre na conta de novo.", "Discord refused the session (401): sign in again."),
        .rede => if (it.tentou)
            i18n.tr("Sem resposta do Discord: pode ter saído ou não. Confira o canal.", "No answer from Discord: it may or may not have gone out. Check the channel.")
        else
            i18n.tr("Não saiu: a conexão com o Discord caiu antes do envio.", "Not sent: the connection to Discord dropped before it went out."),
        .recusada => if (it.http != 0)
            i18n.fmt(buf, "O Discord recusou a mensagem (HTTP {d}).", "Discord refused the message (HTTP {d}).", .{it.http})
        else
            i18n.tr("O Discord recusou a mensagem.", "Discord refused the message."),
        .longa => i18n.tr("Passou do limite de caracteres da sua conta.", "It's over your account's character limit."),
        .captcha => i18n.tr("O Discord pediu uma verificação (captcha) e ela não foi feita: não saiu.", "Discord asked for a security check (captcha) and it wasn't done: not sent."),
    };
}

/// A linha de cima do cartão: quando sai, ou o estado.
fn quando(buf: []u8, it: *const core.Item, now: i64) []const u8 {
    var wb: [48]u8 = undefined;
    if (it.estado == .agendada and it.nao_antes_ms > now) {
        var rb: [48]u8 = undefined;
        return i18n.fmt(buf, "modo lento · sai {s}", "slowmode · goes out {s}", .{horario.relative(&rb, @divFloor(it.nao_antes_ms - now, 1000))});
    }
    return switch (it.estado) {
        .agendada => if (it.caixa)
            i18n.tr("quando conectar", "when connected")
        else blk: {
            var rb: [48]u8 = undefined;
            break :blk std.fmt.bufPrint(buf, "{s}  ·  {s}", .{ lembretes.whenLabel(&wb, it.due_ms, now), horario.relative(&rb, @divFloor(it.due_ms - now, 1000)) }) catch "";
        },
        .enviando => if (it.captcha) i18n.tr("esperando a verificação do Discord…", "waiting for Discord's security check…") else i18n.tr("enviando…", "sending…"),
        .atrasada => i18n.fmt(buf, "atrasada · era {s}", "overdue · was due {s}", .{lembretes.whenLabel(&wb, it.due_ms, now)}),
        .falhou => i18n.tr("não saiu", "not sent"),
    };
}

/// Por que este app não manda as agendadas (null: manda).
fn bloqueioTexto(b: core.Bloqueio) ?[]const u8 {
    return switch (b) {
        .nenhum => null,
        .outro_app => i18n.tr("Outro larperCord aberto nesta conta é quem manda estas mensagens: este só mostra a lista.", "Another larperCord open on this account is the one sending these messages: this one only shows the list."),
        .sem_trava => i18n.tr("Não deu para garantir que só este larperCord manda estas mensagens (a pasta das configurações não aceita a trava): para não mandar duas vezes, este não manda nenhuma.", "Couldn't make sure only this larperCord sends these messages (the settings folder doesn't accept the lock): so nothing goes out twice, this one sends none."),
    };
}

/// A frase honesta: quem manda é o app.
fn aviso() []const u8 {
    return i18n.tr("O larperCord precisa estar aberto e conectado na hora: o Discord não agenda mensagens para usuários. Se estiver fechado, ele pergunta quando abrir.", "larperCord has to be open and connected at that time: Discord doesn't schedule messages for users. If it's closed then, it asks when you open it.");
}

// --- A linha no menu de opções da caixa ------------------------------------------------------

/// "Enviar depois" ligado em Configurações → Recursos.
pub fn ligado(ctx: *const d.Ctx) bool {
    return ctx.st.settings.send_later;
}

/// A linha aparece? Com o recurso ligado, e não com arquivos na bandeja (eles não dá para
/// mandar depois com segurança: o arquivo pode sumir) nem editando uma mensagem.
pub fn menuShown(ctx: *const d.Ctx) bool {
    return ligado(ctx) and ctx.st.uploads.items.len == 0 and ctx.st.editing == 0;
}

fn caixaTexto(ctx: *const d.Ctx) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(&ctx.st.input, 0), " \t\r\n");
}

/// "Enviar depois…" no menu de opções (ui/compose_opts.zig): abre a janelinha. Sem texto
/// na caixa, apagada, dizendo por quê.
pub fn menuRow(ctx: *d.Ctx, dl: *c.ImDrawList, rr: d.Rect) void {
    const fam = ctx.ui;
    const on = caixaTexto(ctx).len > 0;
    const hb = d.hit(ctx, 0x0E70, rr);
    qa.mark(rr, "compose-send-later", .{});
    if (hb.hovered and on) d.rect(dl, rr, ctx.col(.hover), @max(ctx.th.radius - 2, 3));
    const ink = if (on) ctx.col(.text) else ctx.col(.faint);
    _ = d.textClipped(dl, fam.get(.medium), 14, rr.x + 10, rr.y + 7, ink, i18n.tr("Enviar depois…", "Send later…"), rr.w - 70);
    const desc = if (on) i18n.tr("Numa hora marcada, com o larperCord aberto", "At a set time, with larperCord open") else i18n.tr("Escreva a mensagem primeiro", "Write the message first");
    _ = d.textClipped(dl, fam.get(.regular), 12, rr.x + 10, rr.y + 28, ctx.col(.muted), desc, rr.w - 70);
    icons.clock(dl, rr.right() - 31, rr.y + rr.h / 2, (if (on and hb.hovered) ctx.col(.accent) else ink).u());
    if (on and hb.clicked) ctx.st.popup = .{ .agendar = .{} };
}

// --- A janelinha ---------------------------------------------------------------------------

/// "Outro horário": o dia local e os minutos desde a meia-noite.
/// O dia e o minuto dos botões e, vindo da hora escrita, o instante exato dela.
var pick: core.Escolha = .{};
/// A hora escrita ("18:30", "amanhã 9h", "2h").
var typed_buf: [64]u8 = @splat(0);
var typed_bad = false;
/// O texto, editando uma agendada (o tamanho da caixa).
var text_buf: [core.max_texto + 1]u8 = @splat(0);

const presets = [_]struct { p: core.Preset, pt: []const u8, en: []const u8, key: []const u8 }{
    .{ .p = .min30, .pt = "Em 30 minutos", .en = "In 30 minutes", .key = "30min" },
    .{ .p = .h1, .pt = "Em 1 hora", .en = "In 1 hour", .key = "1h" },
    .{ .p = .amanha9, .pt = "Amanhã às 9:00", .en = "Tomorrow at 9:00", .key = "amanha" },
};

fn pickedDue() i64 {
    return pick.due(zone);
}

fn setPick(ms: i64) void {
    pick.poe(zone, ms);
}

/// O jeito de ler a hora escrita: a ordem da data do idioma, "18h" como a hora do dia em
/// português e o relógio de 12 horas.
fn jeito() core.Jeito {
    return .{ .dia_primeiro = diaPrimeiro(), .h_do_dia = !i18n.en(), .h12 = w.hour12 };
}

fn submit(ctx: *d.Ctx, edit: u32, due_ms: i64, quando_conectar: bool) void {
    if (edit == 0) {
        ctx.act(.{ .agendada = .{ .agendar = .{ .due_ms = due_ms, .caixa = quando_conectar } } });
    } else {
        const text = ctx.st.gpa.dupe(u8, std.mem.sliceTo(&text_buf, 0)) catch return;
        ctx.act(.{ .agendada = .{ .editar = .{ .id = edit, .due_ms = due_ms, .text = text, .caixa = quando_conectar } } });
    }
    popup.close(ctx);
}

pub fn drawDialog(ctx: *d.Ctx, edit: u32) void {
    const st = ctx.st;
    const now = ctx.now_ms;
    const l = &st.agendadas;
    if (!ligado(ctx)) return popup.close(ctx);
    const editing: ?*core.Item = if (edit != 0) l.find(edit) else null;
    if (edit != 0 and (editing == null or editing.?.estado == .enviando)) return popup.close(ctx);
    const box = caixaTexto(ctx);
    // Agendando a caixa: precisa do texto, sem arquivos e sem estar editando.
    if (editing == null and (box.len == 0 or !menuShown(ctx) or st.activeChannel() == null)) return popup.close(ctx);
    const channel: Id = if (editing) |e| e.channel else st.activeChannel().?;
    const today = cal.localDay(zone, now);
    if (popup.appearing) {
        @memset(&typed_buf, 0);
        typed_bad = false;
        if (editing) |e| {
            @memset(&text_buf, 0);
            const n = d.utf8Prefix(e.content, text_buf.len - 1).len;
            @memcpy(text_buf[0..n], e.content[0..n]);
        }
        // Outro horário: a hora marcada, se ainda vem; senão daqui a 1 h, nos 15 minutos
        // cheios seguintes.
        const keep = if (editing) |e| e.due_ms > now and !e.caixa else false;
        setPick(if (keep) editing.?.due_ms else now + 3_600_000);
        if (!keep) pick.min = @min(@divFloor(pick.min + 14, 15) * 15, 23 * 60 + 45);
    }
    const online = conectado(ctx);
    const fam = ctx.ui;
    const wd_want: f32 = 480;
    const iw_want = wd_want - 36;
    const note_h = inbox.wrapText(null, fam.get(.regular), 12, 0, 0, iw_want, aviso(), 4, ctx.col(.faint));
    const n_presets: f32 = @floatFromInt(presets.len + @intFromBool(!online));
    const text_h: f32 = if (editing != null) 116 else 44;
    const h: f32 = 48 + 22 + text_h + 8 + n_presets * 32 + 20 + 22 + 28 + 8 + 34 + 8 + 18 + 10 + note_h + 64;
    const r = forum.dialogRect(ctx, wd_want, h);
    const dl = popup.beginWindow("##agendar", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "schedule-dialog", .{});
    const x = r.x + 18;
    const iw = r.w - 36;
    icons.clock(dl, x + 8, r.y + 27, ctx.col(.text).u());
    d.text(dl, fam.get(.bold), 17, x + 26, r.y + 16, ctx.col(.text), if (editing != null) i18n.tr("Editar mensagem agendada", "Edit scheduled message") else i18n.tr("Enviar depois", "Send later"));
    var y = r.y + 48;

    // Para onde (e a resposta, se for).
    var sb: [200]u8 = undefined;
    var lb: [260]u8 = undefined;
    const where = if (editing) |e| destino(&sb, ctx, e) else inbox.channelLabel(&sb, ctx, channel);
    const reply = if (editing) |e| e.reply_to != 0 else st.reply_to != 0;
    _ = d.textClipped(dl, fam.get(.regular), 12.5, x, y, ctx.col(.muted), if (reply) (std.fmt.bufPrint(&lb, "{s}  ·  {s}", .{ where, i18n.tr("↩ resposta", "↩ reply") }) catch where) else where, iw);
    y += 22;

    // O texto: editando, a caixa dele; agendando, o começo do que está na caixa.
    if (editing != null) {
        const tr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = text_h - 8 };
        d.rect(dl, tr, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2));
        qa.mark(tr, "schedule-text", .{});
        c.ImGui_PushFontFloat(fam.get(.regular), 14);
        c.ImGui_SetCursorScreenPos(d.v(tr.x + 6, tr.y + 6));
        _ = c.ImGui_InputTextMultilineEx("##agendar-texto", &text_buf, text_buf.len, d.v(tr.w - 12, tr.h - 12), c.ImGuiInputTextFlags_WordWrap, null, null);
        c.ImGui_PopFont();
    } else {
        var pb: [600]u8 = undefined;
        const g = if (ctx.store.channel(channel)) |cs| cs.info.guild else 0;
        _ = inbox.wrapText(dl, fam.get(.regular), 13.5, x, y, iw, previewText(&pb, ctx.store, g, box), 2, ctx.col(.text).mix(ctx.col(.muted), 0.15));
    }
    y += text_h + 8;
    const has_text = editing == null or std.mem.trim(u8, std.mem.sliceTo(&text_buf, 0), " \t\r\n").len > 0;

    // As escolhas prontas: um clique e está feito. Sem conexão, também "quando conectar".
    var k: usize = 0;
    while (k < presets.len + @intFromBool(!online)) : (k += 1) {
        const pr: d.Rect = .{ .x = x - 6, .y = y, .w = iw + 12, .h = 32 };
        const hb = d.hit(ctx, 0x7A00 + k, pr);
        const conn = k == presets.len;
        if (conn) qa.mark(pr, "schedule-preset:conectar", .{}) else qa.mark(pr, "schedule-preset:{s}", .{presets[k].key});
        if (hb.hovered and has_text) d.rect(dl, pr, ctx.col(.hover), @max(ctx.th.radius - 2, 4));
        const label = if (conn) i18n.tr("Quando conectar", "When connected") else i18n.tr(presets[k].pt, presets[k].en);
        d.text(dl, fam.get(.medium), 14, pr.x + 10, d.centerY(pr, 14), if (has_text) ctx.col(.text) else ctx.col(.faint), label);
        const due = if (conn) now else core.presetDue(presets[k].p, now, zone);
        var wb: [48]u8 = undefined;
        const wl = if (conn) i18n.tr("assim que a conexão voltar", "as soon as it's back") else lembretes.whenLabel(&wb, due, now);
        const ww = d.width(fam.get(.regular), 13, wl);
        d.text(dl, fam.get(.regular), 13, pr.right() - 10 - ww, d.centerY(pr, 13), ctx.col(.faint), wl);
        if (hb.clicked and has_text) return submit(ctx, edit, due, conn);
        y += 32;
    }

    // Outro horário: o dia, a hora e os minutos (de 5 em 5), ou escrito.
    y += 10;
    d.line(dl, r.x + 1, y, r.right() - 1, y, ctx.col(.border), 1);
    y += 10;
    d.text(dl, fam.get(.semibold), 12.5, x, y, ctx.col(.muted), i18n.tr("Outro horário", "Pick a date and time"));
    y += 22;
    const bs: f32 = 28;
    var px = x;
    const day_w: f32 = 118;
    if (lembretes.stepButton(ctx, dl, 0x7A10, .{ .x = px, .y = y, .w = bs, .h = bs }, "‹", pick.dia > today)) pick.dia -= 1;
    qa.mark(.{ .x = px, .y = y, .w = bs, .h = bs }, "schedule-day-prev", .{});
    px += bs;
    var db: [48]u8 = undefined;
    lembretes.stepValue(ctx, dl, .{ .x = px, .y = y, .w = day_w, .h = bs }, lembretes.dayLabel(&db, pick.dia, today));
    px += day_w;
    if (lembretes.stepButton(ctx, dl, 0x7A11, .{ .x = px, .y = y, .w = bs, .h = bs }, "›", pick.dia < today + 366)) pick.dia += 1;
    qa.mark(.{ .x = px, .y = y, .w = bs, .h = bs }, "schedule-day-next", .{});
    px += bs + 16;
    const hh = @divFloor(pick.min, 60);
    const mm = @mod(pick.min, 60);
    var hb_buf: [16]u8 = undefined;
    const hour_text = if (w.hour12)
        (std.fmt.bufPrint(&hb_buf, "{d} {s}", .{ if (@mod(hh, 12) == 0) 12 else @mod(hh, 12), if (hh < 12) "AM" else "PM" }) catch "")
    else
        (std.fmt.bufPrint(&hb_buf, "{d:0>2}", .{@as(u32, @intCast(hh))}) catch "");
    const hour_w: f32 = if (w.hour12) 56 else 36;
    if (lembretes.stepButton(ctx, dl, 0x7A12, .{ .x = px, .y = y, .w = bs, .h = bs }, "−", true)) pick.min = @mod(pick.min - 60, 24 * 60);
    px += bs;
    lembretes.stepValue(ctx, dl, .{ .x = px, .y = y, .w = hour_w, .h = bs }, hour_text);
    px += hour_w;
    if (lembretes.stepButton(ctx, dl, 0x7A13, .{ .x = px, .y = y, .w = bs, .h = bs }, "+", true)) pick.min = @mod(pick.min + 60, 24 * 60);
    px += bs;
    d.text(dl, fam.get(.bold), 15, px + 3, d.centerY(.{ .x = px, .y = y, .w = 10, .h = bs }, 15), ctx.col(.muted), ":");
    px += 12;
    var mb: [8]u8 = undefined;
    const min_text = std.fmt.bufPrint(&mb, "{d:0>2}", .{@as(u32, @intCast(mm))}) catch "";
    if (lembretes.stepButton(ctx, dl, 0x7A14, .{ .x = px, .y = y, .w = bs, .h = bs }, "−", true)) pick.min = hh * 60 + @mod(mm - 5, 60);
    px += bs;
    lembretes.stepValue(ctx, dl, .{ .x = px, .y = y, .w = 34, .h = bs }, min_text);
    px += 34;
    if (lembretes.stepButton(ctx, dl, 0x7A15, .{ .x = px, .y = y, .w = bs, .h = bs }, "+", true)) pick.min = hh * 60 + @mod(mm + 5, 60);
    y += bs + 8;

    // Ou escrito: "18:30", "amanhã 9h", "em 2h", "25/12 14:00". O que entendeu vai para o
    // dia e a hora de cima (e dá para acertar com os botões depois; sem mexer neles, vale a
    // hora escrita exata).
    const ir: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 34 };
    qa.mark(ir, "schedule-typed", .{});
    const enter = forum.textInput(ctx, dl, ir, "##agendar-hora", i18n.trZ("Ou escreva: 18h, 18:30, em 2h, amanhã 9h, 25/12 14:00", "Or type: 18:30, 9pm, 2h, tomorrow 9:00, 12/25 2pm").ptr, &typed_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    if (c.ImGui_IsItemEdited()) {
        const typed = std.mem.sliceTo(&typed_buf, 0);
        if (std.mem.trim(u8, typed, " ").len == 0) {
            typed_bad = false;
        } else if (core.lerHorario(typed, now, zone, jeito())) |ms| {
            // Como veio ("2h" é daqui a 2 horas de verdade, com os segundos).
            pick.poeExato(zone, ms);
            typed_bad = false;
        } else typed_bad = true;
    }
    y += 34 + 8;
    const picked = pickedDue();
    const ok = core.horaValida(picked, now);
    var tb: [128]u8 = undefined;
    var wb2: [48]u8 = undefined;
    if (typed_bad) {
        d.text(dl, fam.get(.regular), 12, x, y, ctx.col(.danger), i18n.tr("Não entendi essa hora.", "Couldn't understand that time."));
        qa.mark(.{ .x = x, .y = y, .w = iw, .h = 16 }, "schedule-typed-bad", .{});
    } else if (ok) {
        var rb: [48]u8 = undefined;
        const rel = horario.relative(&rb, @divFloor(picked - now, 1000));
        d.text(dl, fam.get(.regular), 12, x, y, ctx.col(.faint), std.fmt.bufPrint(&tb, "{s}  ·  {s}", .{ lembretes.whenLabel(&wb2, picked, now), rel }) catch "");
    } else if (picked <= now) {
        d.text(dl, fam.get(.regular), 12, x, y, ctx.col(.danger), i18n.tr("Esse horário já passou.", "That time has already passed."));
        qa.mark(.{ .x = x, .y = y, .w = iw, .h = 16 }, "schedule-past", .{});
    } else {
        d.text(dl, fam.get(.regular), 12, x, y, ctx.col(.danger), i18n.tr("Dá para agendar até um ano daqui.", "You can schedule up to a year ahead."));
    }
    y += 18 + 10;

    // A verdade: quem manda é o app.
    _ = inbox.wrapText(dl, fam.get(.regular), 12, x, y, iw, aviso(), 4, ctx.col(.faint));

    // Agendar (ou salvar) com o outro horário; cancelar; excluir quem está editando.
    const lbl = if (editing != null) i18n.tr("Salvar", "Save") else i18n.tr("Agendar", "Schedule");
    const bw = d.width(fam.get(.semibold), 13.5, lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 50, .w = bw, .h = 34 };
    qa.mark(br, "schedule-create", .{});
    const go = forum.primary(ctx, dl, fam, 0x7A20, br, lbl, ok and !typed_bad and has_text);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "schedule-cancel", .{});
    if (inbox.button(ctx, dl, 0x7A21, cr, cancel, false)) return popup.close(ctx);
    if (editing) |e| {
        const del = i18n.tr("Cancelar envio", "Cancel message");
        const kw = inbox.buttonWidth(ctx, del);
        const kr: d.Rect = .{ .x = x, .y = br.y + 3, .w = kw, .h = 28 };
        qa.mark(kr, "schedule-delete", .{});
        if (inbox.button(ctx, dl, 0x7A22, kr, del, true)) {
            ctx.act(.{ .agendada = .{ .cancelar = e.id } });
            return popup.close(ctx);
        }
    }
    if ((go or (enter and ok and !typed_bad)) and has_text) submit(ctx, edit, picked, false);
}

// --- A faixa em cima da caixa -------------------------------------------------------------

const faixa_h: f32 = 30;

/// A altura da faixa no canal aberto (0 = nenhuma agendada nele: nada muda na tela).
pub fn stripHeight(ctx: *const d.Ctx) f32 {
    if (ctx.st.agendadas.items.items.len == 0 or !ligado(ctx)) return 0;
    const ch = ctx.st.activeChannel() orelse return 0;
    return if (ctx.st.agendadas.contagem(ch).total > 0) faixa_h + 4 else 0;
}

/// "2 mensagens agendadas · próxima amanhã 09:00", ou as que precisam da pessoa, em
/// vermelho. O clique abre a lista.
pub fn strip(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, r_in: d.Rect, ch: Id) void {
    const cnt = ctx.st.agendadas.contagem(ch);
    if (cnt.total == 0) return;
    const r: d.Rect = .{ .x = r_in.x, .y = r_in.y, .w = r_in.w, .h = faixa_h };
    const hb = d.hit(ctx, 0x7B00, r);
    qa.mark(r, "schedule-strip", .{});
    qa.mark(r, "schedule-strip:{d}:{d}", .{ cnt.total, cnt.decidir });
    const tint = if (cnt.decidir > 0) ctx.col(.danger) else ctx.col(.accent);
    const radius = @max(ctx.th.radius + 2, 4);
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.elevated), 0.5).mix(tint, if (hb.hovered) 0.12 else 0.06), radius);
    d.border(dl, r, tint.alpha(0.45), radius, 1);
    icons.clock(dl, r.x + 18, r.y + r.h / 2, tint.u());
    var tb: [160]u8 = undefined;
    var nb: [96]u8 = undefined;
    const n = cnt.total;
    const t = if (cnt.decidir > 0)
        i18n.plural(&tb, cnt.decidir, "{d} mensagem agendada não saiu: escolha o que fazer", "{d} mensagens agendadas não saíram: escolha o que fazer", "{d} scheduled message didn't go out: choose what to do", "{d} scheduled messages didn't go out: choose what to do", .{cnt.decidir})
    else if (cnt.caixa == n)
        i18n.plural(&tb, n, "{d} mensagem esperando a conexão", "{d} mensagens esperando a conexão", "{d} message waiting for the connection", "{d} messages waiting for the connection", .{n})
    else blk: {
        const head = i18n.plural(&nb, n, "{d} mensagem agendada", "{d} mensagens agendadas", "{d} scheduled message", "{d} scheduled messages", .{n});
        var wb: [48]u8 = undefined;
        var pb: [64]u8 = undefined;
        const next = if (cnt.proxima_ms != 0) i18n.fmt(&pb, "próxima {s}", "next {s}", .{lembretes.whenLabel(&wb, cnt.proxima_ms, ctx.now_ms)}) else "";
        break :blk if (next.len > 0) (std.fmt.bufPrint(&tb, "{s}  ·  {s}", .{ head, next }) catch head) else head;
    };
    const ver = i18n.tr("Ver", "View");
    const vw = d.width(fam.get(.semibold), 12.5, ver);
    _ = d.textClipped(dl, fam.get(.medium), 13, r.x + 34, d.centerY(r, 13), if (cnt.decidir > 0) tint else ctx.col(.text).mix(ctx.col(.muted), 0.2), t, r.w - 34 - vw - 28);
    d.text(dl, fam.get(.semibold), 12.5, r.right() - 12 - vw, d.centerY(r, 12.5), if (hb.hovered) ctx.col(.accent) else ctx.col(.muted), ver);
    d.tip(ctx, r, aviso(), hb.hovered);
    if (hb.clicked) ctx.act(.{ .agendada = .abrir_lista });
}

// --- A aba Agendadas do painel das salvas ---------------------------------------------------

/// Quantas precisam da pessoa (o pontinho na aba).
pub fn decidirCount(ctx: *const d.Ctx) usize {
    if (ctx.st.agendadas.items.items.len == 0 or !ligado(ctx)) return 0;
    return ctx.st.agendadas.contagem(0).decidir;
}

/// O subtítulo do painel nesta aba.
pub fn subtitulo() []const u8 {
    return i18n.tr("O larperCord manda, aberto e conectado: o Discord não agenda mensagens para usuários. Só neste computador.", "larperCord sends them while it's open and connected: Discord doesn't schedule messages for users. Only on this computer.");
}

const Secao = enum { decidir, caixa, agendada };

fn secaoDe(it: *const core.Item) Secao {
    if (it.decidir()) return .decidir;
    if (it.estado == .agendada and it.caixa) return .caixa;
    return .agendada;
}

var heights: [core.max_items + 8]f32 = @splat(0);
var heights_w: f32 = 0;
var heights_n: usize = 0;

/// As agendadas: as que precisam da pessoa, as que esperam a conexão e as que esperam a
/// hora. Devolve onde a lista acaba.
pub fn list(ctx: *d.Ctx, dl: *c.ImDrawList, body: d.Rect, y0: f32) f32 {
    const fam = ctx.ui;
    const items = ctx.st.agendadas.items.items;
    var y = y0;
    // Este app não manda (a lista é de outro larperCord aberto): dizer, em cima de tudo.
    if (bloqueioTexto(ctx.st.agendadas.bloqueio)) |t| {
        const th = inbox.wrapText(dl, fam.get(.medium), 13, body.x + 16, y + 6, body.w - 32, t, 3, ctx.col(.idle));
        qa.mark(.{ .x = body.x + 16, .y = y + 6, .w = body.w - 32, .h = th }, "schedule-blocked", .{});
        y += th + 14;
    }
    if (items.len == 0) {
        mascote.inApp(ctx, dl, body.x + body.w / 2, y + 58, 78, .sleep, .saved, 8);
        const t1 = i18n.tr("Nenhuma mensagem agendada.", "No scheduled messages.");
        const t2 = i18n.tr("Opções de envio (ao lado do GIF) → Enviar depois…", "Send options (next to GIF) → Send later…");
        const w1 = d.width(fam.get(.bold), 16, t1);
        const w2 = d.width(fam.get(.regular), 13.5, t2);
        d.text(dl, fam.get(.bold), 16, body.x + (body.w - w1) / 2, y + 112, ctx.col(.text), t1);
        d.text(dl, fam.get(.regular), 13.5, body.x + @max(12, (body.w - w2) / 2), y + 138, ctx.col(.muted), t2);
        qa.mark(.{ .x = body.x, .y = y + 112, .w = body.w, .h = 44 }, "schedule-empty", .{});
        return y + 180;
    }
    if (heights_w != body.w or heights_n != items.len) {
        heights = @splat(0);
        heights_w = body.w;
        heights_n = items.len;
    }
    const now = ctx.now_ms;
    const Sec = struct { s: Secao, pt: []const u8, en: []const u8, key: []const u8 };
    const secs = [_]Sec{
        .{ .s = .decidir, .pt = "PRECISAM DE VOCÊ", .en = "NEED YOU", .key = "decidir" },
        .{ .s = .caixa, .pt = "ESPERANDO A CONEXÃO", .en = "WAITING FOR THE CONNECTION", .key = "conexao" },
        .{ .s = .agendada, .pt = "AGENDADAS", .en = "SCHEDULED", .key = "agendadas" },
    };
    for (secs) |sec| {
        var count: usize = 0;
        for (items) |*it| {
            if (secaoDe(it) == sec.s) count += 1;
        }
        if (count == 0) continue;
        var hb: [64]u8 = undefined;
        const head = std.fmt.bufPrint(&hb, "{s}  ·  {d}", .{ i18n.tr(sec.pt, sec.en), count }) catch "";
        d.text(dl, fam.get(.bold), 11.5, body.x + 16, y + 4, if (sec.s == .decidir) ctx.col(.danger) else ctx.col(.faint), head);
        qa.mark(.{ .x = body.x + 16, .y = y + 4, .w = body.w - 32, .h = 16 }, "schedule-section:{s}:{d}", .{ sec.key, count });
        y += 24;
        for (items, 0..) |*it, i| {
            if (secaoDe(it) != sec.s) continue;
            const known = if (i < heights.len) heights[i] else 0;
            if (known > 0 and (y + known < body.y - 64 or y > body.bottom() + 64)) {
                y += known;
                continue;
            }
            const y1 = card(ctx, dl, body, y, it, i, now);
            if (i < heights.len) heights[i] = y1 - y;
            y = y1;
        }
        y += 4;
    }
    return y;
}

const Botao = enum { editar, enviar, reagendar, cancelar };

/// Os botões de cada estado: esperando (editar, enviar agora, cancelar envio), precisando
/// da pessoa (enviar agora, outro horário, cancelar envio); saindo, nenhum. Devolve a
/// altura usada.
fn botoes(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, max_w: f32, it: *const core.Item, base_id: usize, comptime prefix: []const u8) f32 {
    if (it.estado == .enviando) return 0;
    const lista: [3]Botao = if (it.decidir()) .{ .enviar, .reagendar, .cancelar } else .{ .editar, .enviar, .cancelar };
    var bx = x;
    var by = y;
    for (lista, 0..) |b, k| {
        const lbl = switch (b) {
            .editar => i18n.tr("Editar…", "Edit…"),
            .enviar => i18n.tr("Enviar agora", "Send now"),
            .reagendar => i18n.tr("Outro horário…", "Reschedule…"),
            .cancelar => i18n.tr("Cancelar envio", "Cancel message"),
        };
        const bw = inbox.buttonWidth(ctx, lbl);
        // Não coube (um idioma de palavras compridas): desce para a linha de baixo.
        if (bx > x and bx + bw > x + max_w) {
            bx = x;
            by += 34;
        }
        const br: d.Rect = .{ .x = bx, .y = by, .w = bw, .h = 28 };
        if (prefix.len == 0) qa.mark(br, "schedule-{t}:{d}", .{ b, it.id }) else qa.mark(br, prefix ++ "-{t}", .{b});
        if (inbox.button(ctx, dl, base_id + k, br, lbl, b == .cancelar)) switch (b) {
            .editar, .reagendar => ctx.st.popup = .{ .agendar = .{ .edit = it.id } },
            .enviar => ctx.act(.{ .agendada = .{ .enviar_agora = it.id } }),
            .cancelar => ctx.act(.{ .agendada = .{ .cancelar = it.id } }),
        };
        bx = br.right() + 8;
    }
    return by - y + 28;
}

/// Um cartão: quando (ou o estado), para onde, o texto, o motivo e os botões.
fn card(ctx: *d.Ctx, dl: *c.ImDrawList, body: d.Rect, y0: f32, it: *const core.Item, index: usize, now: i64) f32 {
    const fam = ctx.ui;
    const x = body.x + 12;
    const wd = body.w - 24;
    const inner = x + 12;
    const iw = wd - 24;
    var y = y0 + 10;
    qa.mark(.{ .x = x, .y = y0, .w = wd, .h = 20 }, "schedule-item:{d}", .{it.id});
    if (it.decidir()) qa.mark(.{ .x = x, .y = y0, .w = wd, .h = 20 }, "schedule-item-{t}:{d}", .{ it.estado, it.id });

    var tb: [128]u8 = undefined;
    const when = quando(&tb, it, now);
    const col = switch (it.estado) {
        .agendada => ctx.col(.accent),
        .enviando => ctx.col(.muted),
        .atrasada => ctx.col(.idle),
        .falhou => ctx.col(.danger),
    };
    icons.clock(dl, inner + 7, y + 8, col.u());
    const ww = d.textClipped(dl, fam.get(.semibold), 12.5, inner + 22, y, col, when, iw * 0.55);
    var sb: [200]u8 = undefined;
    _ = d.textClipped(dl, fam.get(.regular), 12, inner + 22 + ww + 14, y + 0.5, ctx.col(.faint), destino(&sb, ctx, it), iw - ww - 36);
    y += 22;

    // O texto (e se é uma resposta, ou vai silenciosa).
    var pb: [900]u8 = undefined;
    y += inbox.wrapText(dl, fam.get(.regular), 14, inner, y, iw, previewText(&pb, ctx.store, it.guild, it.content), 4, ctx.col(.text).mix(ctx.col(.muted), 0.15));
    if (it.reply_to != 0 or it.opts.silent) {
        var ob: [96]u8 = undefined;
        const extra = if (it.reply_to != 0 and it.opts.silent)
            (std.fmt.bufPrint(&ob, "{s}  ·  {s}", .{ i18n.tr("↩ resposta", "↩ reply"), i18n.tr("silenciosa", "silent") }) catch "")
        else if (it.reply_to != 0) i18n.tr("↩ resposta", "↩ reply") else i18n.tr("silenciosa", "silent");
        y += 2;
        d.text(dl, fam.get(.regular), 12, inner, y, ctx.col(.faint), extra);
        y += 16;
    }
    y += 6;
    // Por que precisa da pessoa.
    if (it.decidir()) {
        var mb: [240]u8 = undefined;
        const m = motivo(&mb, it, now);
        const mh = inbox.wrapText(null, fam.get(.italic), 13, inner + 12, y, iw - 12, m, 3, col);
        d.rect(dl, .{ .x = inner, .y = y + 1, .w = 3, .h = mh }, col, 1.5);
        _ = inbox.wrapText(dl, fam.get(.italic), 13, inner + 12, y, iw - 12, m, 3, col.mix(ctx.col(.text), 0.3));
        y += mh + 8;
    }
    const bh = botoes(ctx, dl, inner, y, iw, it, 6000 + index * 4, "");
    y += if (bh > 0) bh + 6 else 0;
    const box: d.Rect = .{ .x = x, .y = y0, .w = wd, .h = y - y0 };
    d.border(dl, box, if (it.decidir()) col.alpha(0.55) else ctx.col(.border), @max(ctx.th.radius, 6), 1);
    return y + 10;
}

// --- O aviso no canto ------------------------------------------------------------------------

/// A aba Agendadas do painel das salvas está aberta: a lista mostra o mesmo, e o aviso sai
/// da frente.
fn listOpen(ctx: *const d.Ctx) bool {
    return ctx.st.popup == .saved and @import("saved.zig").tab == .agendadas;
}

/// A que precisa da pessoa (atrasou com o app fechado, ou o Discord recusou) fica num
/// cartão no canto de baixo, à direita, até ela escolher: enviar agora, outro horário ou
/// cancelar. Uma de cada vez (o número das outras no canto); o aviso de um lembrete
/// vencido vem antes.
pub fn notice(ctx: *d.Ctx) void {
    const l = &ctx.st.agendadas;
    if (l.items.items.len == 0 or !ligado(ctx)) return;
    if (ctx.st.settings.open or listOpen(ctx) or ctx.st.popup == .agendar or lembretes.noticeShown(ctx)) return;
    var first: ?*core.Item = null;
    var more: usize = 0;
    for (l.items.items) |*it| {
        if (!it.decidir()) continue;
        if (first == null) first = it else more += 1;
    }
    const it = first orelse return;
    const fam = ctx.ui;
    const win = ctx.win;
    const now = ctx.now_ms;

    var need: f32 = 0;
    for ([_][]const u8{ i18n.tr("Enviar agora", "Send now"), i18n.tr("Outro horário…", "Reschedule…"), i18n.tr("Cancelar envio", "Cancel message") }) |b| need += inbox.buttonWidth(ctx, b) + 8;
    const card_w: f32 = @min(@max(380, need + 24), win.w - 24);
    const inner = card_w - 28;
    var pb: [600]u8 = undefined;
    const prev = previewText(&pb, ctx.store, it.guild, it.content);
    var mb: [240]u8 = undefined;
    const m = motivo(&mb, it, now);
    const ph = inbox.wrapText(null, fam.get(.regular), 13.5, 0, 0, inner, prev, 2, ctx.col(.text));
    const mh = inbox.wrapText(null, fam.get(.italic), 13, 0, 0, inner - 12, m, 3, ctx.col(.text));
    const bh: f32 = if (need > inner + 8) 62 else 28;
    const ch: f32 = 14 + 24 + 20 + ph + 8 + mh + 10 + bh + 14;
    const k = anim.to(anim.id("agendada-aviso", it.id), 1, 16);
    const spot: d.Rect = .{ .x = win.right() - card_w - 18, .y = @max(win.y + 60, win.bottom() - ch - 96), .w = card_w, .h = ch };
    // Janela própria, só do tamanho do cartão (como o aviso dos lembretes): recebe o
    // clique com um popup aberto, sem tirar o foco de quem está digitando.
    c.ImGui_SetNextWindowPos(d.v(spot.x - 20, spot.y - 20), 0);
    c.ImGui_SetNextWindowSize(d.v(spot.w + 40, spot.h + 40), 0);
    _ = c.ImGui_Begin("##agendada-aviso", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse | c.ImGuiWindowFlags_NoNav |
        c.ImGuiWindowFlags_NoFocusOnAppearing);
    defer c.ImGui_End();
    d.windowToFront();
    const dl = c.ImGui_GetWindowDrawList();
    const radius = @max(ctx.th.radius + 4, 6);
    const box: d.Rect = .{ .x = spot.x, .y = spot.y + (1 - k) * 14, .w = spot.w, .h = spot.h };
    d.shadow(dl, box, radius, 22, ctx.col(.shadow).alpha(k));
    d.rect(dl, box, ctx.col(.overlay).mix(ctx.col(.elevated), 0.35).alpha(k), radius);
    const tint = if (it.estado == .falhou) ctx.col(.danger) else ctx.col(.idle);
    d.border(dl, box, tint.alpha(0.6 * k), radius, 1);
    d.rect(dl, .{ .x = box.x + 1, .y = box.y + 1, .w = box.w - 2, .h = 2.5 }, tint.alpha(0.85 * k), 4);
    qa.mark(box, "schedule-notice", .{});
    qa.mark(box, "schedule-notice:{d}", .{it.id});

    const x = box.x + 14;
    var y = box.y + 14;
    icons.clock(dl, x + 9, y + 10, tint.alpha(k).u());
    const title = if (it.estado == .falhou) i18n.tr("Mensagem agendada não saiu", "Scheduled message not sent") else i18n.tr("Mensagem agendada atrasada", "Scheduled message overdue");
    d.text(dl, fam.get(.bold), 14.5, x + 26, y + 1, ctx.col(.text).alpha(k), title);
    if (more > 0) {
        var nb: [16]u8 = undefined;
        const mt = std.fmt.bufPrint(&nb, "+{d}", .{more}) catch "";
        const mw = d.width(fam.get(.bold), 11, mt) + 12;
        const mr: d.Rect = .{ .x = box.right() - 14 - mw, .y = y + 1, .w = mw, .h = 17 };
        d.rect(dl, mr, ctx.col(.danger).alpha(k), 8.5);
        d.text(dl, fam.get(.bold), 11, mr.x + 6, mr.y + 1.5, d.Rgba.white.alpha(k), mt);
        var tbuf: [96]u8 = undefined;
        d.tip(ctx, mr, i18n.fmt(&tbuf, "mais {d} esperando a vez", "{d} more waiting", .{more}), d.hit(ctx, 0x7B10, mr).hovered);
    }
    y += 24;
    var sb: [200]u8 = undefined;
    _ = d.textClipped(dl, fam.get(.regular), 12, x, y, ctx.col(.muted).alpha(k), destino(&sb, ctx, it), inner);
    y += 20;
    y += inbox.wrapText(dl, fam.get(.regular), 13.5, x, y, inner, prev, 2, ctx.col(.text).mix(ctx.col(.muted), 0.15).alpha(k));
    y += 8;
    d.rect(dl, .{ .x = x, .y = y + 1, .w = 3, .h = mh }, tint.alpha(k), 1.5);
    _ = inbox.wrapText(dl, fam.get(.italic), 13, x + 12, y, inner - 12, m, 3, tint.mix(ctx.col(.text), 0.3).alpha(k));
    y += mh + 10;
    _ = botoes(ctx, dl, x, y, inner, it, 0x7B20, "schedule-notice");
}
