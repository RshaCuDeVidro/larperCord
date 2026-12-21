//! A conta no Discord, do lado do app (core/conta.zig): transforma os
//! cliques em pedidos para a rede, guarda o que volta e decide o que
//! silencia e o que notifica. Cada ação daqui é um clique, um pedido.
const std = @import("std");
const App = @import("app.zig").App;
const conta = @import("core/conta.zig");
const aviso = @import("core/aviso.zig");
const filtros = @import("core/filtros.zig");
const types = @import("core/types.zig");
const leitura = @import("core/leitura.zig");
const store_mod = @import("core/store.zig");
const w = @import("ui/widgets.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

const ca = std.heap.c_allocator;

fn userName(app: *App, uid: Id) []const u8 {
    return if (app.store.user(uid)) |u| u.name else "?";
}

pub fn handle(app: *App, a: conta.Action) void {
    const st = &app.st;
    switch (a) {
        .canais_lista => |x| canaisLista(app, x.guild, x.mudanca),
        .block => |b| {
            if (b.user == app.store.me) return;
            app.cmd(.{ .conta = .{ .block = .{ .user = b.user, .from = b.from } } });
        },
        .ignore => |ig| {
            if (ig.user == app.store.me) return;
            if (ig.on) return app.cmd(.{ .conta = .{ .ignore = .{ .user = ig.user, .on = true } } });
            // Deixar de ignorar: o da lista local (de antes) sai aqui mesmo; o
            // da conta vai para o Discord.
            if (st.filtros.ignored.contains(ig.user)) {
                st.filtros.setIgnored(st.gpa, ig.user, false);
                if (!st.filtros.account.contains(ig.user)) st.showToast(nowMs(), false, "{s} não é mais ignorado", "no longer ignoring {s}", .{userName(app, ig.user)});
            }
            if (st.filtros.account.contains(ig.user)) app.cmd(.{ .conta = .{ .ignore = .{ .user = ig.user, .on = false } } });
        },
        .friend_request => |fr| {
            const uid = fr.user;
            if (uid == app.store.me) return;
            // Um clique, um pedido: enquanto vai (ou depois de ir), nada sai de novo.
            if (st.conta.friends.get(uid)) |fs| if (fs == .sending or fs == .sent) return;
            st.conta.friends.put(ca, uid, .sending) catch return;
            app.cmd(.{ .conta = .{ .friend_request = .{ .user = uid, .from = fr.from } } });
        },
        .friend_by_name => |raw| {
            defer st.gpa.free(raw);
            // Um clique, um pedido: enquanto vai, o botão não manda outro.
            if (st.conta.name_busy) return;
            const body = conta.friendNameBody(ca, raw) catch |err| {
                st.conta.name_status = if (err == error.TooLong) .too_long else null;
                return;
            };
            const shown = utf8Chars(std.mem.trim(u8, raw, " \t\r\n"), conta.max_username + 5);
            const n = @min(shown.len, st.conta.name_buf.len);
            @memcpy(st.conta.name_buf[0..n], shown[0..n]);
            st.conta.name_len = @intCast(n);
            st.conta.name_busy = true;
            st.conta.name_status = null;
            app.cmd(.{ .conta = .{ .friend_by_name = body } });
        },
        .notif => |n| notif(app, n.target, n.change),
        .custom_status => |cs| {
            defer st.gpa.free(cs.text);
            defer st.gpa.free(cs.emoji);
            if (st.conta.status_busy) return;
            const text = std.mem.trim(u8, cs.text, " \t\r\n");
            const emoji = std.mem.trim(u8, cs.emoji, " \t\r\n");
            if (text.len == 0 and emoji.len == 0) return handle(app, .clear_custom_status);
            const now = nowMs();
            const new: conta.CustomStatus = .{
                .text = ca.dupe(u8, utf8Chars(text, conta.max_status_text)) catch return,
                .emoji_name = ca.dupe(u8, utf8Chars(emoji, 32)) catch "",
                .expires_ms = conta.expiryFor(cs.choice, now, w.utcOffset(@divFloor(now, 1000))),
            };
            st.conta.status_busy = true;
            app.cmd(.{ .conta = .{ .custom_status = new } });
        },
        .clear_custom_status => {
            if (st.conta.status_busy) return;
            st.conta.status_busy = true;
            app.cmd(.{ .conta = .{ .custom_status = .{} } });
        },
        .save_profile => |p| {
            defer st.gpa.free(p.name);
            defer st.gpa.free(p.pronouns);
            defer st.gpa.free(p.bio);
            saveProfile(app, p.name, p.pronouns, p.bio);
        },
        .image => |im| {
            defer ca.free(im.path);
            setImage(app, im.img, im.path);
        },
        .remove_image => |img| {
            if (st.conta.image_busy) return st.showToast(nowMs(), false, "espere: outra imagem ainda está indo", "wait: another image is still being sent", .{});
            startImage(app, img, true);
            app.cmd(.{ .conta = .{ .image = .{ .img = img, .path = null } } });
        },
        .accent => |color| {
            if (st.conta.accent_busy) return;
            const body = conta.accentBody(ca, color) catch return;
            st.conta.accent_busy = true;
            st.conta.refused.clear();
            app.cmd(.{ .conta = .{ .accent = body } });
        },
        .save_member => |m| {
            defer for ([_]?[]const u8{ m.nick, m.pronouns, m.bio }) |t| if (t) |x| st.gpa.free(x);
            saveMember(app, m.guild, .{ .nick = m.nick, .pronouns = m.pronouns, .bio = m.bio });
        },
        .tema => |t| enfeite(app, .tema, t.guild, conta.temaBody(ca, t.cores) catch return),
        .estilo => |e| enfeite(app, .estilo, 0, conta.estiloBody(ca, e) catch return st.showToast(nowMs(), true, "estilo inválido", "invalid style", .{})),
        .colecionavel => |cl| enfeite(app, cl.what, 0, conta.skuBody(ca, cl.what, cl.sku) catch return),
    }
}

/// Um enfeite (tema, estilo do nome, decoração, plaquinha, efeito): um por vez, como as
/// imagens. `body` já é do c_allocator.
fn enfeite(app: *App, what: conta.Enfeite, guild: Id, body: []u8) void {
    const st = &app.st;
    if (st.conta.enfeite_busy) {
        ca.free(body);
        return st.showToast(nowMs(), false, "espere: outra mudança do perfil ainda está indo", "wait: another profile change is still being sent", .{});
    }
    st.conta.enfeite_busy = true;
    st.conta.enfeite_going = what;
    st.conta.refused.clear();
    app.cmd(.{ .conta = .{ .enfeite = .{ .what = what, .guild = guild, .body = body } } });
}

/// Escolheu um status (ou o prazo dele passou: `auto`): a tela muda na hora
/// e a rede grava na conta e manda o op 3. `expires_ms` 0 = até mudar.
pub fn setStatus(app: *App, status: types.Status, expires_ms: i64, auto: bool) void {
    const st = &app.st;
    st.settings.my_status = @backingInt(status);
    st.conta.status_expires_ms = expires_ms;
    if (app.store.users.getPtr(app.store.me)) |me| me.status = status;
    app.cmd(.{ .set_status = .{ .status = status, .expires_ms = expires_ms, .auto = auto } });
    app.saveSettings();
}

/// Os primeiros `max` caracteres (sem cortar um no meio).
fn utf8Chars(s: []const u8, max: usize) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and n < max) : (n += 1) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i = @min(s.len, i + len);
    }
    return s[0..i];
}

