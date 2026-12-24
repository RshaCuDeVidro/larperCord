//! "Gravar vozes", na mesa de som: cada pessoa da call com a onda da voz dela ao vivo, os
//! botões de salvar os últimos segundos e o de gravar. O trecho vira um som da mesa, na pasta
//! "Vozes", e abre no editor. Vem desligado, e quem liga é a própria aba. O que ainda não foi
//! salvo fica só na memória e some ao sair da call. O som é de net/voz_memoria.zig.
//! Ids de `d.hit`: 0x2D200 a 0x2D2FF.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const widgets = @import("widgets.zig");
const pecas = @import("mesa_pecas.zig");
const popup = @import("popup.zig");
const movimento = @import("movimento.zig");
const ui = @import("mesa_som.zig");
const core = @import("../core/voz_memoria.zig");
const mesa = @import("../core/mesa_som.zig");
const mem = @import("../net/voz_memoria.zig");
const Id = @import("../core/types.zig").Id;

const id_base: usize = 0x2D200;
const pad: f32 = 16;
const cartao_h: f32 = 112;
const espaco: f32 = 8;
/// Quanto a onda mostra.
const onda_ms = 30_000;
const trechos = [_]u32{ 5, 15, 30 };

const Gravando = struct { user: Id, desde: i64 };
var gravando: ?Gravando = null;
/// A call de onde veio o que está guardado.
var call: Id = 0;
var rolagem: f32 = 0;
/// O nome do som que está sendo montado.
var nome_buf: [mesa.name_max]u8 = undefined;
var nome_len: usize = 0;

pub fn ativa(user: Id) bool {
    return if (gravando) |g| g.user == user else false;
}

fn nomeDe(ctx: *d.Ctx, user: Id) []const u8 {
    const g = if (ctx.st.voice) |v| (if (ctx.store.channel(v)) |cs| cs.info.guild else 0) else 0;
    return ctx.store.nameIn(g, user) orelse i18n.tr("Alguém", "Someone");
}

/// A cada quadro (ui/mesa_som.zig `cuidar`).
pub fn cuidar(ctx: *d.Ctx) void {
    const s = &ctx.st.settings;
    const on = s.voice_soundboard and s.soundboard_record;
    mem.ligado.store(on and ctx.st.voice != null, .monotonic);
    const agora = ctx.st.voice orelse 0;
    if (agora != call or (!on and call != 0)) {
        // Saiu no meio de uma gravação: o que já tinha não se perde.
        if (gravando != null) parar(ctx);
        mem.limpar();
        call = if (on) agora else 0;
    }
    if (gravando) |g| {
        anim.every(200);
        if (ctx.now_ms - g.desde >= core.max_ms) parar(ctx);
    }
    var ab: [mesa.file_max]u8 = undefined;
    var ms: u32 = 0;
    if (mem.ocupado()) anim.every(50);
    const arquivo = mem.colher(&ab, &ms) orelse return;
    if (ms == 0) return ctx.st.showToast(ctx.now_ms, true, "não consegui salvar a gravação", "couldn't save the recording", .{});
    const id = ui.porPronto(ctx, nome_buf[0..nome_len], arquivo, ms, i18n.tr("Vozes", "Voices")) orelse return;
    // Com a mesa aberta, o som novo já abre para cortar e pôr efeito.
    if (ui.painel.aberto(ui.frameAgora())) @import("mesa_editor.zig").abrir(id) else ctx.st.showToast(ctx.now_ms, false, "salvo na mesa de som: {s}", "saved to the soundboard: {s}", .{nome_buf[0..nome_len]});
}

fn salvar(ctx: *d.Ctx, user: Id, de: mem.De) void {
    if (ui.cheia()) return ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
    const nome = d.utf8Prefix(nomeDe(ctx, user), 40);
    var fb: [mesa.file_max]u8 = undefined;
    const arquivo = ui.arquivoLivre(&fb, "voz.wav");
    mem.pedir(user, de, arquivo) catch |e| return switch (e) {
        error.Ocupado => ctx.st.showToast(ctx.now_ms, true, "ainda estou salvando a outra", "still saving the other one", .{}),
        error.Vazio => ctx.st.showToast(ctx.now_ms, true, "{s} ainda não falou nada", "{s} hasn't said anything yet", .{nome}),
        error.SemMemoria => ctx.st.showToast(ctx.now_ms, true, "sem memória para salvar a gravação", "out of memory saving the recording", .{}),
    };
    @memcpy(nome_buf[0..nome.len], nome);
    nome_len = nome.len;
}

