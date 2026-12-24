//! A mesa de sons do Discord na interface (core/sons_discord.zig): o seletor que abre
//! pelo botão da forma de onda na barra da call, com os sons padrão do Discord, os do
//! servidor da call e os dos outros servidores (com Nitro; sem, com o cadeado, e quem
//! responde é o Discord), uma busca, e o volume em Configurações → Voz. Um clique pede
//! ao Discord, que toca para todo mundo na call; a gente ouve quando o
//! VOICE_CHANNEL_EFFECT_SEND volta (app_voz_eventos.zig, net/sons_audio.zig).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const popup = @import("popup.zig");
const moldura = @import("moldura.zig");
const pick = @import("emoji_picker.zig");
const emoji_img = @import("emoji_img.zig");
const palco_ui = @import("palco.zig");
const pecas = @import("mesa_pecas.zig");
const types = @import("../core/types.zig");
const sons = @import("../core/sons_discord.zig");
const ve = @import("../core/voz_eventos.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

/// Ids de `d.hit` (grep 0x5A1B).
const id_panel: usize = 0x5A1B00;

var busca_buf: [64]u8 = @splat(0);
var rolagem: f32 = 0;

/// Abre o seletor e pede o que ainda falta: os padrão e os sons de cada servidor (op 31).
pub fn abrir(ctx: *d.Ctx, x: f32, y: f32) void {
    @memset(&busca_buf, 0);
    rolagem = 0;
    ctx.st.popup = .{ .sons_discord = .{ .x = x, .y = y } };
    pedir(ctx);
}

/// Abre encostado no botão `alvo` (a barra da call).
pub fn abrirEm(ctx: *d.Ctx, alvo: d.Rect) void {
    abrir(ctx, alvo.x + alvo.w / 2 - 200, alvo.y - 490);
    popup.abrirEm(ctx, ctx.st.popup, alvo);
}

/// O que falta pedir quando a mesa de som abre os sons do Discord no painel dela.
pub fn abrirNoPainel(ctx: *d.Ctx) void {
    rolagem = 0;
    pedir(ctx);
}

fn pedir(ctx: *d.Ctx) void {
    const s = &ctx.store.ve;
    const padrao = s.sons_padrao == .nada or s.sons_padrao == .falhou;
    var list: std.ArrayList(Id) = .empty;
    for (ctx.store.guilds.items) |g| {
        if (s.sons_pedidos.contains(g.id)) continue;
        list.append(ca, g.id) catch break;
    }
    if (!padrao and list.items.len == 0) return list.deinit(ca);
    const owned = list.toOwnedSlice(ca) catch {
        list.deinit(ca);
        return;
    };
    ctx.act(.{ .voz_eventos = .{ .sons = .{ .guilds = owned, .padrao = padrao } } });
}

/// Por que nada sai agora (o mesmo que o Discord recusaria).
fn bloqueio(ctx: *const d.Ctx) sons.Bloqueio {
    const conectado = ctx.st.voice != null and ctx.st.voice_status == .connected;
    var f = ctx.store.voiceFlags(ctx.store.me);
    if (ctx.st.deafened) f.self_deaf = true;
    return sons.bloqueio(conectado, f);
}

fn textoBloqueio(b: sons.Bloqueio) []const u8 {
    return switch (b) {
        .nenhum => i18n.tr("todo mundo na call ouve", "everyone in the call hears it"),
        .fora_da_call => i18n.tr("entre numa call para tocar", "join a call to play sounds"),
        .mudo_servidor => i18n.tr("o servidor te mutou: o Discord não deixa tocar", "the server muted you: Discord won't let you play"),
        .surdo => i18n.tr("ensurdecido: o Discord não deixa tocar", "deafened: Discord won't let you play"),
        .plateia => i18n.tr("na plateia do palco: só quem fala toca sons", "in the stage audience: only speakers play sounds"),
    };
}

/// Um clique num som.
fn tocar(ctx: *d.Ctx, som: *const sons.Som, acesso: sons.Acesso) void {
    const b = bloqueio(ctx);
    if (b != .nenhum) return ctx.st.showToast(ctx.now_ms, true, "{s}", "{s}", .{textoBloqueio(b)});
    switch (acesso) {
        .indisponivel => return ctx.st.showToast(ctx.now_ms, true, "este som não está disponível (o servidor perdeu o nível de impulso)", "this sound isn't available (the server lost its boost level)", .{}),
        .sem_permissao => return ctx.st.showToast(ctx.now_ms, true, "sem permissão para usar a mesa de sons aqui", "you don't have permission to use the soundboard here", .{}),
        // Sem Nitro, quem diz não é o Discord (a resposta vira o aviso).
        .nitro, .pode => {},
    }
    const ch = ctx.st.voice orelse return;
    ctx.act(.{ .voz_eventos = .{ .tocar = .{ .req = ve.novoReq(), .channel = ch, .som = som.* } } });
}

fn emojiDo(ctx: *d.Ctx, dl: *c.ImDrawList, som: *const sons.Som, box: d.Rect, alpha: f32) void {
    if (som.emoji_id != 0) {
        emoji_img.draw(ctx, dl, som.emoji_id, false, box, alpha, false, false);
    } else if (som.emoji().len > 0) {
        const g = pick.drawable(som.emoji());
        _ = pick.drawCentered(dl, ctx.ui.get(.regular), g.slice(), box.h * 0.85, box, d.Rgba.white.alpha(alpha));
    } else palco_ui.onda(dl, box.x + box.w / 2, box.y + box.h / 2, ctx.col(.muted).alpha(alpha).u());
}

pub fn draw(ctx: *d.Ctx, x: f32, y: f32) void {
    const wd: f32 = 400;
    const h = @min(@as(f32, 480), @max(ctx.win.h - 24, 200));
    const r = popup.lugar(ctx, x, y, wd, h, .{});
    const dl = popup.beginWindow("##sons-discord", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "dc-soundboard-card", .{});
    const b = bloqueio(ctx);
    const off = !ctx.st.settings.discord_sounds or ctx.st.settings.discord_sounds_volume == 0;
    const sub = if (b != .nenhum) textoBloqueio(b) else if (off) i18n.tr("todo mundo ouve; você desligou os sons em Configurações → Voz", "everyone hears it; you turned sounds off in Settings → Voice") else textoBloqueio(b);
    const top = moldura.dialogo(ctx, dl, r, .{
        .icone = .sons,
        .titulo = i18n.tr("Sons do Discord", "Discord Soundboard"),
        .sub = sub,
        .sub_cor = if (b != .nenhum) ctx.col(.danger) else null,
        .fechar = .{ .id = id_panel, .marca = "dc-soundboard-close" },
    });
    if (top.fechou) return popup.close(ctx);

    conteudo(ctx, dl, .{ .x = r.x, .y = top.y, .w = r.w, .h = r.bottom() - top.y - 8 }, popup.appearing);
}

/// O volume dos sons do Discord aqui (o que os outros ouvem é com eles): o alto-falante liga
/// e desliga, a barra muda na hora. São as mesmas opções de Configurações → Voz.
fn volume(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const s = &ctx.st.settings;
    const mudo = !s.discord_sounds or s.discord_sounds_volume == 0;
    d.rect(dl, r, ctx.col(.text).alpha(0.035), if (ctx.th.radius < 1) 0 else 9);
    d.border(dl, r, ctx.col(.border), if (ctx.th.radius < 1) 0 else 9, 1);
    const br: d.Rect = .{ .x = r.x + 6, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 };
    if (pecas.botaoIcone(ctx, dl, id_panel + 0x801, br, .falante, false, if (mudo) i18n.tr("Ligar os sons do Discord aqui", "Turn Discord sounds on here") else i18n.tr("Desligar os sons do Discord aqui", "Turn Discord sounds off here"), "dc-soundboard-mute")) {
        if (mudo) {
            s.discord_sounds = true;
            if (s.discord_sounds_volume == 0) s.discord_sounds_volume = 100;
        } else s.discord_sounds = false;
        ctx.act(.save_settings);
    }
    if (mudo) d.line(dl, br.x + 7, br.bottom() - 7, br.right() - 7, br.y + 7, ctx.col(.danger), 1.8);
    const f = ctx.ui.get(.medium);
    const lbl = i18n.tr("Volume para você", "Volume for you");
    const lw = @min(d.width(f, 12.5, lbl), r.w * 0.4);
    _ = d.textClipped(dl, f, 12.5, br.right() + 10, d.centerY(r, 12.5), ctx.col(.muted), lbl, lw);
    const fb = ctx.ui.get(.semibold);
    const pw = d.width(fb, 12.5, "100%");
    const tr: d.Rect = .{ .x = br.right() + 10 + lw + 16, .y = r.y + r.h / 2 - 2.5, .w = @max(r.right() - 12 - pw - 14 - (br.right() + 10 + lw + 16), 30), .h = 5 };
    const v = @as(f32, @floatFromInt(s.discord_sounds_volume)) / 100;
    if (pecas.barra(ctx, dl, id_panel + 0x802, tr, v, .{ .marca = "dc-soundboard-volume", .apagada = mudo })) |k| {
        s.discord_sounds_volume = @intFromFloat(@round(k * 100));
        // Mexer na barra liga: ninguém arrasta o volume de algo que quer desligado.
        s.discord_sounds = true;
        volume_mudou = true;
    }
    if (volume_mudou and !c.ImGui_IsMouseDown(0)) {
        volume_mudou = false;
        ctx.act(.save_settings);
    }
    var vb: [8]u8 = undefined;
    const vt = std.fmt.bufPrint(&vb, "{d}%", .{if (s.discord_sounds) s.discord_sounds_volume else 0}) catch "";
    d.text(dl, fb, 12.5, r.right() - 12 - d.width(fb, 12.5, vt), d.centerY(r, 12.5), ctx.col(if (mudo) .faint else .text), vt);
}

var volume_mudou = false;

/// Por que nada sai agora, para quem desenha os sons fora do popup deles (null: sai).
pub fn aviso(ctx: *const d.Ctx) ?[]const u8 {
    const b = bloqueio(ctx);
    return if (b == .nenhum) null else textoBloqueio(b);
}

/// O volume, a busca e os sons em `r` (o popup daqui, ou a mesa de som: ui/mesa_painel.zig).
pub fn conteudo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, focar: bool) void {
    const s = &ctx.store.ve;
    const b = bloqueio(ctx);
    const vr: d.Rect = .{ .x = r.x + moldura.pad, .y = r.y, .w = r.w - 2 * moldura.pad, .h = 40 };
    volume(ctx, dl, vr);
    const sr: d.Rect = .{ .x = r.x + moldura.pad, .y = vr.bottom() + 8, .w = r.w - 2 * moldura.pad, .h = 32 };
    qa.mark(sr, "dc-soundboard-search", .{});
    if (focar) c.ImGui_SetKeyboardFocusHere();
    _ = forum.textInput(ctx, dl, sr, "##sons-busca", i18n.trZ("Buscar sons", "Search sounds").ptr, &busca_buf, 0);
    const consulta = std.mem.sliceTo(&busca_buf, 0);

    const guild_canal: Id = if (ctx.st.voice) |vc| ctx.store.guildOfChannel(vc) else 0;
    const premium = ctx.store.premium_type != 0;
    const p: u64 = if (ctx.st.voice) |vc| if (ctx.store.channel(vc)) |cs| palco_ui.perms(ctx, cs) else 0 else 0;

    const area: d.Rect = .{ .x = r.x, .y = sr.bottom() + 8, .w = r.w, .h = @max(r.bottom() - sr.bottom() - 8, 0) };
    if (ctx.hovering(area) and ctx.io.*.MouseWheel != 0) rolagem -= ctx.io.*.MouseWheel * 40;
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    defer c.ImDrawList_PopClipRect(dl);
    var yy = area.y - rolagem;
    const cols: usize = @intFromFloat(std.math.clamp(@floor((r.w - 32 + 8) / (112 + 8)), 2, 8));
    const gap: f32 = 8;
    const tile_h: f32 = 44;
    const tw = (r.w - 32 - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    var idx: [1024]u32 = undefined;
    var algum = false;
    // Seções: os padrão, os do servidor da call e os outros (um título por servidor).
    for ([_]sons.Secao{ .padrao, .este_servidor, .outros }) |sec| {
        const lista = sons.filtrar(s.sons.items, guild_canal, sec, consulta, &idx);
        if (lista.len == 0) continue;
        algum = true;
        var ultimo_guild: Id = std.math.maxInt(Id);
        var col: usize = 0;
        for (lista) |i| {
            const som = &s.sons.items[i];
            if (som.guild != ultimo_guild) {
                if (col != 0) yy += tile_h + gap;
                col = 0;
                ultimo_guild = som.guild;
                const titulo_sec = switch (sec) {
                    .padrao => i18n.tr("Padrão do Discord", "Discord defaults"),
                    else => if (ctx.store.guild(som.guild)) |g| g.name else i18n.tr("Outro servidor", "Another server"),
                };
                var ub: [128]u8 = undefined;
                _ = d.textClipped(dl, ctx.ui.get(.bold), 11.5, r.x + 16, yy + 4, ctx.col(.faint), d.upper(&ub, d.utf8Prefix(titulo_sec, 60)), r.w - 32);
                if (sec == .outros and !premium) {
                    const nt = i18n.tr("com Nitro", "Nitro");
                    const nw = d.width(ctx.ui.get(.semibold), 10.5, nt);
                    d.text(dl, ctx.ui.get(.semibold), 10.5, r.right() - 16 - nw, yy + 5, ctx.col(.accent), nt);
                }
                yy += 24;
            }
            const tr: d.Rect = .{ .x = r.x + 16 + @as(f32, @floatFromInt(col)) * (tw + gap), .y = yy, .w = tw, .h = tile_h };
            col += 1;
            if (col == cols) {
                col = 0;
                yy += tile_h + gap;
            }
            if (tr.bottom() <= area.y or tr.y >= area.bottom()) continue;
            const acesso = sons.acesso(som, guild_canal, premium, p);
            const usavel = acesso == .pode and b == .nenhum;
            const hb = d.hit(ctx, id_panel + 1 + i, tr);
            qa.mark(tr, "dc-sound:{d}", .{som.id});
            const k = anim.to(anim.id("dc-sound", som.id), if (hb.hovered) 1 else 0, 22);
            const tr_r = @min(moldura.raio(ctx, .dialogo) - 4, 10);
            d.rect(dl, tr, ctx.col(.text).alpha(0.04).mix(ctx.col(.hover), k), tr_r);
            d.border(dl, tr, ctx.col(.border), tr_r, 1);
            const fade: f32 = if (usavel) 1 else 0.45;
            emojiDo(ctx, dl, som, .{ .x = tr.x + 8, .y = tr.y + (tr.h - 20) / 2, .w = 20, .h = 20 }, fade);
            _ = d.textClipped(dl, ctx.ui.get(.semibold), 12.5, tr.x + 34, d.centerY(tr, 12.5), ctx.col(.text).alpha(fade), som.nome(), tr.w - 42);
            if (acesso == .nitro) @import("icons.zig").lock(dl, tr.right() - 10, tr.y + 10, ctx.col(.faint).u());
            d.tip(ctx, tr, som.nome(), hb.hovered);
            if (hb.clicked) tocar(ctx, som, acesso);
        }
        if (col != 0) yy += tile_h + gap;
        yy += 6;
    }
    if (!algum) {
        const t = if (s.sons_padrao == .pedido or s.sons_padrao == .nada) i18n.tr("Carregando os sons…", "Loading sounds…") else if (consulta.len > 0) i18n.tr("Nenhum som com esse nome", "No sounds with that name") else if (s.sons_padrao == .falhou) i18n.tr("Não deu para carregar os sons", "Couldn't load the sounds") else i18n.tr("Nenhum som", "No sounds");
        const falhou = s.sons_padrao == .falhou and consulta.len == 0;
        const v: moldura.Vazio = .{
            .icone = if (consulta.len > 0) .busca else .sons,
            .titulo = t,
            .acao = if (falhou) .{ .id = id_panel + 0x300, .marca = "dc-soundboard-retry", .label = i18n.tr("Tentar de novo", "Try again") } else null,
        };
        if (moldura.vazio(ctx, dl, .{ .x = r.x, .y = area.y, .w = r.w, .h = @min(area.h, moldura.alturaVazio(ctx, r.w, v) + 40) }, v)) pedir(ctx);
        if (s.sons_padrao == .pedido or s.sons_padrao == .nada) anim.every(250);
    }
    const total = yy + rolagem - area.y;
    rolagem = std.math.clamp(rolagem, 0, @max(total - area.h, 0));
}

/// Configurações → Voz: os sons do Discord que chegam na call.
pub fn section(p: anytype) void {
    const s = &p.ctx.st.settings;
    p.heading(i18n.tr("Sons do Discord", "Discord soundboard"));
    p.toggle(i18n.tr("Tocar os sons da mesa do Discord", "Play Discord soundboard sounds"), i18n.tr("Quando alguém na call toca um som da mesa de sons do Discord (você também), ele toca aqui, na saída da call. Ensurdecido, nada toca.", "When someone in the call plays a sound from Discord's soundboard (you too), it plays here, through the call output. Deafened, nothing plays."), &s.discord_sounds);
    if (!s.discord_sounds) return;
    var v: f32 = @floatFromInt(s.discord_sounds_volume);
    p.slider(i18n.tr("Volume dos sons do Discord", "Discord soundboard volume"), &v, 0, 100, "{d:.0}%", 1);
    s.discord_sounds_volume = @intFromFloat(std.math.clamp(@round(v), 0, 100));
}