/// Silenciar ou nível de notificação: vai para a conta (o celular também
/// para de tocar); a tela muda quando o Discord confirma.
fn notif(app: *App, target: Id, change: conta.Change) void {
    const guild: Id = if (app.store.guild(target) != null) target else if (app.store.channel(target)) |cs| cs.info.guild else return;
    // Servidor inteiro só se mexe pelo menu do servidor; DMs não têm "servidor".
    switch (change) {
        .mute, .level, .suppress_everyone, .suppress_roles => if (guild == 0 or guild != target) return,
        .channel_mute, .channel_level => {},
    }
    const cur = app.st.conta.settings(guild);
    const body = conta.settingsBody(ca, cur, change) catch return;
    // A demonstração não tem servidor para guardar: leva a resposta pronta.
    const demo: ?conta.GuildSettings = if (app.store.demo) conta.applied(ca, cur, guild, change) catch null else null;
    app.cmd(.{ .conta = .{ .guild_settings = .{ .guild = guild, .body = body, .demo = demo } } });
}

/// "Explorar canais" (core/canais_lista.zig): o plano sai das configurações de agora e
/// dos canais que a pessoa vê; um clique, um pedido.
fn canaisLista(app: *App, guild: Id, m: @import("core/canais_lista.zig").Mudanca) void {
    const cl = @import("core/canais_lista.zig");
    if (guild == 0 or app.store.guild(guild) == null) return;
    var canais: std.ArrayList(cl.Canal) = .empty;
    defer canais.deinit(ca);
    for (app.store.channelsOf(guild)) |id| {
        const cs = app.store.channel(id) orelse continue;
        if (cs.info.thread != null) continue;
        if (cs.info.kind != .category and !app.store.canAccess(&cs.info)) continue;
        canais.append(ca, .{ .id = id, .parent = cs.info.parent orelse 0, .categoria = cs.info.kind == .category }) catch return;
    }
    const cur = app.st.conta.settings(guild);
    const plano = (cl.planejar(ca, cur, canais.items, m) catch return) orelse return;
    defer plano.deinit(ca);
    const body = cl.corpo(ca, plano) catch return;
    // A demonstração não tem servidor para guardar: leva a resposta pronta.
    const demo: ?conta.GuildSettings = if (app.store.demo) cl.aplicado(ca, cur, guild, plano) catch null else null;
    app.cmd(.{ .conta = .{ .guild_settings = .{ .guild = guild, .body = body, .demo = demo } } });
}

