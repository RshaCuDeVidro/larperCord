//! "Explicar permissões…": por que alguém vê (ou não) um canal, e o que pode fazer nele,
//! passo a passo como o Discord calcula (core/permissoes.zig, a mesma conta que o app usa
//! para as nossas): o @everyone, cada cargo, dono e Administrador, a categoria, as
//! exceções do canal na ordem e as regras implícitas. No fim, sim ou não para as
//! permissões que importam naquele tipo de canal e o passo que decidiu cada uma.
//!
//! Abre pelo menu de um membro (botão direito, dentro de um servidor) e pela aba de
//! permissões do canal nas configurações dele (ui/servidor_cargos.zig). Só lê o que o
//! app já tem; nada vai para o Discord. Fechada, nada fica guardado.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const perm = @import("../core/permissoes.zig");
const sv = @import("../core/servidor.zig");
const types = @import("../core/types.zig");
const Store = @import("../core/store.zig").Store;
const Id = types.Id;

/// "Explicar permissões…" no menu de um membro (longe dos 200…231 dos plugins).
pub const id_menu: u8 = 234;

pub var aberto = false;
var guild: Id = 0;
var membro: Id = 0;
var canal: Id = 0;
var appearing = false;
var membro_key: u8 = 0;
var canal_key: u8 = 0;

/// O menu do membro mostra a entrada: dentro de um servidor que conhecemos, com alguém
/// de verdade (um webhook não tem cargos).
pub fn disponivel(ctx: *const d.Ctx, gid: Id, uid: Id) bool {
    if (gid == 0 or uid == 0 or ctx.store.guild(gid) == null) return false;
    if (ctx.store.user(uid)) |u| if (u.webhook) return false;
    return true;
}

/// Um canal que dá para explicar (não thread: ela segue o pai; não categoria).
fn explicavel(ch: *const types.Channel) bool {
    return ch.guild != 0 and ch.thread == null and ch.kind != .category and !ch.group and !ch.hidden;
}

/// Pelo menu do membro: o canal aberto, se é do servidor; senão, o primeiro dele.
pub fn abrirMembro(ctx: *d.Ctx, gid: Id, uid: Id) void {
    if (!disponivel(ctx, gid, uid)) return;
    var ch: Id = 0;
    if (ctx.st.activeChannel()) |a| if (ctx.store.channel(a)) |cs| {
        const info = if (cs.info.thread != null) (if (cs.info.parent) |p| if (ctx.store.channel(p)) |pcs| &pcs.info else &cs.info else &cs.info) else &cs.info;
        if (info.guild == gid and explicavel(info)) ch = info.id;
    };
    if (ch == 0) for (ctx.store.channelsOf(gid)) |id| if (ctx.store.channel(id)) |cs| if (explicavel(&cs.info)) {
        ch = id;
        break;
    };
    abrir(gid, uid, ch);
}

/// Pela aba de permissões do canal: aquele canal, e a pessoa escolhida (ou a gente).
pub fn abrirCanal(ctx: *d.Ctx, gid: Id, ch: Id, uid: Id) void {
    abrir(gid, if (uid != 0) uid else ctx.store.me, ch);
}

fn abrir(gid: Id, uid: Id, ch: Id) void {
    guild = gid;
    membro = uid;
    canal = ch;
    aberto = true;
    appearing = true;
}

pub fn fechar() void {
    aberto = false;
    dropdown.close();
}

// --- Textos ---------------------------------------------------------------------------

/// O nome de uma permissão, como no editor de cargos.
fn nomeBit(b: u64) []const u8 {
    for (sv.grupos) |g| for (g.itens) |it| if (it.valor == b) return i18n.tr(it.pt, it.en);
    return "?";
}