pub fn comecar(ctx: *d.Ctx, user: Id) void {
    if (gravando != null) parar(ctx);
    gravando = .{ .user = user, .desde = ctx.now_ms };
}

fn parar(ctx: *d.Ctx) void {
    const g = gravando orelse return;
    gravando = null;
    salvar(ctx, g.user, .{ .desde = g.desde });
}

/// A aba da mesa.
pub fn conteudo(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect) void {
    const s = &ctx.st.settings;
    if (!s.soundboard_record) return convite(ctx, dl, area);
    // Quem está na call, e quem já saiu mas ainda tem voz guardada.
    var ids: [64]Id = undefined;
    var n: usize = 0;
    if (ctx.st.voice) |v| if (ctx.store.channel(v)) |cs| {
        for (cs.voice_members.items) |u| if (u != ctx.store.me and n < ids.len) {
            ids[n] = u;
            n += 1;
        };
    };
    var qb: [mem.max_pessoas]Id = undefined;
    for (mem.quem(&qb)) |u| if (n < ids.len and std.mem.indexOfScalar(Id, ids[0..n], u) == null) {
        ids[n] = u;
        n += 1;
    };
    // O pé: o que acontece com o que não foi salvo, e o desligar.
    const pe: d.Rect = .{ .x = area.x + pad, .y = area.bottom() - 28, .w = area.w - 2 * pad, .h = 28 };
    const des = i18n.tr("Desativar", "Turn off");
    const dw = pecas.larguraChip(ctx, des);
    const dr: d.Rect = .{ .x = pe.right() - dw, .y = pe.y + 1, .w = dw, .h = 26 };
    _ = d.textClipped(dl, ctx.ui.get(.regular), 12, pe.x, d.centerY(pe, 12), ctx.col(.faint), i18n.tr("Fica só na memória e some quando você sai da call.", "Kept only in memory, gone when you leave the call."), dr.x - pe.x - 10);
    qa.mark(dr, "voice-rec-off", .{});
    if (pecas.chip(ctx, dl, id_base, dr, des, false).clicked) {
        s.soundboard_record = false;
        return ctx.act(.save_settings);
    }
    const lista: d.Rect = .{ .x = area.x, .y = area.y, .w = area.w, .h = pe.y - area.y - 8 };
    if (n == 0) {
        _ = @import("moldura.zig").vazio(ctx, dl, lista, .{
            .icone = .mesa,
            .titulo = if (ctx.st.voice == null) i18n.tr("Entre numa call", "Join a call") else i18n.tr("Só você na call", "Just you in the call"),
            .texto = i18n.tr("Quem estiver com você aparece aqui, com a voz pronta para virar som.", "Whoever is with you shows up here, their voice ready to become a sound."),
        });
        return;
    }
    const total = @as(f32, @floatFromInt(n)) * (cartao_h + espaco) - espaco;
    if (ctx.hovering(lista) and ctx.io.*.MouseWheel != 0) rolagem -= ctx.io.*.MouseWheel * 50;
    rolagem = std.math.clamp(rolagem, 0, @max(total - lista.h, 0));
    c.ImDrawList_PushClipRect(dl, d.v(lista.x, lista.y), d.v(lista.right(), lista.bottom()), true);
    defer c.ImDrawList_PopClipRect(dl);
    for (ids[0..n], 0..) |u, i| {
        const r: d.Rect = .{ .x = lista.x + pad, .y = lista.y - rolagem + @as(f32, @floatFromInt(i)) * (cartao_h + espaco), .w = lista.w - 2 * pad, .h = cartao_h };
        if (r.bottom() < lista.y or r.y > lista.bottom()) continue;
        cartao(ctx, dl, r, lista, u, i);
    }
    anim.every(if (anim.on(.voz)) 66 else 250);
}