fn saveProfile(app: *App, name: []const u8, pronouns: []const u8, bio: []const u8) void {
    const st = &app.st;
    if (st.conta.profile_busy) return;
    const me = app.store.me;
    const cur_name = userName(app, me);
    const pf = app.store.profile(me, 0);
    const name_t = std.mem.trim(u8, name, " \t\r\n");
    const want_name = !std.mem.eql(u8, name_t, cur_name);
    const want_profile = !std.mem.eql(u8, std.mem.trim(u8, pronouns, " \t\r\n"), if (pf) |x| x.pronouns else "") or
        !std.mem.eql(u8, std.mem.trimEnd(u8, bio, " \t\r\n"), if (pf) |x| x.bio else "");
    if (!want_name and !want_profile) return st.showToast(nowMs(), false, "nada mudou", "nothing changed", .{});
    const ub: ?[]u8 = if (want_name) conta.globalNameBody(ca, name_t) catch |err| return tooLong(app, err) else null;
    const pb: ?[]u8 = if (want_profile) conta.profileBody(ca, pronouns, bio) catch |err| {
        if (ub) |b| ca.free(b);
        return tooLong(app, err);
    } else null;
    st.conta.profile_busy = true;
    app.cmd(.{ .conta = .{ .profile = .{ .user_body = ub, .profile_body = pb } } });
}