/// Escreve os nomes dos bits de `bits` que aparecem neste tipo de canal (todos, sem canal),
/// separados por vírgula. Devolve quantos não couberam em `max`.
fn listaBits(wr: *std.Io.Writer, bits: u64, kind: ?types.ChannelKind, max: usize) usize {
    var n: usize = 0;
    var fora: usize = 0;
    for (sv.grupos) |g| for (g.itens) |it| {
        if (bits & it.valor == 0) continue;
        if (kind) |k| if (!sv.valeNoCanal(it.onde, k)) continue;
        if (n == max) {
            fora += 1;
            continue;
        }
        wr.print("{s}{s}", .{ if (n > 0) ", " else "", i18n.tr(it.pt, it.en) }) catch {};
        n += 1;
    };
    return fora;
}

fn nomeCargo(store: *const Store, id: Id) []const u8 {
    return if (store.roles.get(id)) |r| r.name else i18n.tr("cargo desconhecido", "unknown role");
}

/// O título de um passo.
fn titulo(buf: []u8, store: *const Store, p: perm.Passo) []const u8 {
    return switch (p.tipo) {
        .desconhecido => i18n.tr("Os cargos do servidor ainda não chegaram: o app libera tudo", "The server's roles haven't arrived yet: the app allows everything"),
        .everyone => i18n.tr("@everyone (a base do servidor)", "@everyone (the server's base)"),
        .cargo => i18n.fmt(buf, "Cargo «{s}»", "Role “{s}”", .{nomeCargo(store, p.id)}),
        .dono => i18n.tr("Dono do servidor: tem todas as permissões", "Server owner: has every permission"),
        .admin => i18n.tr("Administrador: tem todas as permissões, e nada depois muda isso", "Administrator: has every permission, and nothing after changes that"),
        .categoria => blk: {
            const nome = if (store.channel(p.id)) |cs| cs.info.name else "?";
            break :blk if (p.sincronizado)
                i18n.fmt(buf, "Categoria «{s}»: sincronizada (as exceções do canal são as dela)", "Category “{s}”: synced (the channel's overwrites are the category's)", .{nome})
            else
                i18n.fmt(buf, "Categoria «{s}»: não sincronizada (o canal tem exceções próprias)", "Category “{s}”: not synced (the channel has its own overwrites)", .{nome});
        },
        .ow_everyone => i18n.tr("Exceção do @everyone neste canal", "@everyone overwrite in this channel"),
        .ow_cargos => i18n.tr("Exceções dos cargos neste canal (juntas: permitir vence negar)", "Role overwrites in this channel (combined: allow beats deny)"),
        .ow_membro => i18n.tr("Exceção só desta pessoa neste canal", "This member's own overwrite in this channel"),
        .castigo => i18n.tr("De castigo: só ver o canal e ler o histórico", "Timed out: only view the channel and read history"),
        .sem_ver => i18n.tr("Sem Ver canal: nenhuma outra permissão vale", "No View Channel: no other permission counts"),
        .sem_enviar => i18n.tr("Sem Enviar mensagens: anexos, links, @everyone e texto para voz também não", "No Send Messages: no attachments, links, @everyone or text-to-speech either"),
        .voz_sem_conectar => i18n.tr("Canal de voz sem Conectar: só o Ver canal fica", "Voice channel without Connect: only View Channel stays"),
    };
}

/// As permissões que importam em cada tipo de canal, na ordem em que aparecem no fim.
const chaves_texto = [_]u64{ sv.bit.view_channel, sv.bit.send_messages, sv.bit.read_message_history, sv.bit.attach_files, sv.bit.embed_links, sv.bit.add_reactions, sv.bit.mention_everyone, sv.bit.send_messages_in_threads, sv.bit.create_public_threads, sv.bit.manage_messages, sv.bit.manage_threads, sv.bit.manage_channels, sv.bit.manage_roles };
const chaves_voz = [_]u64{ sv.bit.view_channel, sv.bit.connect, sv.bit.speak, sv.bit.stream, sv.bit.use_vad, sv.bit.send_messages, sv.bit.read_message_history, sv.bit.mute_members, sv.bit.deafen_members, sv.bit.move_members, sv.bit.manage_channels, sv.bit.manage_roles };