fn cartao(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, lista: d.Rect, user: Id, i: usize) void {
    const rec = ativa(user);
    const vermelho = ctx.col(.danger);
    const rad = @min(ctx.th.radius, 12);
    const ids = id_base + 8 + i * 4;
    d.rect(dl, r, ctx.col(.elevated).mix(if (rec) vermelho else ctx.col(.text), if (rec) 0.07 else 0.03), rad);
    d.border(dl, r, if (rec) vermelho.alpha(0.6) else ctx.col(.border), rad, 1);
    qa.mark(r, "voice-rec:{d}", .{i});

    // Quem é.
    const cx = r.x + 32;
    const cy = r.y + 31;
    if (ctx.store.isSpeaking(user, ctx.now_ms)) movimento.speakingRing(dl, cx, cy, 19, 2, ctx.col(.online), movimento.speakingPulse(ctx, user, 66));
    widgets.avatar(ctx, dl, cx, cy, 36, user, .circle, null, 1);

    // Gravar ou parar.
    var tb: [48]u8 = undefined;
    const rot = if (rec) blk: {
        const seg: u64 = @intCast(@max(ctx.now_ms - gravando.?.desde, 0) / 1000);
        break :blk i18n.fmt(&tb, "Parar  {d}:{d:0>2}", "Stop  {d}:{d:0>2}", .{ seg / 60, seg % 60 });
    } else i18n.tr("Gravar", "Record");
    const f = ctx.ui.get(.semibold);
    const bw = d.width(f, 13, rot) + 42;
    const br: d.Rect = .{ .x = r.right() - bw - 12, .y = cy - 15, .w = bw, .h = 30 };
    const alcance = visivel(br, lista);
    const hb = d.hit(ctx, ids, alcance);
    qa.mark(br, "voice-rec-btn:{d}", .{i});
    const br_rad: f32 = if (ctx.th.radius < 1) 0 else 15;
    d.rect(dl, br, if (rec) vermelho.alpha(if (hb.hovered) 1 else 0.85) else vermelho.alpha(if (hb.hovered) 0.24 else 0.13), br_rad);
    const tinta = if (rec) d.Rgba.white else ctx.col(.text);
    if (rec) {
        d.rect(dl, .{ .x = br.x + 13, .y = cy - 4.5, .w = 9, .h = 9 }, tinta, 2);
    } else d.circle(dl, br.x + 17.5, cy, 5, vermelho);
    d.text(dl, f, 13, br.x + 29, d.centerY(br, 13), tinta, rot);
    if (hb.clicked) if (rec) parar(ctx) else comecar(ctx, user);

    // Os trechos prontos, na linha da onda.
    var onda: [120]u8 = undefined;
    const tem = mem.ver(user, onda_ms, &onda);
    const linha_y = r.y + 64;
    var x = r.right() - 12;
    var aceso: u32 = 0;
    var k = trechos.len;
    while (k > 0) {
        k -= 1;
        var lb: [16]u8 = undefined;
        const lab = std.fmt.bufPrint(&lb, "{d} s", .{trechos[k]}) catch "";
        const w = pecas.larguraChip(ctx, lab);
        x -= w;
        const cr: d.Rect = .{ .x = x, .y = linha_y + 4, .w = w, .h = 28 };
        const ch = pecas.chip(ctx, dl, ids + 1 + k, visivelChip(cr, lista), lab, false);
        qa.mark(cr, "voice-rec-last:{d}:{d}", .{ i, trechos[k] });
        if (ch.hovered) aceso = trechos[k] * 1000;
        if (ch.clicked) salvar(ctx, user, .{ .ultimos = trechos[k] * 1000 });
        x -= 6;
    }

    const nx = cx + 28;
    const nw = br.x - nx - 10;
    _ = d.textClipped(dl, f, 14, nx, cy - 17, ctx.col(.text), nomeDe(ctx, user), nw);
    // Com o mouse num trecho, a linha diz o que o botão faz (uma dica cobriria o "Gravar").
    const sub = if (aceso > 0)
        i18n.fmt(&tb, "salvar os últimos {d} s", "save the last {d} s", .{aceso / 1000})
    else if (rec)
        i18n.tr("gravando…", "recording…")
    else if (tem == 0)
        i18n.tr("ainda não falou", "hasn't spoken yet")
    else
        i18n.fmt(&tb, "{d} s de fala guardados", "{d} s of speech kept", .{(tem + 999) / 1000});
    _ = d.textClipped(dl, ctx.ui.get(.regular), 12, nx, cy + 2, if (aceso > 0) ctx.col(.accent) else if (rec) vermelho else ctx.col(.muted), sub, nw);

    // A onda dos últimos 30 s: o mais novo na direita, e o trecho do botão embaixo do mouse aceso.
    const o: d.Rect = .{ .x = r.x + 14, .y = linha_y, .w = x - 6 - r.x - 14, .h = 36 };
    if (o.w < 40) return;
    const passo: f32 = 4;
    const barras = @min(@as(usize, @trunc(o.w / passo)), onda.len);
    for (0..barras) |b| {
        // Menos barras que níveis: o maior de cada grupo.
        const a = b * onda.len / barras;
        const z = @max((b + 1) * onda.len / barras, a + 1);
        var nv: u8 = 0;
        for (onda[a..z]) |v| nv = @max(nv, v);
        const h = @max(@as(f32, @floatFromInt(nv)) / 255 * o.h, 2);
        const atras = @as(u64, barras - b) * onda_ms / barras;
        const cor = if (aceso > 0) (if (atras <= aceso) ctx.col(.accent) else ctx.col(.faint).alpha(0.35)) else if (rec) vermelho else if (nv > 0) ctx.col(.accent).alpha(0.75) else ctx.col(.faint).alpha(0.35);
        const larg = o.w / @as(f32, @floatFromInt(barras));
        d.rect(dl, .{ .x = o.x + @as(f32, @floatFromInt(b)) * larg, .y = o.y + (o.h - h) / 2, .w = @max(larg - 2, 1.5), .h = h }, cor, if (ctx.th.radius < 1) 0 else 1.2);
    }
}