/// A foto ou o banner novo escolhido no seletor (ui/conta_menu.zig já conferiu o
/// formato e o tamanho; a foto já passou pelo recorte). Um clique, um pedido:
/// enquanto uma imagem vai, outra não sai.
pub fn setImage(app: *App, img: conta.Imagem, path: [:0]const u8) void {
    const st = &app.st;
    if (st.conta.image_busy) return st.showToast(nowMs(), false, "espere: outra imagem ainda está indo", "wait: another image is still being sent", .{});
    const owned = ca.dupeSentinel(u8, path, 0) catch return;
    startImage(app, img, false);
    switch (img.kind) {
        .avatar => st.showToast(nowMs(), false, "trocando a foto…", "changing the avatar…", .{}),
        .banner => st.showToast(nowMs(), false, "trocando o banner…", "changing the banner…", .{}),
    }
    app.cmd(.{ .conta = .{ .image = .{ .img = img, .path = owned } } });
}

fn startImage(app: *App, img: conta.Imagem, removing: bool) void {
    app.st.conta.image_busy = true;
    app.st.conta.image_going = img;
    app.st.conta.image_removing = removing;
    app.st.conta.refused.clear();
}

/// O perfil (banner, cor, o do servidor) vem de novo depois de salvo.
fn refetchProfile(app: *App, guild: Id) void {
    if (!app.store.demo) app.cmd(.{ .fetch_profile = .{ .user = app.store.me, .guild = guild } });
}

/// "Editar perfil do servidor": só o que mudou vai. O apelido só com a permissão de
/// mudar apelido (a tela nem mostra o campo sem ela).
fn saveMember(app: *App, guild: Id, want: conta.MemberChange) void {
    const st = &app.st;
    if (st.conta.member_busy or guild == 0) return;
    const me = app.store.me;
    const face = app.store.face(guild, me);
    const pf = app.store.profile(me, guild);
    var m: conta.MemberChange = .{};
    if (want.nick) |n| if (app.store.can(guild, types.perm.change_nickname) and
        !std.mem.eql(u8, std.mem.trim(u8, n, " \t\r\n"), if (face) |f| f.nick orelse "" else "")) {
        m.nick = n;
    };
    if (want.pronouns) |p| if (!std.mem.eql(u8, std.mem.trim(u8, p, " \t\r\n"), if (pf) |x| x.guild_pronouns else "")) {
        m.pronouns = p;
    };
    if (want.bio) |b| if (!std.mem.eql(u8, std.mem.trimEnd(u8, b, " \t\r\n"), if (pf) |x| x.guild_bio else "")) {
        m.bio = b;
    };
    if (m.empty()) return st.showToast(nowMs(), false, "nada mudou", "nothing changed", .{});
    const body = conta.memberBody(ca, m) catch |err| return switch (err) {
        error.TooLong => st.showToast(nowMs(), true, "texto longo demais (apelido 32, pronomes 40, sobre mim 190)", "text too long (nickname 32, pronouns 40, about me 190)", .{}),
        else => st.showToast(nowMs(), true, "texto inválido", "invalid text", .{}),
    };
    st.conta.member_busy = true;
    st.conta.member_nick_only = m.pronouns == null and m.bio == null;
    st.conta.refused.clear();
    app.cmd(.{ .conta = .{ .member = .{ .guild = guild, .body = body } } });
}

fn tooLong(app: *App, err: conta.ProfileError) void {
    switch (err) {
        error.TooLong => app.st.showToast(nowMs(), true, "texto longo demais (nome 32, pronomes 40, sobre mim 190)", "text too long (name 32, pronouns 40, about me 190)", .{}),
        else => app.st.showToast(nowMs(), true, "texto inválido", "invalid text", .{}),
    }
}