// --- A janela --------------------------------------------------------------------------

pub fn draw(ctx: *d.Ctx) void {
    if (!aberto) return;
    if (ctx.pip) return;
    const store = ctx.store;
    const g = store.guild(guild) orelse return fechar();
    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    if (appearing) c.ImGui_SetNextWindowFocus();
    appearing = false;
    _ = c.ImGui_Begin("##permissoes-ver", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved_dl = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved_dl;
    d.rect(dl, win, d.Rgba.black.alpha(0.55), 0);
    const r = forum.dialogRect(ctx, 680, 640);
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "perm-explain", .{});
    const fam = ctx.ui;
    const pad: f32 = 20;
    const x = r.x + pad;
    const wd = r.w - pad * 2;
    _ = d.textClipped(dl, fam.get(.bold), 17, x, r.y + 16, ctx.col(.text), i18n.tr("Explicar permissões", "Explain permissions"), wd - 40);

    // Fechar: o X, Esc ou um clique fora (com uma lista aberta, o clique é dela).
    const xr: d.Rect = .{ .x = r.right() - 44, .y = r.y + 12, .w = 30, .h = 30 };
    const xh = d.hit(ctx, 0x7B100, xr);
    qa.mark(xr, "perm-explain-close", .{});
    const xc = if (xh.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 21, xr.y + 21, xc, 1.8);
    d.line(dl, xr.x + 21, xr.y + 9, xr.x + 9, xr.y + 21, xc, 1.8);
    const outside = c.ImGui_IsMouseClicked(0) and !r.contains(ctx.mouse.x, ctx.mouse.y) and !dropdown.anyOpen();
    const esc = c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and !dropdown.ownsEsc();
    if (xh.clicked or outside or esc) return fechar();

    var nb: [160]u8 = undefined;
    const quem = if (membro == store.me) i18n.tr("você", "you") else store.nameIn(guild, membro) orelse "?";
    const cs_opt = store.channel(canal);
    const sub = if (cs_opt) |cs|
        i18n.fmt(&nb, "Por que {s} vê (ou não) #{s} em {s}, passo a passo, como o Discord calcula.", "Why {s} can (or can't) see #{s} in {s}, step by step, the way Discord works it out.", .{ quem, cs.info.name, g.name })
    else
        i18n.tr("Escolha um canal.", "Pick a channel.");
    const sh = inbox.wrapText(dl, fam.get(.regular), 13, x, r.y + 42, wd, sub, 2, ctx.col(.muted));

    // As duas escolhas: a pessoa e o canal.
    const py = r.y + 50 + sh;
    const half = (wd - 12) / 2;
    const mr: d.Rect = .{ .x = x, .y = py, .w = half, .h = 36 };
    const cr: d.Rect = .{ .x = x + half + 12, .y = py, .w = half, .h = 36 };
    escolhaMembro(ctx, dl, mr, quem);
    escolhaCanal(ctx, dl, cr);

    const cs = cs_opt orelse return;
    var buf: [Store.max_cargos_perm]perm.Cargo = undefined;
    var e = store.entradaPerm(guild, membro, &buf);
    const info = store.memberInfo(guild, membro);
    e.castigo = if (info) |mi| @as(i64, mi.timeout_s) * 1000 > ctx.now_ms else false;
    var ps: perm.Passos = .{};
    const res = perm.noCanal(e, store.canalPerm(&cs.info), &ps);

    // O que o app não sabe dessa pessoa: avisa antes da conta.
    var top = py + 48;
    if (membro != store.me and info == null and e.everyone != null) {
        top += inbox.wrapText(dl, fam.get(.regular), 12.5, x, top, wd, i18n.tr("O app ainda não viu os cargos dessa pessoa (eles chegam pela lista de membros ou por uma mensagem dela): a conta usa só o @everyone.", "The app hasn't seen this person's roles yet (they come from the member list or one of their messages): the math uses @everyone only."), 3, ctx.col(.idle)) + 6;
    } else if (membro != store.me and info != null and info.?.n_roles == info.?.roles.len) {
        top += inbox.wrapText(dl, fam.get(.regular), 12.5, x, top, wd, i18n.tr("Dos outros membros, o app guarda só os 6 primeiros cargos: se a pessoa tem mais, algum pode ter ficado de fora.", "For other members the app keeps only their first 6 roles: if this person has more, some may be missing."), 3, ctx.col(.idle)) + 6;
    }

    // Os passos e o resultado, rolando por dentro.
    const region: d.Rect = .{ .x = r.x + 4, .y = top, .w = r.w - 8, .h = r.bottom() - 12 - top };
    const rdl = d.beginRegion(ctx, "##perm-explain-list", region, 0);
    ctx.dl = rdl;
    var y = c.ImGui_GetCursorScreenPos().y;
    y = passos(ctx, rdl, ps.slice(), cs.info.kind, x, y, wd);
    y += 10;
    y = resultado(ctx, rdl, ps.slice(), res.final, cs.info.kind, x, y, wd);
    d.endRegion(ctx, y + 8, r.x);
    ctx.dl = dl;
}