/// A parte clicável de um botão: nada fora da lista que rola.
fn visivel(r: d.Rect, lista: d.Rect) d.Rect {
    const y0 = @max(r.y, lista.y);
    return .{ .x = r.x, .y = y0, .w = r.w, .h = @max(@min(r.bottom(), lista.bottom()) - y0, 0) };
}
fn visivelChip(r: d.Rect, lista: d.Rect) d.Rect {
    // O chip desenha no próprio retângulo: escondido pela metade, some da lista de cliques.
    return if (r.y >= lista.y and r.bottom() <= lista.bottom()) r else .{ .x = r.x, .y = r.y, .w = r.w, .h = 0 };
}

/// Desligado: o que é, e o botão de ligar aqui mesmo.
fn convite(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect) void {
    const cx = area.x + area.w / 2;
    var y = area.y + @max((area.h - 250) / 2, 0);
    const vivo = anim.on(.voz);
    const t: f32 = if (vivo) @as(f32, @floatFromInt(@mod(ctx.now_ms, 1_000_000))) / 1000 else 0;
    if (vivo) anim.every(50);
    // Uma voz de mentira, só de enfeite, com o último pedaço aceso.
    const n = 41;
    for (0..n) |i| {
        const k: f32 = @floatFromInt(i);
        const meio = 1 - @abs(k - (n - 1) / 2) / ((n - 1) / 2);
        const h = 5 + 50 * meio * @abs(@sin(k * 0.9 + t * 1.6) * @cos(k * 0.37 - t));
        d.rect(dl, .{ .x = cx - n * 3 + k * 6, .y = y + 32 - h / 2, .w = 3.4, .h = h }, if (i >= 26) ctx.col(.accent) else ctx.col(.faint).alpha(0.4), if (ctx.th.radius < 1) 0 else 1.7);
    }
    y += 78;
    const tf = ctx.ui.get(.bold);
    const tit = i18n.tr("Grave a voz de quem está na call", "Record the voices in your call");
    const w = area.w - 2 * pad;
    const tw = @min(d.width(tf, 17, tit), w);
    _ = d.textClipped(dl, tf, 17, cx - tw / 2, y, ctx.col(.text), tit, w);
    y += 30;
    const lw = @min(w, 400);
    y += inbox.wrapText(dl, ctx.ui.get(.regular), 13, cx - lw / 2, y, lw, i18n.tr("Falaram algo bom demais? Salve os últimos 5, 15 ou 30 segundos de uma pessoa só, ou aperte Gravar. A voz vem separada das outras e vira um som da mesa, pronto para cortar e pôr efeito.", "Someone said something too good? Save the last 5, 15 or 30 seconds of just one person, or hit Record. Their voice comes apart from the others and becomes a sound, ready to trim and add effects."), 5, ctx.col(.muted));
    y += 18;
    const lab = i18n.tr("Ativar", "Turn on");
    const f = ctx.ui.get(.semibold);
    const bw = d.width(f, 14, lab) + 56;
    const br: d.Rect = .{ .x = cx - bw / 2, .y = y, .w = bw, .h = 36 };
    const hb = d.hit(ctx, id_base + 1, br);
    qa.mark(br, "voice-rec-on", .{});
    const ac = ctx.col(.accent);
    d.rect(dl, br, if (hb.hovered) ac.mix(ctx.col(.text), 0.15) else ac, if (ctx.th.radius < 1) 0 else 18);
    d.text(dl, f, 14, br.x + 28, d.centerY(br, 14), ctx.col(.bg), lab);
    if (hb.clicked) {
        ctx.st.settings.soundboard_record = true;
        ctx.act(.save_settings);
    }
}