pub fn onEvent(app: *App, e: conta.Event) void {
    const st = &app.st;
    switch (e) {
        .guild_settings => |l| {
            st.conta.replaceAll(l);
            refreshMuted(app);
            syncSuppress(app);
        },
        .guild_settings_one => |gs| {
            st.conta.put(gs);
            refreshMuted(app);
            syncSuppress(app);
        },
        .ignored_list => |ids| {
            defer ca.free(ids);
            st.filtros.setAccountList(st.gpa, ids);
        },
        .ignored => |ig| {
            const was = st.filtros.account.contains(ig.user);
            st.filtros.setAccountIgnored(st.gpa, ig.user, ig.on);
            if (was == ig.on) return;
            if (ig.on)
                st.showToast(nowMs(), false, "{s} ignorado na conta: as mensagens ficam recolhidas", "ignoring {s} on your account: their messages are collapsed", .{userName(app, ig.user)})
            else
                st.showToast(nowMs(), false, "{s} não é mais ignorado", "no longer ignoring {s}", .{userName(app, ig.user)});
        },
        .custom_status => |cs| {
            st.conta.setCustom(cs);
            st.conta.status_busy = false;
        },
        .custom_status_failed => st.conta.status_busy = false,
        .status => |ss| {
            // O da conta vale, também no próximo IDENTIFY.
            st.conta.status_expires_ms = ss.expires_ms;
            if (app.store.users.getPtr(app.store.me)) |me| me.status = ss.status;
            if (st.settings.my_status != @backingInt(ss.status)) {
                st.settings.my_status = @backingInt(ss.status);
                app.saveSettings();
            }
        },
        // Só se o prazo de agora passou mesmo: uma escolha nova no meio do
        // caminho ("até eu mudar") já tirou o prazo.
        .status_expired => if (st.conta.status_expires_ms != 0 and st.conta.status_expires_ms <= nowMs()) setStatus(app, .online, 0, true),
        .friend_request => |fr| {
            const fs: conta.FriendState = switch (fr.status) {
                .sent => .sent,
                .captcha => .captcha,
                .rate_limited => .rate_limited,
                .failed => .failed,
            };
            st.conta.friends.put(ca, fr.user, fs) catch {};
            const name = userName(app, fr.user);
            switch (fr.status) {
                .sent => st.showToast(nowMs(), false, "pedido de amizade enviado para {s}", "friend request sent to {s}", .{name}),
                .captcha => st.showToast(nowMs(), true, "o Discord pediu um captcha: mande o pedido para {s} pelo app oficial ou pelo site", "Discord asked for a captcha: send the request to {s} from the official app or website", .{name}),
                .rate_limited => st.showToast(nowMs(), true, "muitos pedidos agora: tente mais tarde", "too many requests right now: try again later", .{}),
                // O motivo já apareceu no aviso da rede.
                .failed => {},
            }
        },
        .friend_by_name => |result| {
            st.conta.name_busy = false;
            st.conta.name_status = result;
            // Foi: a caixa fica livre para o próximo nome, como no Discord.
            if (result == .sent) @import("ui/comp_friends.zig").clearAddFriend();
        },
        .profile_saved => |ok| {
            st.conta.profile_busy = false;
            if (!ok) return;
            st.showToast(nowMs(), false, "perfil salvo", "profile saved", .{});
            // Pronomes e "sobre mim" novos no cartão: o perfil vem de novo.
            if (!app.store.demo) app.cmd(.{ .fetch_profile = .{ .user = app.store.me, .guild = 0 } });
        },
        // Deu errado: o motivo do Discord fica ao lado do botão (o aviso da rede também
        // saiu). Deu certo: a foto da conta chega pelo USER_UPDATE; o banner e o perfil
        // do servidor vêm de novo com o perfil.
        .image_saved => |s| {
            defer if (s.r.why.len > 0) ca.free(s.r.why);
            st.conta.image_busy = false;
            // Sem motivo: nem chegou ao Discord (o aviso da rede já disse o porquê).
            if (!s.r.ok) return if (s.r.why.len > 0) st.conta.refused.set(.image, s.img, 0, s.r.why);
            const removed = st.conta.image_going.eql(s.img) and st.conta.image_removing;
            switch (s.img.kind) {
                .avatar => if (removed) st.showToast(nowMs(), false, "foto tirada", "avatar removed", .{}) else st.showToast(nowMs(), false, "foto trocada", "avatar changed", .{}),
                .banner => if (removed) st.showToast(nowMs(), false, "banner tirado", "banner removed", .{}) else st.showToast(nowMs(), false, "banner trocado", "banner changed", .{}),
            }
            if (s.img.kind == .banner or s.img.guild != 0) refetchProfile(app, s.img.guild);
        },
        .accent_saved => |s| {
            defer if (s.why.len > 0) ca.free(s.why);
            st.conta.accent_busy = false;
            if (!s.ok) return if (s.why.len > 0) st.conta.refused.set(.accent, .{ .kind = .banner }, 0, s.why);
            st.showToast(nowMs(), false, "cor do banner salva", "banner color saved", .{});
            refetchProfile(app, 0);
        },
        .member_saved => |s| {
            defer if (s.r.why.len > 0) ca.free(s.r.why);
            st.conta.member_busy = false;
            if (!s.r.ok) return if (s.r.why.len > 0) st.conta.refused.set(.member, .{ .kind = .avatar }, s.guild, s.r.why);
            if (st.conta.member_nick_only)
                st.showToast(nowMs(), false, "apelido salvo", "nickname saved", .{})
            else
                st.showToast(nowMs(), false, "perfil do servidor salvo", "server profile saved", .{});
            refetchProfile(app, s.guild);
        },
        // O estilo, a decoração e a plaquinha voltam pelo USER_UPDATE; o tema e o efeito,
        // com o perfil pedido de novo.
        .enfeite_saved => |s| {
            defer if (s.r.why.len > 0) ca.free(s.r.why);
            st.conta.enfeite_busy = false;
            if (!s.r.ok) return if (s.r.why.len > 0) st.conta.refused.setEnfeite(s.what, s.guild, s.r.why);
            switch (s.what) {
                .tema => st.showToast(nowMs(), false, "cores do perfil salvas", "profile colors saved", .{}),
                .estilo => st.showToast(nowMs(), false, "estilo do nome salvo", "name style saved", .{}),
                .decoracao => st.showToast(nowMs(), false, "decoração salva", "decoration saved", .{}),
                .plaquinha => st.showToast(nowMs(), false, "plaquinha salva", "nameplate saved", .{}),
                .efeito => st.showToast(nowMs(), false, "efeito do perfil salvo", "profile effect saved", .{}),
            }
            if (s.what == .tema or s.what == .efeito) refetchProfile(app, s.guild);
        },
    }
}