fn passos(ctx: *d.Ctx, dl: *c.ImDrawList, ps: []const perm.Passo, kind: types.ChannelKind, x: f32, y_in: f32, wd: f32) f32 {
    const fam = ctx.ui;
    var y = y_in;
    d.text(dl, fam.get(.bold), 12, x, y, ctx.col(.muted), i18n.tr("PASSO A PASSO", "STEP BY STEP"));
    y += 24;
    for (ps, 1..) |p, n| {
        var nb: [8]u8 = undefined;
        const num = std.fmt.bufPrint(&nb, "{d}", .{n}) catch "";
        d.circle(dl, x + 11, y + 10, 11, ctx.col(.rail));
        const nw = d.width(fam.get(.bold), 12, num);
        d.text(dl, fam.get(.bold), 12, x + 11 - nw / 2, y + 10 - d.fontPx(12) / 2, ctx.col(.text), num);
        var tb: [200]u8 = undefined;
        const tx = x + 32;
        const tw = wd - 32;
        const th = inbox.wrapText(dl, fam.get(.semibold), 13.5, tx, y, tw, titulo(&tb, ctx.store, p), 2, ctx.col(.text));
        qa.mark(.{ .x = x, .y = y, .w = wd, .h = th }, "perm-step:{d}:{s}", .{ n, @tagName(p.tipo) });
        y += th + 2;
        // O que mudou neste passo: o que entrou e o que saiu.
        const entrou = p.depois & ~p.antes;
        const saiu = p.antes & ~p.depois;
        const k: ?types.ChannelKind = if (p.tipo == .everyone or p.tipo == .cargo) null else kind;
        if (p.depois == perm.tudo and entrou != 0 and (p.tipo == .dono or p.tipo == .admin or p.tipo == .desconhecido)) {
            // (Já está no título.)
        } else if (entrou == 0 and saiu == 0) {
            const t = if (p.tipo == .categoria) "" else i18n.tr("Não muda nada aqui.", "Changes nothing here.");
            if (t.len > 0) {
                d.text(dl, fam.get(.regular), 12.5, tx, y, ctx.col(.faint), t);
                y += 20;
            }
        } else {
            for ([_]struct { bits: u64, mais: bool }{ .{ .bits = entrou, .mais = true }, .{ .bits = saiu, .mais = false } }) |grp| {
                if (grp.bits == 0) continue;
                var lb: [900]u8 = undefined;
                var wr = std.Io.Writer.fixed(&lb);
                wr.writeAll(if (grp.mais) "+ " else "− ") catch {};
                const fora = listaBits(&wr, grp.bits, k, 14);
                if (fora > 0) {
                    var mb: [32]u8 = undefined;
                    wr.writeAll(i18n.fmt(&mb, " e mais {d}", " and {d} more", .{fora})) catch {};
                }
                if (wr.buffered().len <= 2) continue;
                const col = if (grp.mais) ctx.col(.online) else ctx.col(.danger);
                y += inbox.wrapText(dl, fam.get(.regular), 12.5, tx, y, tw, wr.buffered(), 4, col) + 2;
            }
        }
        y += 10;
    }
    return y;
}

