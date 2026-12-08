//! As telas dos históricos:
//!   - no perfil (o cartão e o perfil grande, ui/profile.zig): "Nomes anteriores", com as
//!     datas e as fotos antigas numa fileira, e no grande a busca "Quem já se chamou…";
//!   - "Histórico da call" no menu de um canal de voz: quem entrou e saiu, por dia e por
//!     call, com quanto tempo cada um ficou (só o que o app viu aberto, e a tela diz);
//!   - "Mensagens em todos os servidores" no menu de alguém: tudo o que a pessoa mandou nos
//!     servidores em comum e na DM, numa lista só (core/busca_pessoa.zig).
//! Os dados vêm de ui/historicos_dados.zig, numa thread; a tela pede e desenha o que já
//! chegou. Configurações → Privacidade liga e desliga cada um.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const forum = @import("forum.zig");
const inbox = @import("inbox.zig");
const moldura = @import("moldura.zig");
const state = @import("state.zig");
const dados = @import("historicos_dados.zig");
const hp = @import("../core/historico_perfis.zig");
const hc = @import("../core/historico_calls.zig");
const bp = @import("../core/busca_pessoa.zig");
const ev = @import("../core/event.zig");
const types = @import("../core/types.zig");
const user_json = @import("../net/user_json.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// No menu de um canal de voz e no de alguém.
pub const id_menu_calls: u8 = 155;
pub const id_menu_mensagens: u8 = 156;
const id_base: usize = 0x4157_00;

// --- O que já chegou da thread ----------------------------------------------------------

var perfil: ?dados.Perfil = null;
var perfil_user: Id = 0;
var perfil_req: u32 = 0;
var perfil_ms: i64 = 0;

var achados: ?dados.Busca = null;
var achados_req: u32 = 0;
var busca_buf: [64]u8 = @splat(0);

var calls: ?dados.Calls = null;
var calls_req: u32 = 0;
var calls_canal: Id = 0;

fn receber() void {
    if (dados.tomarPerfil()) |p| {
        var x = p;
        if (x.req == perfil_req) {
            if (perfil) |*o| o.deinit();
            perfil = x;
        } else x.deinit();
    }
    if (dados.tomarBusca()) |b| {
        var x = b;
        if (x.req == achados_req) {
            if (achados) |*o| o.deinit();
            achados = x;
        } else x.deinit();
    }
    if (dados.tomarCalls()) |r| {
        var x = r;
        if (x.req == calls_req) {
            if (calls) |*o| o.deinit();
            calls = x;
        } else x.deinit();
    }
}

// --- Perfil -----------------------------------------------------------------------------

/// O de agora não é "antigo" (A → B → A: o A voltou a valer).
fn atual(ctx: *const d.Ctx, uid: Id, a: hp.Antigo) bool {
    const u = ctx.store.user(uid);
    return switch (a.campo) {
        .nome => if (u) |x| std.mem.eql(u8, x.name, a.valor) else false,
        .usuario => blk: {
            const pf = ctx.store.profile(uid, 0) orelse break :blk false;
            break :blk std.mem.eql(u8, pf.username, a.valor);
        },
        .avatar => if (u) |x| if (x.avatar) |av| std.mem.eql(u8, av, a.valor) else false else false,
        .apelido => if (ctx.store.face(a.guild, uid)) |f| if (f.nick) |n| std.mem.eql(u8, n, a.valor) else false else false,
        .avatar_servidor => if (ctx.store.face(a.guild, uid)) |f| if (f.avatar) |av| std.mem.endsWith(u8, av, a.valor) else false else false,
    };
}

/// Os nomes e fotos antigos de `uid` que valem mostrar aqui (num servidor, os apelidos
/// de outros servidores ficam para o perfil grande). Pede ao abrir e de novo depois de um
/// minuto; até chegar, nada.
pub fn visiveis(ctx: *d.Ctx, uid: Id, gid: Id, todos: bool, out: []hp.Antigo) []hp.Antigo {
    receber();
    if (!ctx.st.settings.profile_history or uid == 0) return out[0..0];
    if (uid != perfil_user or ctx.now_ms - perfil_ms > 60_000) {
        perfil_user = uid;
        perfil_ms = ctx.now_ms;
        perfil_req = dados.pedirPerfil(uid);
        receber();
    }
    const p = perfil orelse return out[0..0];
    if (p.user != uid) return out[0..0];
    var n: usize = 0;
    for (p.antigos) |a| {
        if (n == out.len) break;
        if (!todos and (a.campo == .apelido or a.campo == .avatar_servidor) and a.guild != gid) continue;
        if (atual(ctx, uid, a)) continue;
        out[n] = a;
        n += 1;
    }
    return out[0..n];
}

fn ehFoto(a: hp.Antigo) bool {
    return a.campo == .avatar or a.campo == .avatar_servidor;
}

/// A URL da foto antiga (a do servidor mora no caminho dele).
fn fotoUrl(buf: []u8, uid: Id, a: hp.Antigo) []const u8 {
    if (a.campo == .avatar_servidor and !std.mem.startsWith(u8, a.valor, "demo:")) {
        var pb: [160]u8 = undefined;
        const path = user_json.guildPath(&pb, a.guild, uid, "avatars", a.valor) orelse return "";
        return w.cdnUrl(buf, .avatar, uid, path);
    }
    return w.cdnUrl(buf, .avatar, uid, a.valor);
}

fn dataCurta(buf: []u8, unix_s: i64) []const u8 {
    const t = w.localTime(unix_s);
    return w.dateLong(buf, t.day, t.month, t.year);
}

/// "nome de exibição", "@usuário", "apelido em Servidor".
fn rotulo(ctx: *const d.Ctx, buf: []u8, a: hp.Antigo) []const u8 {
    return switch (a.campo) {
        .nome => i18n.tr("nome de exibição", "display name"),
        .usuario => i18n.tr("nome de usuário", "username"),
        .apelido => blk: {
            const g = if (ctx.store.guild(a.guild)) |x| d.utf8Prefix(x.name, 40) else "?";
            break :blk i18n.fmt(buf, "apelido em {s}", "nickname in {s}", .{g});
        },
        .avatar => i18n.tr("foto de perfil", "profile picture"),
        .avatar_servidor => i18n.tr("foto do servidor", "server picture"),
    };
}

fn foto(ctx: *d.Ctx, dl: *c.ImDrawList, uid: Id, a: hp.Antigo, r: d.Rect) void {
    var ub: [256]u8 = undefined;
    if (!w.picture(ctx, dl, fotoUrl(&ub, uid, a), r, r.w / 2, 1)) d.circle(dl, r.x + r.w / 2, r.y + r.h / 2, r.w / 2, ctx.col(.elevated));
}

/// A seção do perfil: no cartão, os nomes numa linha e as fotos numa fileira; no perfil
/// grande, um nome por linha com a data, as fotos maiores e a busca. Sem `dl`, só mede.
/// Devolve a altura (0: nada a mostrar).
pub fn secao(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: f32, y0: f32, wd: f32, uid: Id, gid: Id, grande: bool, ids_perfil: usize) f32 {
    // Longe dos cliques das outras seções do perfil (cargos, conexões, nota…).
    const ids = id_base + 0x200 + ids_perfil;
    var buf: [hp.max_antigos]hp.Antigo = undefined;
    const l = visiveis(ctx, uid, gid, grande, &buf);
    const busca = grande and ctx.st.settings.profile_history;
    if (l.len == 0 and !busca) return 0;
    const fam = ctx.ui;
    // No perfil grande, um respiro depois dos cargos.
    var y = y0 + @as(f32, if (grande) 8 else 0);
    if (l.len > 0) {
        if (dl) |l2| d.text(l2, fam.get(.bold), 12, x, y, ctx.col(.muted), i18n.tr("NOMES ANTERIORES", "PREVIOUS NAMES"));
        y += 19;
        if (grande) y = nomesGrande(ctx, dl, x, y, wd, l, ids) else y = nomesCartao(ctx, dl, x, y, wd, uid, gid, l, ids);
        y = fotos(ctx, dl, x, y, wd, uid, l, if (grande) 40 else 26, ids);
        if (dl) |l2| {
            const nota = i18n.tr("Só o que este app viu, neste computador.", "Only what this app saw, on this computer.");
            _ = d.textClipped(l2, fam.get(.regular), 11.5, x, y, ctx.col(.faint), nota, wd);
        }
        y += 11.5 + 12;
    }
    if (busca) y = buscaNomes(ctx, dl, x, y, wd, gid, ids);
    return y - y0;
}

fn nomesCartao(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: f32, y: f32, wd: f32, uid: Id, gid: Id, l: []const hp.Antigo, ids: usize) f32 {
    var tb: [400]u8 = undefined;
    var n: usize = 0;
    var cont: usize = 0;
    for (l) |a| {
        if (ehFoto(a)) continue;
        cont += 1;
        const sep: []const u8 = if (n > 0) " · " else "";
        const pre: []const u8 = if (a.campo == .usuario) "@" else "";
        const s = std.fmt.bufPrint(tb[n..], "{s}{s}{s}", .{ sep, pre, a.valor }) catch break;
        n += s.len;
    }
    if (cont == 0) return y;
    const r: d.Rect = .{ .x = x, .y = y, .w = wd, .h = 20 };
    if (dl) |l2| {
        const font = ctx.ui.get(.medium);
        _ = d.textClipped(l2, font, 13.5, x, y, ctx.col(.text), tb[0..n], wd);
        const hb = d.hit(ctx, ids + 140, r);
        qa.mark(r, "profile-history-names", .{});
        d.tip(ctx, r, i18n.tr("As datas, no perfil completo", "Dates in the full profile"), hb.hovered);
        // O clique abre o perfil completo, onde cada nome tem a data.
        if (hb.clicked) ctx.act(.{ .open_full_profile = .{ .user = uid, .guild = gid } });
    }
    return y + 13.5 + 8;
}

fn nomesGrande(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: f32, y_in: f32, wd: f32, l: []const hp.Antigo, ids: usize) f32 {
    const fam = ctx.ui;
    var y = y_in;
    var mostrados: usize = 0;
    var resto: usize = 0;
    for (l, 0..) |a, i| {
        if (ehFoto(a)) continue;
        if (mostrados == 16) {
            resto += 1;
            continue;
        }
        mostrados += 1;
        if (dl) |l2| {
            const pre: []const u8 = if (a.campo == .usuario) "@" else "";
            var vb: [300]u8 = undefined;
            const v = std.fmt.bufPrint(&vb, "{s}{s}", .{ pre, a.valor }) catch a.valor;
            _ = d.textClipped(l2, fam.get(.semibold), 14, x, y, ctx.col(.text), v, wd);
            var rb: [120]u8 = undefined;
            var db: [64]u8 = undefined;
            var sb: [220]u8 = undefined;
            const sub = i18n.fmt(&sb, "{s} · até {s}", "{s} · until {s}", .{ rotulo(ctx, &rb, a), dataCurta(&db, a.ate_s) });
            _ = d.textClipped(l2, fam.get(.regular), 12, x, y + 19, ctx.col(.muted), sub, wd);
            const r: d.Rect = .{ .x = x, .y = y, .w = wd, .h = 36 };
            const hb = d.hit(ctx, ids + 150 + i, r);
            qa.mark(r, "profile-history-row:{d}", .{i});
            var tb: [160]u8 = undefined;
            var db2: [64]u8 = undefined;
            d.tip(ctx, r, i18n.fmt(&tb, "Visto pela primeira vez em {s}", "First seen on {s}", .{dataCurta(&db2, a.desde_s)}), hb.hovered);
        }
        y += 40;
    }
    if (resto > 0) {
        if (dl) |l2| {
            var mb: [48]u8 = undefined;
            _ = d.textClipped(l2, fam.get(.regular), 12, x, y, ctx.col(.faint), i18n.fmt(&mb, "e mais {d}", "and {d} more", .{resto}), wd);
        }
        y += 20;
    }
    return y;
}

fn fotos(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: f32, y: f32, wd: f32, uid: Id, l: []const hp.Antigo, tam: f32, ids: usize) f32 {
    var px = x;
    var tem = false;
    for (l, 0..) |a, i| {
        if (!ehFoto(a)) continue;
        if (px + tam > x + wd) break;
        tem = true;
        const r: d.Rect = .{ .x = px, .y = y, .w = tam, .h = tam };
        if (dl) |l2| {
            foto(ctx, l2, uid, a, r);
            const hb = d.hit(ctx, ids + 200 + i, r);
            qa.mark(r, "profile-history-avatar:{d}", .{i});
            var tb: [160]u8 = undefined;
            var db: [64]u8 = undefined;
            var rb: [120]u8 = undefined;
            d.tip(ctx, r, i18n.fmt(&tb, "{s} até {s}", "{s} until {s}", .{ rotulo(ctx, &rb, a), dataCurta(&db, a.ate_s) }), hb.hovered);
            if (hb.clicked) {
                var ub: [256]u8 = undefined;
                const url = fotoUrl(&ub, uid, a);
                // A mesma foto em tamanho cheio (o pedido de 128 vira 1024).
                var fb: [300]u8 = undefined;
                const cheia = if (std.mem.endsWith(u8, url, "size=128")) std.fmt.bufPrint(&fb, "{s}1024", .{url[0 .. url.len - 3]}) catch url else url;
                @import("attachments.zig").openOriginal(ctx, cheia, i18n.tr("foto antiga", "old picture"), 1024, 1024);
            }
        }
        px += tam + 6;
    }
    return if (tem) y + tam + 8 else y;
}

/// "Quem já se chamou…": procura em todos os nomes antigos guardados (numa thread).
fn buscaNomes(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: f32, y_in: f32, wd: f32, gid: Id, ids: usize) f32 {
    const fam = ctx.ui;
    var y = y_in;
    if (dl) |l2| d.text(l2, fam.get(.bold), 12, x, y, ctx.col(.muted), i18n.tr("QUEM JÁ SE CHAMOU…", "WHO USED TO BE CALLED…"));
    y += 19;
    const ir: d.Rect = .{ .x = x, .y = y, .w = wd, .h = 34 };
    if (dl) |l2| {
        qa.mark(ir, "profile-history-search", .{});
        const enter = forum.textInput(ctx, l2, ir, "##hist-busca", i18n.trZ("Um nome antigo (Enter)", "An old name (Enter)").ptr, &busca_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
        const texto = std.mem.trim(u8, std.mem.sliceTo(&busca_buf, 0), " ");
        if (enter and texto.len >= 2) achados_req = dados.pedirBusca(texto);
    }
    y += 34 + 8;
    receber();
    const res = achados orelse return y;
    if (res.req != achados_req) return y;
    if (res.achados.len == 0) {
        if (dl) |l2| _ = d.textClipped(l2, fam.get(.regular), 13, x, y, ctx.col(.muted), i18n.tr("Ninguém que este app viu usou esse nome.", "Nobody this app saw used that name."), wd);
        return y + 13 + 12;
    }
    for (res.achados[0..@min(res.achados.len, 12)], 0..) |a, i| {
        const r: d.Rect = .{ .x = x - 4, .y = y, .w = wd + 8, .h = 40 };
        if (dl) |l2| {
            const hb = d.hit(ctx, ids + 300 + i, r);
            qa.mark(r, "profile-history-found:{d}", .{a.user});
            if (hb.hovered) d.rect(l2, r, ctx.col(.hover), @max(ctx.th.radius - 2, 3));
            w.avatarIn(ctx, l2, gid, x + 14, y + 20, 26, a.user, .circle, null, 1);
            const agora = ctx.store.nameIn(gid, a.user) orelse if (ctx.store.user(a.user)) |u| u.name else "?";
            _ = d.textClipped(l2, fam.get(.semibold), 13.5, x + 34, y + 3, ctx.col(.text), agora, wd - 38);
            var sb: [300]u8 = undefined;
            var db: [64]u8 = undefined;
            const pre: []const u8 = if (a.campo == .usuario) "@" else "";
            const sub = i18n.fmt(&sb, "era “{s}{s}” até {s}", "was “{s}{s}” until {s}", .{ pre, d.utf8Prefix(a.valor, 64), dataCurta(&db, a.ate_s) });
            _ = d.textClipped(l2, fam.get(.regular), 12, x + 34, y + 21, ctx.col(.muted), sub, wd - 38);
            if (hb.clicked and ctx.store.user(a.user) != null) ctx.popup(.{ .profile_full = .{ .user = a.user, .guild = gid } });
        }
        y += 42;
    }
    return y + 4;
}

// --- Histórico da call --------------------------------------------------------------------

/// "Histórico da call" no menu de um canal de voz (só com a opção ligada).
pub fn temCalls(ctx: *const d.Ctx, ch: Id) bool {
    if (!ctx.st.settings.call_history) return false;
    const cs = ctx.store.channel(ch) orelse return false;
    return cs.info.kind == .voice and cs.info.guild != 0;
}

pub fn abrirCalls(ctx: *d.Ctx, ch: Id) void {
    ctx.popup(.{ .historicos = .{ .kind = .calls, .id = ch } });
    if (calls) |*o| o.deinit();
    calls = null;
    calls_canal = ch;
    calls_req = dados.pedirCalls(ch, ctx.now_ms);
    receber();
}

pub fn draw(ctx: *d.Ctx, kind: state.HistoricoKind, id: Id) void {
    switch (kind) {
        .calls => drawCalls(ctx, id),
        .mensagens => drawMensagens(ctx, id),
    }
}

/// A lista da tela: as abertas agora (ao vivo) e as que já fecharam, juntas.
var lista: std.ArrayList(hc.Sessao) = .empty;
var blocos: std.ArrayList(hc.Bloco) = .empty;

fn montarLista(ctx: *d.Ctx, ch: Id) void {
    lista.clearRetainingCapacity();
    blocos.clearRetainingCapacity();
    const agora = @divTrunc(ctx.now_ms, 1000);
    var it = dados.abertas.por_pessoa.iterator();
    while (it.next()) |kv| {
        const a = kv.value_ptr.*;
        if (a.channel != ch) continue;
        lista.append(alloc, .{ .channel = ch, .guild = a.guild, .user = kv.key_ptr[0], .entrou_s = a.desde_s, .saiu_s = @max(agora, a.desde_s), .flags = a.flags | hc.ao_vivo }) catch {};
    }
    if (calls) |r| if (r.canal == ch) lista.appendSlice(alloc, r.sessoes) catch {};
    hc.agrupar(alloc, lista.items, &blocos) catch {};
}

const row_h: f32 = 38;
const dia_h: f32 = 34;
const bloco_h: f32 = 30;

fn diaTexto(buf: []u8, ctx: *const d.Ctx, unix_s: i64) []const u8 {
    const t = w.localTime(unix_s);
    const hoje = w.localTime(@divTrunc(ctx.now_ms, 1000)).day_index;
    if (t.day_index == hoje) return i18n.tr("Hoje", "Today");
    if (t.day_index == hoje - 1) return i18n.tr("Ontem", "Yesterday");
    return w.dateLong(buf, t.day, t.month, t.year);
}

fn duracaoTexto(buf: []u8, s: i64) []const u8 {
    return @import("tempo_fala.zig").duracaoText(buf, s * 1000);
}

fn drawCalls(ctx: *d.Ctx, ch: Id) void {
    receber();
    const cs = ctx.store.channel(ch) orelse return popup.close(ctx);
    const r = forum.dialogRect(ctx, 520, 620);
    const dl = popup.beginWindow("##hist-calls", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "call-history", .{});
    var sb: [200]u8 = undefined;
    const sub = i18n.fmt(&sb, "{s} · só o que este app viu enquanto estava aberto", "{s} · only what this app saw while it was open", .{d.utf8Prefix(cs.info.name, 48)});
    const top = moldura.dialogo(ctx, dl, r, .{ .icone = .tempo, .titulo = i18n.tr("Histórico da call", "Call history"), .sub = sub, .fechar = .{ .id = id_base + 1, .marca = "call-history-close" } });
    if (top.fechou) return popup.close(ctx);
    const body: d.Rect = .{ .x = r.x + 1, .y = top.y, .w = r.w - 2, .h = r.bottom() - top.y - 8 };
    const fam = ctx.ui;
    if (!ctx.st.settings.call_history) return mensagem(ctx, dl, body, i18n.tr("O histórico de calls está desligado (Configurações → Privacidade).", "Call history is off (Settings → Privacy)."));
    montarLista(ctx, ch);
    // As durações de quem está na call andam.
    if (dados.abertas.count() > 0) anim.every(30_000);
    if (blocos.items.len == 0) {
        const t = if (calls == null and calls_req != 0) i18n.tr("Lendo…", "Reading…") else i18n.tr("Nada ainda. Aparece aqui quem entrar e sair deste canal com o app aberto.", "Nothing yet. People who join and leave this channel while the app is open show up here.");
        return mensagem(ctx, dl, body, t);
    }
    const bdl = d.beginRegion(ctx, "##hist-calls-body", body, 0);
    popup.track(bdl);
    ctx.dl = bdl;
    defer ctx.dl = dl;
    const x = body.x + moldura.pad;
    const wd = body.w - moldura.pad * 2 - 8;
    var y = c.ImGui_GetCursorScreenPos().y + 4;
    var ultimo_dia: i64 = std.math.minInt(i64);
    const visivel = struct {
        fn f(b: d.Rect, yy: f32, h: f32) bool {
            return yy + h >= b.y - 60 and yy <= b.bottom() + 60;
        }
    }.f;
    for (blocos.items, 0..) |b, bi| {
        const dia = w.localTime(b.inicio_s).day_index;
        if (dia != ultimo_dia) {
            ultimo_dia = dia;
            if (visivel(body, y, dia_h)) {
                var db: [64]u8 = undefined;
                d.text(bdl, fam.get(.bold), 12.5, x, y + 12, ctx.col(.muted), diaTexto(&db, ctx, b.inicio_s));
            }
            y += dia_h;
        }
        var vivo = false;
        for (lista.items[b.primeira..][0..b.n]) |s| vivo = vivo or s.flags & hc.ao_vivo != 0;
        if (visivel(body, y, bloco_h)) {
            var hb1: [16]u8 = undefined;
            var hb2: [16]u8 = undefined;
            var tb: [32]u8 = undefined;
            var lb: [120]u8 = undefined;
            const fim = if (vivo) i18n.tr("agora", "now") else w.clock(&hb2, b.fim_s);
            const linha = i18n.fmt(&lb, "{s} – {s} · {s}", "{s} – {s} · {s}", .{ w.clock(&hb1, b.inicio_s), fim, duracaoTexto(&tb, b.fim_s - b.inicio_s) });
            const br: d.Rect = .{ .x = x, .y = y + 2, .w = wd, .h = bloco_h - 6 };
            d.rect(bdl, br, ctx.col(.elevated).alpha(0.6), @max(ctx.th.radius - 2, 3));
            if (vivo) d.circle(bdl, br.x + 10, d.centerY(br, 0), 3.5, ctx.col(.online));
            _ = d.textClipped(bdl, fam.get(.semibold), 13, br.x + (if (vivo) @as(f32, 20) else 10), d.centerY(br, 13), ctx.col(.text), linha, br.w - 24);
            qa.mark(br, "call-history-block:{d}", .{bi});
        }
        y += bloco_h;
        for (lista.items[b.primeira..][0..b.n]) |*s| {
            if (visivel(body, y, row_h)) linhaSessao(ctx, bdl, s, x, y, wd);
            y += row_h;
        }
        y += 6;
    }
    if (dados.callsCheio()) {
        _ = d.textClipped(bdl, fam.get(.regular), 12, x, y + 4, ctx.col(.faint), i18n.tr("O histórico deste mês chegou ao limite: as próximas calls entram no mês que vem.", "This month's history is full: new calls go in from next month."), wd);
        y += 24;
    }
    d.endRegion(ctx, y + 8, body.x);
}

fn linhaSessao(ctx: *d.Ctx, dl: *c.ImDrawList, s: *const hc.Sessao, x: f32, y: f32, wd: f32) void {
    const fam = ctx.ui;
    const r: d.Rect = .{ .x = x, .y = y, .w = wd, .h = row_h - 4 };
    const hb = d.hit(ctx, @truncate(s.user ^ @as(u64, @bitCast(s.entrou_s))), r);
    if (hb.hovered) d.rect(dl, r, ctx.col(.hover), @max(ctx.th.radius - 2, 3));
    qa.mark(r, "call-history-row:{d}", .{s.user});
    const vivo = s.flags & hc.ao_vivo != 0;
    const cx = x + 18;
    const cy = r.y + r.h / 2;
    if (vivo or s.avatar.len == 0) w.avatarIn(ctx, dl, s.guild, cx, cy, 24, s.user, .circle, null, 1) else {
        var ub: [256]u8 = undefined;
        const ar: d.Rect = .{ .x = cx - 12, .y = cy - 12, .w = 24, .h = 24 };
        if (!w.picture(ctx, dl, w.cdnUrl(&ub, .avatar, s.user, s.avatar), ar, 12, 1)) w.avatarIn(ctx, dl, s.guild, cx, cy, 24, s.user, .circle, null, 1);
    }
    const nome = if (vivo or s.nome.len == 0) ctx.store.nameIn(s.guild, s.user) orelse s.nome else s.nome;
    const me = s.user == ctx.store.me;
    // Horas e duração à direita.
    var tb: [32]u8 = undefined;
    const dur = duracaoTexto(&tb, s.duracao());
    const dw = d.width(fam.get(.medium), 12.5, dur);
    d.text(dl, fam.get(.medium), 12.5, r.right() - dw - 6, d.centerY(r, 12.5), ctx.col(.muted), dur);
    var h1: [16]u8 = undefined;
    var h2: [16]u8 = undefined;
    var hb2: [64]u8 = undefined;
    const ini_pre: []const u8 = if (s.flags & hc.ja_estava != 0) "≤ " else "";
    const fim = if (vivo) i18n.tr("agora", "now") else w.clock(&h2, s.saiu_s);
    const horas = std.fmt.bufPrint(&hb2, "{s}{s} – {s}", .{ ini_pre, w.clock(&h1, s.entrou_s), fim }) catch "";
    const hw = d.width(fam.get(.regular), 12.5, horas);
    const hx = r.right() - dw - 18 - hw;
    d.text(dl, fam.get(.regular), 12.5, hx, d.centerY(r, 12.5), ctx.col(.faint), horas);
    const nx = x + 36;
    const nw = d.textClipped(dl, fam.get(if (me) .semibold else .medium), 13.5, nx, d.centerY(r, 13.5), if (vivo) ctx.col(.text) else ctx.col(.text).mix(ctx.col(.muted), 0.15), nome, @max(hx - nx - 8, 20));
    // A marca do que é aproximado, ao lado do nome.
    const marca: []const u8 = if (vivo) i18n.tr("na call", "in the call") else if (s.flags & hc.aberta_ao_sair != 0) i18n.tr("o app fechou", "app closed") else if (s.flags & hc.aproximado != 0) i18n.tr("saída aproximada", "approx. leave") else if (s.flags & hc.ja_estava != 0) i18n.tr("já estava", "already there") else "";
    if (marca.len > 0 and nx + nw + 10 + d.width(fam.get(.regular), 11.5, marca) < hx - 6) {
        d.text(dl, fam.get(.regular), 11.5, nx + nw + 10, d.centerY(r, 11.5), if (vivo) ctx.col(.online) else ctx.col(.faint), marca);
    }
    const tip = if (s.flags & hc.ja_estava != 0)
        i18n.tr("Já estava na call quando o app viu: a entrada é aproximada.", "Was already in the call when the app saw it: the join time is approximate.")
    else if (s.flags & hc.aberta_ao_sair != 0)
        i18n.tr("Ainda estava na call quando o app fechou: a saída é a hora em que ele fechou.", "Was still in the call when the app closed: the leave time is when it closed.")
    else if (s.flags & hc.aproximado != 0)
        i18n.tr("Saiu com o app desconectado: a saída é quando ele percebeu.", "Left while the app was disconnected: the leave time is when it noticed.")
    else
        nome;
    d.tip(ctx, r, tip, hb.hovered);
    if (hb.clicked and ctx.store.user(s.user) != null) ctx.popup(.{ .profile = .{ .user = s.user, .x = r.right() - 200, .y = r.y, .guild = s.guild } });
}

fn mensagem(ctx: *d.Ctx, dl: *c.ImDrawList, body: d.Rect, t: []const u8) void {
    const fam = ctx.ui;
    _ = inbox.wrapText(dl, fam.get(.medium), 13.5, body.x + moldura.pad, body.y + 14, body.w - moldura.pad * 2, t, 4, ctx.col(.muted));
    qa.mark(body, "history-empty", .{});
}

// --- Mensagens em todos os servidores -----------------------------------------------------

var busca_p: bp.Busca = .{};
var msg_user: Id = 0;
var msg_iniciada = false;
var msg_aberta_ms: i64 = 0;

pub fn temMensagens(ctx: *const d.Ctx, uid: Id) bool {
    const u = ctx.store.user(uid) orelse return false;
    return !u.webhook;
}

pub fn abrirMensagens(ctx: *d.Ctx, uid: Id) void {
    ctx.popup(.{ .historicos = .{ .kind = .mensagens, .id = uid } });
    msg_aberta_ms = ctx.now_ms;
    // A mesma pessoa de novo: o que já veio continua (e a busca segue de onde parou).
    if (uid == msg_user and msg_iniciada) return;
    busca_p.deinit(alloc);
    msg_user = uid;
    msg_iniciada = false;
    if (uid != ctx.store.me) ctx.act(.{ .want_profile = .{ .user = uid, .guild = 0 } });
}

/// Os pedidos daqui são da busca da pessoa (app.zig entrega a resposta).
pub fn ownsSearch(req: u32) bool {
    return bp.owns(req);
}

/// A resposta da busca (da thread da interface): os textos do evento saem aqui.
pub fn deliverSearch(r: ev.SearchResults) void {
    defer {
        for (r.hits) |h| {
            alloc.free(h.author_name);
            alloc.free(h.content);
            alloc.free(h.files);
        }
        if (r.hits.len > 0) alloc.free(r.hits);
    }
    _ = busca_p.entregar(alloc, r, anim.now_ms) catch {};
}

/// Os lugares: os servidores em comum (do perfil; sem ele, onde a pessoa é membro conhecido)
/// e a DM com ela. Para a nossa conta, todos os servidores.
fn iniciar(ctx: *d.Ctx, uid: Id) bool {
    var alvos: std.ArrayList(bp.Alvo) = .empty;
    defer alvos.deinit(alloc);
    const me = uid == ctx.store.me;
    const pf = ctx.store.profile(uid, 0);
    if (!me and pf == null and ctx.now_ms - msg_aberta_ms < 6000) return false;
    if (me) {
        for (ctx.store.guilds.items) |g| alvos.append(alloc, .{ .guild = g.id }) catch {};
    } else if (pf) |p| {
        for (p.mutual_guilds) |g| if (ctx.store.guild(g) != null) alvos.append(alloc, .{ .guild = g }) catch {};
    } else {
        for (ctx.store.guilds.items) |g| if (ctx.store.memberInfo(g.id, uid) != null) alvos.append(alloc, .{ .guild = g.id }) catch {};
    }
    if (!me) for (ctx.store.channelsOf(0)) |ch| if (ctx.store.channel(ch)) |cs| if (!cs.info.group and cs.info.recipient == uid) {
        alvos.append(alloc, .{ .guild = 0, .channel = ch }) catch {};
        break;
    };
    busca_p.iniciar(alloc, uid, alvos.items) catch return false;
    return true;
}

/// Pede a próxima página quando é a hora (só com a tela aberta).
fn andar(ctx: *d.Ctx) void {
    if (ctx.store.connection != .ready and !ctx.store.demo) return;
    if (busca_p.proximoPedido(ctx.now_ms)) |p| {
        var pb: [200]u8 = undefined;
        const q = bp.Busca.params(&pb, busca_p.user, p.max_id);
        const params = alloc.dupe(u8, q) catch return;
        ctx.act(.{ .search_messages = .{ .req = p.req, .guild = p.guild, .channel = p.channel, .params = params, .paced = true } });
    }
    if (busca_p.andando()) {
        anim.atClock(@max(busca_p.proximo_ms, ctx.now_ms + 200));
        anim.every(1000);
    }
}

fn drawMensagens(ctx: *d.Ctx, uid: Id) void {
    const u = ctx.store.user(uid) orelse return popup.close(ctx);
    if (uid != msg_user) {
        // Aberto por outro caminho (o QA, um popup trocado): começa para esta pessoa.
        abrirMensagens(ctx, uid);
    }
    if (!msg_iniciada) msg_iniciada = iniciar(ctx, uid);
    if (msg_iniciada) andar(ctx) else anim.every(500);
    const r = forum.dialogRect(ctx, 600, 660);
    const dl = popup.beginWindow("##hist-msgs", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "person-messages", .{});
    var tb: [160]u8 = undefined;
    const titulo = i18n.fmt(&tb, "Mensagens de {s}", "Messages from {s}", .{d.utf8Prefix(u.name, 40)});
    const top = moldura.dialogo(ctx, dl, r, .{ .icone = .busca, .titulo = titulo, .sub = i18n.tr("Nos servidores em comum e na DM · pela busca do Discord, um lugar de cada vez", "In mutual servers and your DM · through Discord's search, one place at a time"), .fechar = .{ .id = id_base + 2, .marca = "person-messages-close" } });
    if (top.fechou) return popup.close(ctx);
    const fam = ctx.ui;
    const x = r.x + moldura.pad;
    const wd = r.w - moldura.pad * 2;
    // A linha de como está a busca.
    var sb: [200]u8 = undefined;
    const n_alvos = busca_p.alvos.items.len;
    var feitos: usize = 0;
    var proibidos: usize = 0;
    for (busca_p.alvos.items) |a| switch (a.estado) {
        .fim, .pronto, .falhou => feitos += 1,
        .proibido => {
            feitos += 1;
            proibidos += 1;
        },
        else => {},
    };
    const status = if (!msg_iniciada)
        i18n.tr("Procurando os servidores em comum…", "Looking up mutual servers…")
    else if (n_alvos == 0)
        i18n.tr("Nenhum servidor em comum nem DM para buscar.", "No mutual servers or DM to search.")
    else if (busca_p.indexando()) |a| blk: {
        const nome = if (a.guild != 0) (if (ctx.store.guild(a.guild)) |g| d.utf8Prefix(g.name, 40) else "?") else i18n.tr("a DM", "the DM");
        break :blk i18n.fmt(&sb, "O Discord está preparando a busca em {s} ({d} prontas); tenta de novo sozinho.", "Discord is preparing search in {s} ({d} ready); it retries on its own.", .{ nome, a.indexadas });
    } else if (busca_p.primeiras() > 0)
        i18n.fmt(&sb, "Buscando: {d} de {d} lugares…", "Searching: {d} of {d} places…", .{ feitos, n_alvos })
    else if (proibidos > 0)
        i18n.fmt(&sb, "{d} mensagens · {d} lugares não deixam buscar", "{d} messages · {d} places don't allow search", .{ busca_p.resultados.items.len, proibidos })
    else
        i18n.fmt(&sb, "{d} mensagens encontradas", "{d} messages found", .{busca_p.resultados.items.len});
    _ = d.textClipped(dl, fam.get(.regular), 12.5, x, top.y, ctx.col(.muted), status, wd);
    qa.mark(.{ .x = x, .y = top.y, .w = wd, .h = 18 }, "person-messages-status", .{});
    const body: d.Rect = .{ .x = r.x + 1, .y = top.y + 24, .w = r.w - 2, .h = r.bottom() - top.y - 32 };
    if (msg_iniciada and busca_p.resultados.items.len == 0 and !busca_p.andando()) return mensagem(ctx, dl, body, i18n.tr("Nada encontrado nos lugares em que dá para buscar.", "Nothing found in the places that can be searched."));
    const bdl = d.beginRegion(ctx, "##hist-msgs-body", body, 0);
    popup.track(bdl);
    ctx.dl = bdl;
    defer ctx.dl = dl;
    const lx = body.x + moldura.pad;
    const lw = body.w - moldura.pad * 2 - 8;
    var y = c.ImGui_GetCursorScreenPos().y + 2;
    const msg_h: f32 = 64;
    for (busca_p.resultados.items, 0..) |m, i| {
        if (y + msg_h >= body.y - 80 and y <= body.bottom() + 80) linhaMensagem(ctx, bdl, m, i, lx, y, lw);
        y += msg_h;
    }
    if (busca_p.andando()) {
        w.typingDots(bdl, lx + lw / 2 - 7, y + 16, ctx.col(.muted), ctx.now_ms);
        y += 36;
    }
    // Chegou ao fim da lista: a próxima página.
    if (c.ImGui_GetScrollY() >= c.ImGui_GetScrollMaxY() - 120) busca_p.querendo_mais = true;
    d.endRegion(ctx, y + 8, body.x);
}

fn linhaMensagem(ctx: *d.Ctx, dl: *c.ImDrawList, m: bp.Resultado, i: usize, x: f32, y: f32, wd: f32) void {
    const fam = ctx.ui;
    const r: d.Rect = .{ .x = x - 6, .y = y, .w = wd + 12, .h = 60 };
    const hb = d.hit(ctx, id_base + 0x100 + i, r);
    qa.mark(r, "person-message:{d}", .{m.id});
    if (hb.hovered) d.rect(dl, r, ctx.col(.hover), @max(ctx.th.radius - 2, 3));
    // O ícone do servidor (ou, na DM, a foto da pessoa).
    const ir: d.Rect = .{ .x = x, .y = y + 8, .w = 32, .h = 32 };
    if (m.guild != 0) {
        var ib: [200]u8 = undefined;
        const g = ctx.store.guild(m.guild);
        const url = if (g) |gg| if (gg.icon) |ic| w.cdnUrl(&ib, .guild, m.guild, ic) else "" else "";
        if (!w.picture(ctx, dl, url, ir, 8, 1)) {
            d.rect(dl, ir, ctx.col(.elevated), 8);
            if (g) |gg| {
                const ac = d.utf8Prefix(gg.acronym, 3);
                d.text(dl, fam.get(.semibold), 11, ir.x + (ir.w - d.width(fam.get(.semibold), 11, ac)) / 2, d.centerY(ir, 11), ctx.col(.text), ac);
            }
        }
    } else w.avatar(ctx, dl, ir.x + 16, ir.y + 16, 32, busca_p.user, .circle, null, 1);
    const tx = x + 44;
    const tw = wd - 44;
    var lb: [200]u8 = undefined;
    const canal = if (ctx.store.channel(m.channel)) |cs| d.utf8Prefix(cs.info.name, 40) else "?";
    const onde = if (m.guild != 0)
        i18n.fmt(&lb, "#{s} · {s}", "#{s} · {s}", .{ canal, if (ctx.store.guild(m.guild)) |g| d.utf8Prefix(g.name, 40) else "?" })
    else
        i18n.tr("Mensagem direta", "Direct message");
    var db: [64]u8 = undefined;
    const quando = w.dayLabel(&db, @divTrunc(types.snowflakeTime(m.id), 1000));
    const qw = d.width(fam.get(.regular), 12, quando);
    d.text(dl, fam.get(.regular), 12, r.right() - 6 - qw, y + 8, ctx.col(.faint), quando);
    _ = d.textClipped(dl, fam.get(.semibold), 13, tx, y + 7, ctx.col(.muted), onde, tw - qw - 12);
    const corpo = if (m.content.len > 0) m.content else if (m.files.len > 0) m.files else i18n.tr("(sem texto)", "(no text)");
    _ = inbox.wrapText(dl, fam.get(.regular), 13.5, tx, y + 26, tw, corpo, 2, ctx.col(.text));
    d.tip(ctx, r, i18n.tr("Ir para a mensagem", "Jump to message"), hb.hovered);
    if (hb.clicked) {
        ctx.act(.{ .open_message = .{ .channel = m.channel, .id = m.id } });
        popup.close(ctx);
    }
}