/// Os canais silenciados saem das configurações da conta (servidor e
/// categoria viram os canais deles). Só quando algo muda, nunca por quadro.
pub fn refreshMuted(app: *App) void {
    const st = &app.st;
    const now = nowMs();
    var ids: std.ArrayList(Id) = .empty;
    defer ids.deinit(app.gpa);
    var next: i64 = 0;
    var it = st.conta.guilds.valueIterator();
    while (it.next()) |gs| {
        const n = conta.mutedIds(&.{gs.*}, now, &ids, app.gpa) catch return;
        if (n != 0 and (next == 0 or n < next)) next = n;
    }
    st.conta.next_expiry_ms = next;
    st.muted_channels.clearRetainingCapacity();
    leitura.applyMuted(&app.store, &st.muted_channels, app.gpa, ids.items);
    for (app.store.guilds.items) |g| app.store.refreshGuildUnread(g.id);
}

/// "Suprimir @everyone e @here" e "Suprimir menções a cargos" vão para o
/// Store, que refaz o "chama a gente" das mensagens (core/mencao.zig). Só
/// quando as configurações chegam ou mudam.
fn syncSuppress(app: *App) void {
    const st = &app.st;
    // Servidor que saiu das configurações volta ao padrão (nada suprimido).
    var stale: std.ArrayList(Id) = .empty;
    defer stale.deinit(app.gpa);
    var old = app.store.suppress.keyIterator();
    while (old.next()) |g| if (st.conta.settings(g.*) == null) stale.append(app.gpa, g.*) catch {};
    for (stale.items) |g| app.store.setSuppress(g, .{});
    var it = st.conta.guilds.valueIterator();
    while (it.next()) |gs| if (gs.guild != 0) app.store.setSuppress(gs.guild, .{ .everyone = gs.suppress_everyone, .roles = gs.suppress_roles });
}