fn resultado(ctx: *d.Ctx, dl: *c.ImDrawList, ps: []const perm.Passo, final: u64, kind: types.ChannelKind, x: f32, y_in: f32, wd: f32) f32 {
    const fam = ctx.ui;
    var y = y_in;
    d.line(dl, x, y, x + wd, y, ctx.col(.border), 1);
    y += 12;
    d.text(dl, fam.get(.bold), 12, x, y, ctx.col(.muted), i18n.tr("NO FIM", "IN THE END"));
    y += 24;
    const chaves: []const u64 = if (kind == .voice) &chaves_voz else &chaves_texto;
    const name_w = @min(wd * 0.45, 260);
    for (chaves) |b| {
        const sim = final & b != 0;
        const rh: f32 = 26;
        const cy = y + rh / 2;
        const col = if (sim) ctx.col(.online) else ctx.col(.danger);
        if (sim) {
            d.line(dl, x + 2, cy, x + 6, cy + 4, col, 2);
            d.line(dl, x + 6, cy + 4, x + 13, cy - 4, col, 2);
        } else {
            d.line(dl, x + 3, cy - 4, x + 11, cy + 4, col, 2);
            d.line(dl, x + 11, cy - 4, x + 3, cy + 4, col, 2);
        }
        _ = d.textClipped(dl, fam.get(.medium), 13.5, x + 22, cy - d.fontPx(13.5) / 2, ctx.col(.text), nomeBit(b), name_w - 26);
        var db: [96]u8 = undefined;
        const why = if (perm.decisivo(ps, b)) |i|
            i18n.fmt(&db, "decidido no passo {d}", "decided at step {d}", .{i + 1})
        else
            i18n.tr("nenhum cargo dá, nenhuma exceção permite", "no role grants it, no overwrite allows it");
        _ = d.textClipped(dl, fam.get(.regular), 12.5, x + name_w, cy - d.fontPx(12.5) / 2, ctx.col(.muted), why, wd - name_w);
        qa.mark(.{ .x = x, .y = y, .w = wd, .h = rh }, "perm-final:{x}:{s}", .{ b, if (sim) "sim" else "nao" });
        y += rh;
    }
    return y;
}

// --- As escolhas -----------------------------------------------------------------------

fn caixa(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, id: usize, rotulo: []const u8, valor: []const u8) bool {
    const hb = d.hit(ctx, id, r);
    d.rect(dl, r, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 4));
    const fam = ctx.ui;
    const lw = d.width(fam.get(.semibold), 12, rotulo);
    d.text(dl, fam.get(.semibold), 12, r.x + 10, d.centerY(r, 12), ctx.col(.faint), rotulo);
    _ = d.textClipped(dl, fam.get(.medium), 13.5, r.x + 18 + lw, d.centerY(r, 13.5), ctx.col(.text), valor, r.w - lw - 46);
    // A setinha.
    const ax = r.right() - 16;
    const ay = r.y + r.h / 2;
    d.line(dl, ax - 4, ay - 2, ax, ay + 2, ctx.col(.muted), 1.6);
    d.line(dl, ax, ay + 2, ax + 4, ay - 2, ctx.col(.muted), 1.6);
    return hb.clicked;
}