/// Gravando com a mesa fechada: uma faixa em cima, com o tempo e o parar.
pub fn draw(ctx: *d.Ctx) void {
    const g = gravando orelse return;
    if (ctx.pip or ui.painel.aberto(ui.frameAgora())) return;
    var b: [200]u8 = undefined;
    const seg: u64 = @intCast(@max(ctx.now_ms - g.desde, 0) / 1000);
    const t = i18n.fmt(&b, "Gravando {s}  {d}:{d:0>2}", "Recording {s}  {d}:{d:0>2}", .{ d.utf8Prefix(nomeDe(ctx, g.user), 40), seg / 60, seg % 60 });
    const lab = i18n.tr("Parar e salvar", "Stop and save");
    const bw = inbox.buttonWidth(ctx, lab);
    const f = ctx.ui.get(.semibold);
    const w = @min(d.width(f, 13.5, t) + bw + 62, ctx.win.w - 24);
    // Embaixo da faixa do "ver como cargo", se ela estiver aberta.
    const y = ctx.win.y + @as(f32, if (ctx.store.ver_como != null) 100 else 56);
    const r: d.Rect = .{ .x = ctx.win.x + (ctx.win.w - w) / 2, .y = y, .w = w, .h = 38 };
    c.ImGui_SetNextWindowPos(d.v(r.x, r.y), 0);
    c.ImGui_SetNextWindowSize(d.v(r.w, r.h), 0);
    _ = c.ImGui_Begin("##gravando-voz", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoFocusOnAppearing);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved;
    qa.mark(r, "voice-rec-bar", .{});
    const rad: f32 = if (ctx.th.radius < 1) 0 else 19;
    d.rect(dl, r, ctx.col(.elevated).mix(ctx.col(.danger), 0.18).alpha(1), rad);
    d.border(dl, r, ctx.col(.danger).alpha(0.7), rad, 1);
    const pulso: f32 = if (anim.on(.voz)) 0.55 + 0.45 * @abs(@sin(@as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 500)) else 1;
    d.circle(dl, r.x + 20, r.y + 19, 5, ctx.col(.danger).alpha(pulso));
    const br: d.Rect = .{ .x = r.right() - bw - 6, .y = r.y + 5, .w = bw, .h = 28 };
    _ = d.textClipped(dl, f, 13.5, r.x + 34, d.centerY(r, 13.5), ctx.col(.text), t, br.x - r.x - 42);
    qa.mark(br, "voice-rec-stop", .{});
    if (inbox.button(ctx, dl, id_base + 2, br, lab, true)) parar(ctx);
}