/// Servidor que chegou depois do READY: os silêncios dele valem já.
pub fn onGuild(app: *App, guild: Id) void {
    const gs = app.st.conta.settings(guild) orelse return;
    var ids: std.ArrayList(Id) = .empty;
    defer ids.deinit(app.gpa);
    _ = conta.mutedIds(&.{gs.*}, nowMs(), &ids, app.gpa) catch return;
    if (ids.items.len == 0) return;
    leitura.applyMuted(&app.store, &app.st.muted_channels, app.gpa, ids.items);
    app.store.refreshGuildUnread(guild);
}

/// Um silêncio com prazo venceu? (olhado quando chega mensagem, sem relógio.)
fn expire(app: *App) void {
    const next = app.st.conta.next_expiry_ms;
    if (next != 0 and nowMs() >= next) refreshMuted(app);
}

/// A conversa está silenciada agora (DM, grupo ou canal, pelas configurações
/// da conta)? Um silêncio com prazo vencido sai antes de responder.
pub fn mutedNow(app: *App, ch: Id) bool {
    expire(app);
    return app.st.muted_channels.contains(ch);
}

/// O que a regra dos avisos (core/aviso.zig `notifies`) precisa saber da
/// mensagem que chegou: o que já valia (`verdict`: DM, menção, alerta,
/// ignorada), o silêncio e o nível de notificação da conta. Sem configuração
/// da conta para o lugar, fica como antes (DM, menção e alerta).
pub fn arrival(app: *App, m: types.Message, cs: *const store_mod.ChannelState, verdict: filtros.Verdict) aviso.Chegada {
    const guild = cs.info.guild;
    const important = verdict == .important;
    const gs = app.st.conta.settings(guild);
    return .{
        .own = m.author == app.store.me,
        .request = cs.info.request != .none,
        .hidden = verdict == .hidden,
        .important = important,
        .muted = mutedNow(app, m.channel),
        .ping = pingOf(app, m, guild, important),
        .regra = if (gs) |s| .{
            .level = conta.effectiveLevel(s, m.channel, cs.info.parent orelse 0),
            .suppress_everyone = s.suppress_everyone,
            .suppress_roles = s.suppress_roles,
        } else null,
    };
}

/// Nosso status é "Não perturbe"? (O toque de chamada e o som de mensagem nova
/// ficam quietos; o aviso na tela continua.)
pub fn dndNow(app: *App) bool {
    const me = app.store.user(app.store.me) orelse return false;
    return me.status == .dnd;
}

/// O que a mensagem chama, lido como no destaque (core/mencao.zig); as
/// supressões entram depois, em `conta.shouldNotify`. `important` sem menção
/// que valha e fora de DM é palavra de alerta.
fn pingOf(app: *App, m: types.Message, guild: Id, important: bool) conta.Ping {
    const ch = app.store.mentionFacts(guild, &m);
    var p: conta.Ping = .{ .dm = guild == 0, .me = ch.me, .everyone = ch.everyone, .role = ch.role };
    p.alert = important and !p.dm and !app.store.mentionsMe(guild, &m);
    return p;
}

/// O canal de DM com alguém (0 = não tem).
pub fn dmWith(app: *App, uid: Id) Id {
    for (app.store.channelsOf(0)) |ch| if (app.store.channel(ch)) |cs| {
        if (!cs.info.group and cs.info.recipient == uid) return ch;
    };
    return 0;
}