/// Quem dá para escolher: a gente, quem tem exceção no canal e quem está na lista de
/// membros que o app tem (até `out.len`).
fn candidatos(store: *const Store, out: []Id) []Id {
    var n: usize = 0;
    const put = struct {
        fn f(list: []Id, k: *usize, id: Id) void {
            if (id == 0 or k.* == list.len) return;
            if (std.mem.indexOfScalar(Id, list[0..k.*], id) != null) return;
            list[k.*] = id;
            k.* += 1;
        }
    }.f;
    put(out, &n, store.me);
    put(out, &n, membro);
    if (store.channel(canal)) |cs| for (cs.info.overwrites) |o| if (o.member) put(out, &n, o.id);
    if (store.memberList(guild)) |ml| for (ml.items.items) |it| if (it == .member) put(out, &n, it.member.user);
    return out[0..n];
}

fn escolhaMembro(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, quem: []const u8) void {
    qa.mark(r, "perm-explain-member", .{});
    if (caixa(ctx, dl, r, 0x7B101, i18n.tr("Pessoa", "Member"), quem)) dropdown.toggle(@intFromPtr(&membro_key));
    var lb: [200]Id = undefined;
    const lista = candidatos(ctx.store, &lb);
    const rh: f32 = 34;
    if (dropdown.begin(ctx, @intFromPtr(&membro_key), r, r.w, @as(f32, @floatFromInt(lista.len)) * rh)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        const fam = ctx.ui;
        for (lista) |uid| {
            const row = dd.row(rh, uid == membro);
            qa.mark(row.rect, "perm-explain-pick-member:{d}", .{uid});
            w.avatar(ctx, dd.dl, row.rect.x + 18, row.rect.y + rh / 2, 22, uid, .circle, null, 1);
            const nome = if (uid == ctx.store.me) i18n.tr("você", "you") else ctx.store.nameIn(guild, uid) orelse "?";
            _ = d.textClipped(dd.dl, fam.get(.medium), 14, row.rect.x + 36, d.centerY(row.rect, 14), ctx.col(.text), nome, row.rect.w - 42);
            if (row.hit.clicked) {
                membro = uid;
                dropdown.close();
            }
        }
    }
}

fn escolhaCanal(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    qa.mark(r, "perm-explain-channel", .{});
    var vb: [120]u8 = undefined;
    const atual = if (ctx.store.channel(canal)) |cs| std.fmt.bufPrint(&vb, "{s}{s}", .{ @import("comp_chat.zig").sigil(&cs.info), cs.info.name }) catch cs.info.name else "—";
    if (caixa(ctx, dl, r, 0x7B102, i18n.tr("Canal", "Channel"), atual)) dropdown.toggle(@intFromPtr(&canal_key));
    var n: usize = 0;
    for (ctx.store.channelsOf(guild)) |id| if (ctx.store.channel(id)) |cs| if (explicavel(&cs.info)) {
        n += 1;
    };
    const rh: f32 = 30;
    if (dropdown.begin(ctx, @intFromPtr(&canal_key), r, r.w, @as(f32, @floatFromInt(n)) * rh)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        const fam = ctx.ui;
        for (ctx.store.channelsOf(guild)) |id| {
            const cs = ctx.store.channel(id) orelse continue;
            if (!explicavel(&cs.info)) continue;
            const row = dd.row(rh, id == canal);
            qa.mark(row.rect, "perm-explain-pick-channel:{d}", .{id});
            var cb: [120]u8 = undefined;
            const t = std.fmt.bufPrint(&cb, "{s} {s}", .{ @import("comp_chat.zig").sigil(&cs.info), cs.info.name }) catch cs.info.name;
            _ = d.textClipped(dd.dl, fam.get(.medium), 14, row.rect.x + 12, d.centerY(row.rect, 14), ctx.col(.text), t, row.rect.w - 18);
            if (row.hit.clicked) {
                canal = id;
                dropdown.close();
            }
        }
    }
}
