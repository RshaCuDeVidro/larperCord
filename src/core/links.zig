//! Links do Discord dentro do texto: mensagem/canal (abrem aqui) e convite
//! (cartão com "Abrir no navegador"; entrar pelo app arrisca a conta). E os links
//! discord:// que o sistema manda para o app (`parseDestino`): o mesmo caminho das páginas
//! do discord.com, depois de discord://-/, discord:/// ou discord://discord.com/.
const std = @import("std");
const Id = @import("types.zig").Id;

pub const MessageLink = struct {
    /// 0 = "@me" (mensagem direta).
    guild: Id,
    channel: Id,
    /// 0 = link do canal, sem mensagem.
    message: Id = 0,
};

/// Código de convite em tamanho fixo (vai em ação, comando e evento sem alocar).
pub const InviteCode = struct {
    buf: [31]u8 = undefined,
    len: u8 = 0,

    pub fn init(s: []const u8) InviteCode {
        var c: InviteCode = .{};
        const n = @min(s.len, c.buf.len);
        @memcpy(c.buf[0..n], s[0..n]);
        c.len = @intCast(n);
        return c;
    }

    pub fn slice(c: *const InviteCode) []const u8 {
        return c.buf[0..c.len];
    }
};

/// A janela "Entrar em um servidor" só pergunta ao Discord pelo convite quando a pessoa para
/// de digitar por `espera_convite_ms` e o código tem pelo menos `min_codigo_convite`
/// letras: antes, cada tecla buscava um convite (o "a", o "ab", o "abc"…).
pub const espera_convite_ms: i64 = 400;
pub const min_codigo_convite = 2;

pub fn buscarConvite(code_len: usize, parado_ms: i64) bool {
    return code_len >= min_codigo_convite and parado_ms >= espera_convite_ms;
}

test "convite digitado: espera parar de digitar e um código de 2 letras" {
    try std.testing.expect(!buscarConvite(8, 0));
    try std.testing.expect(!buscarConvite(8, 399));
    try std.testing.expect(buscarConvite(8, 400));
    try std.testing.expect(!buscarConvite(1, 5000));
    try std.testing.expect(buscarConvite(2, 5000));
}

/// O caminho depois de `https://host/`, se o host é um dos nossos.
fn pathOf(url: []const u8, hosts: []const []const u8) ?[]const u8 {
    var rest = url;
    if (std.ascii.startsWithIgnoreCase(rest, "https://")) {
        rest = rest[8..];
    } else if (std.ascii.startsWithIgnoreCase(rest, "http://")) {
        rest = rest[7..];
    } else return null;
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    const host = rest[0..slash];
    for (hosts) |h| if (std.ascii.eqlIgnoreCase(host, h)) {
        var path = rest[slash + 1..];
        // Sem query, âncora nem a barra do fim.
        if (std.mem.indexOfAny(u8, path, "?#")) |i| path = path[0..i];
        return std.mem.trimEnd(u8, path, "/");
    };
    return null;
}

const site_hosts = [_][]const u8{
    "discord.com",     "www.discord.com",     "ptb.discord.com",     "canary.discord.com",
    "discordapp.com",  "www.discordapp.com",  "ptb.discordapp.com",  "canary.discordapp.com",
};

fn snowflake(s: []const u8) ?Id {
    if (s.len == 0 or s.len > 20) return null;
    const v = std.fmt.parseInt(Id, s, 10) catch return null;
    return if (v == 0) null else v;
}

/// `discord.com/channels/G/C` ou `.../G/C/M` (G pode ser `@me`), e o de uma thread,
/// `.../G/P/threads/T` ou `.../threads/T/M` (abre a thread T).
pub fn parseMessage(url: []const u8) ?MessageLink {
    const path = pathOf(url, &site_hosts) orelse return null;
    return channelPath(path);
}

/// O caminho de um canal, sem o host: "channels/G/C[/M]" ou "channels/G/P/threads/T[/M]".
fn channelPath(path: []const u8) ?MessageLink {
    var it = std.mem.splitScalar(u8, path, '/');
    if (!std.mem.eql(u8, it.next() orelse return null, "channels")) return null;
    const gs = it.next() orelse return null;
    const guild: Id = if (std.mem.eql(u8, gs, "@me")) 0 else snowflake(gs) orelse return null;
    var channel = snowflake(it.next() orelse return null) orelse return null;
    var msg = it.next();
    if (msg) |m| if (std.mem.eql(u8, m, "threads")) {
        // O canal de cima (P) só diz onde a thread mora: quem abre é a própria thread.
        if (guild == 0) return null;
        channel = snowflake(it.next() orelse return null) orelse return null;
        msg = it.next();
    };
    if (it.next() != null) return null;
    return .{ .guild = guild, .channel = channel, .message = if (msg) |m| snowflake(m) orelse return null else 0 };
}

// --- discord:// ---------------------------------------------------------------------

/// Para onde um link do Discord leva, no modelo do app (um link discord:// ou um
/// https://discord.com/... passado ao abrir; ver app_links.zig).
pub const Destino = union(enum) {
    /// Um canal ou uma thread, e a mensagem (0: o fim do canal).
    canal: MessageLink,
    /// `channels/G` sem canal, ou um evento do servidor: o servidor.
    servidor: Id,
    /// `discord://` sozinho, `channels/@me`, `app`: só a janela.
    inicio,
    convite: InviteCode,
    /// O perfil de alguém.
    usuario: Id,
    /// Uma página do Discord que o app não tem (a loja, as configurações, a descoberta…):
    /// abre no navegador em https://discord.com/<caminho>. O caminho já foi conferido.
    web: []const u8,
};

/// As páginas do Discord que vão para o navegador. O resto (login, oauth2, handoff…) não
/// sai do app: um link de fora não abre uma página de conta sozinho.
const web_routes = [_][]const u8{
    "store",    "shop",  "library",  "guild-discovery", "discovery",     "servers",
    "settings", "nitro", "download", "activities",      "quests",        "quest-home",
    "billing",  "apps",  "app-directory", "application-directory",
};

/// O caminho de um link discord://, sem o "host" que vem antes: "-" (o que o app do Discord
/// usa), vazio (discord:///channels…), um dos hosts do site, ou nenhum (discord://channels…
/// e discord:/channels…). Nulo: não é discord://.
fn deepPath(url: []const u8) ?[]const u8 {
    if (!std.ascii.startsWithIgnoreCase(url, "discord:")) return null;
    var rest = url["discord:".len..];
    if (std.mem.startsWith(u8, rest, "//")) {
        rest = rest[2..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        const host = rest[0..slash];
        const known = host.len == 0 or std.mem.eql(u8, host, "-") or for (site_hosts) |h| {
            if (std.ascii.eqlIgnoreCase(host, h)) break true;
        } else false;
        if (std.ascii.eqlIgnoreCase(host, "discord.gg") or std.ascii.eqlIgnoreCase(host, "www.discord.gg")) {
            // discord://discord.gg/codigo: o mesmo convite (parseDestino olha o host).
            return if (slash < rest.len) rest[slash + 1 ..] else "";
        }
        // Sem host conhecido, o que parece host é a primeira parte do caminho.
        if (known) rest = if (slash < rest.len) rest[slash + 1 ..] else "";
    }
    return std.mem.trimStart(u8, rest, "/");
}

/// Tira query e âncora, a barra do fim e decodifica %XX (o "@" de @me às vezes vem %40).
/// Nulo: um %XX quebrado ou que decodifica um caractere de controle.
fn cleanPath(buf: []u8, raw_in: []const u8) ?[]const u8 {
    var raw = raw_in;
    if (std.mem.indexOfAny(u8, raw, "?#")) |i| raw = raw[0..i];
    raw = std.mem.trimEnd(u8, raw, "/");
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (n == buf.len) return null;
        var ch = raw[i];
        if (ch == '%') {
            if (i + 2 >= raw.len) return null;
            ch = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch return null;
            i += 2;
        }
        if (ch < 0x21 or ch == 0x7f) return null;
        buf[n] = ch;
        n += 1;
    }
    return buf[0..n];
}

/// Um link discord:// ou um https:// do Discord no modelo do app. `buf` guarda o caminho
/// decodificado (o `web` aponta para ele). Nulo: não é um link do Discord que o app saiba
/// abrir.
pub fn parseDestino(buf: []u8, url_in: []const u8) ?Destino {
    const url = std.mem.trim(u8, url_in, " \t\r\n");
    if (url.len == 0 or url.len > 2048) return null;
    const raw = deepPath(url) orelse blk: {
        // https://discord.gg/codigo e os do discord.com, como no texto da conversa.
        if (parseInvite(url)) |code| return .{ .convite = InviteCode.init(code) };
        break :blk pathOf(url, &site_hosts) orelse return null;
    };
    const path = cleanPath(buf, raw) orelse return null;
    if (path.len == 0) return .inicio;
    var it = std.mem.splitScalar(u8, path, '/');
    const route = it.next().?;
    if (std.mem.eql(u8, route, "channels")) {
        const g = it.next() orelse return .inicio;
        if (it.peek() == null) {
            if (std.mem.eql(u8, g, "@me")) return .inicio;
            return .{ .servidor = snowflake(g) orelse return null };
        }
        return .{ .canal = channelPath(path) orelse return null };
    }
    if (std.mem.eql(u8, route, "invite")) {
        const code = it.next() orelse return null;
        if (it.next() != null or !validCode(code)) return null;
        return .{ .convite = InviteCode.init(code) };
    }
    if (std.mem.eql(u8, route, "users")) {
        const id = snowflake(it.next() orelse return null) orelse return null;
        if (it.next() != null) return null;
        return .{ .usuario = id };
    }
    if (std.mem.eql(u8, route, "events")) {
        // events/G/E (e E/data): abre o servidor do evento.
        return .{ .servidor = snowflake(it.next() orelse return null) orelse return null };
    }
    if (std.mem.eql(u8, route, "app") and it.peek() == null) return .inicio;
    // Só com o host do convite (discord://discord.gg/codigo) o caminho é o código.
    if (it.peek() == null and std.ascii.startsWithIgnoreCase(url, "discord://") and isInviteHost(url) and validCode(route)) return .{ .convite = InviteCode.init(route) };
    for (web_routes) |w| if (std.mem.eql(u8, route, w)) {
        if (path.len > 200 or std.mem.indexOf(u8, path, "..") != null) return null;
        for (path) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, "-_./", ch) == null) return null;
        return .{ .web = path };
    };
    return null;
}

fn isInviteHost(url: []const u8) bool {
    const rest = url["discord://".len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    const host = rest[0..slash];
    return std.ascii.eqlIgnoreCase(host, "discord.gg") or std.ascii.eqlIgnoreCase(host, "www.discord.gg");
}

fn validCode(code: []const u8) bool {
    if (code.len == 0 or code.len > 31) return false;
    for (code) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return false;
    return true;
}

/// É um link para passar ao app (o argumento de quem abre o larperCord)? discord:// de
/// qualquer jeito, ou um https:// do Discord que o app sabe abrir.
pub fn isAppLink(arg: []const u8) bool {
    if (std.ascii.startsWithIgnoreCase(arg, "discord:")) return true;
    var b: [256]u8 = undefined;
    return (std.ascii.startsWithIgnoreCase(arg, "https://") or std.ascii.startsWithIgnoreCase(arg, "http://")) and parseDestino(&b, arg) != null;
}

/// `discord.gg/x`, `discord.com/invite/x` (e ptb., canary.). O código devolvido
/// é uma fatia de `url`.
pub fn parseInvite(url: []const u8) ?[]const u8 {
    const code = blk: {
        if (pathOf(url, &.{ "discord.gg", "www.discord.gg" })) |p| break :blk p;
        const p = pathOf(url, &site_hosts) orelse return null;
        if (!std.mem.startsWith(u8, p, "invite/")) return null;
        break :blk p[7..];
    };
    if (!validCode(code)) return null;
    return code;
}

/// `discord.gift/x` e `discord.com/gifts/x` (e ptb., canary., discordapp.com): um
/// presente (core/presente.zig). O código devolvido é uma fatia de `url`.
pub fn parseGift(url: []const u8) ?[]const u8 {
    const code = blk: {
        if (pathOf(url, &.{ "discord.gift", "www.discord.gift" })) |p| break :blk p;
        const p = pathOf(url, &site_hosts) orelse return null;
        if (!std.mem.startsWith(u8, p, "gifts/")) return null;
        break :blk p[6..];
    };
    // Só letras e números (o código de um presente não tem traço).
    if (!validCode(code) or std.mem.indexOfScalar(u8, code, '-') != null) return null;
    return code;
}

test "links de presente" {
    try std.testing.expectEqualStrings("abcDEF123", parseGift("https://discord.gift/abcDEF123").?);
    try std.testing.expectEqualStrings("abc", parseGift("https://discord.gift/abc?x=1").?);
    try std.testing.expectEqualStrings("abc", parseGift("https://discord.com/gifts/abc/").?);
    try std.testing.expectEqualStrings("abc", parseGift("https://canary.discordapp.com/gifts/abc").?);
    try std.testing.expect(parseGift("https://discord.gift/") == null);
    try std.testing.expect(parseGift("https://discord.gift/a/b") == null);
    try std.testing.expect(parseGift("https://discord.gift/a-b") == null);
    try std.testing.expect(parseGift("https://discord.gift.evil.io/abc") == null);
    try std.testing.expect(parseGift("https://discord.com/invite/abc") == null);
    try std.testing.expect(parseGift("https://evil.io/discord.gift/abc") == null);
    // Um convite não é presente, nem o contrário.
    try std.testing.expect(parseInvite("https://discord.gift/abc") == null);
}

test "links de mensagem e de canal, com os subdomínios" {
    const a = parseMessage("https://discord.com/channels/123/456/789").?;
    try std.testing.expectEqual(@as(Id, 123), a.guild);
    try std.testing.expectEqual(@as(Id, 456), a.channel);
    try std.testing.expectEqual(@as(Id, 789), a.message);
    const b = parseMessage("https://ptb.discord.com/channels/123/456").?;
    try std.testing.expectEqual(@as(Id, 0), b.message);
    try std.testing.expect(parseMessage("https://canary.discord.com/channels/1/2/3/") != null);
    try std.testing.expect(parseMessage("https://discordapp.com/channels/1/2?x=1") != null);
    const dm = parseMessage("https://discord.com/channels/@me/55/66").?;
    try std.testing.expectEqual(@as(Id, 0), dm.guild);
    try std.testing.expectEqual(@as(Id, 55), dm.channel);
    // Não são nossos: vão para o navegador.
    try std.testing.expect(parseMessage("https://discord.com/channels/123") == null);
    try std.testing.expect(parseMessage("https://discord.com/channels/1/2/3/4") == null);
    try std.testing.expect(parseMessage("https://discord.com/channels/1/abc") == null);
    try std.testing.expect(parseMessage("https://discord.com.evil.io/channels/1/2") == null);
    try std.testing.expect(parseMessage("https://evil.io/discord.com/channels/1/2") == null);
    try std.testing.expect(parseMessage("https://discord.com/store") == null);
    try std.testing.expect(parseMessage("discord.com/channels/1/2") == null);
}

test "links de convite" {
    try std.testing.expectEqualStrings("abc-9", parseInvite("https://discord.gg/abc-9").?);
    try std.testing.expectEqualStrings("abc", parseInvite("https://discord.gg/abc?event=1").?);
    try std.testing.expectEqualStrings("abc", parseInvite("https://discord.com/invite/abc/").?);
    try std.testing.expectEqualStrings("abc", parseInvite("https://canary.discord.com/invite/abc").?);
    try std.testing.expect(parseInvite("https://discord.gg/") == null);
    try std.testing.expect(parseInvite("https://discord.gg/a/b") == null);
    try std.testing.expect(parseInvite("https://discord.gg.evil.io/abc") == null);
    try std.testing.expect(parseInvite("https://discord.com/channels/1/2") == null);
    const code = InviteCode.init("abc");
    try std.testing.expectEqualStrings("abc", code.slice());
}

test "links de thread: abre a própria thread" {
    const t = parseMessage("https://discord.com/channels/1/2/threads/3/4").?;
    try std.testing.expectEqual(@as(Id, 1), t.guild);
    try std.testing.expectEqual(@as(Id, 3), t.channel);
    try std.testing.expectEqual(@as(Id, 4), t.message);
    try std.testing.expectEqual(@as(Id, 0), parseMessage("https://discord.com/channels/1/2/threads/3").?.message);
    try std.testing.expect(parseMessage("https://discord.com/channels/@me/2/threads/3") == null);
    try std.testing.expect(parseMessage("https://discord.com/channels/1/2/threads") == null);
    try std.testing.expect(parseMessage("https://discord.com/channels/1/2/threads/3/4/5") == null);
}

fn expectCanal(url: []const u8, guild: Id, channel: Id, message: Id) !void {
    var b: [256]u8 = undefined;
    const got = parseDestino(&b, url) orelse return error.SemDestino;
    try std.testing.expect(got == .canal);
    try std.testing.expectEqual(guild, got.canal.guild);
    try std.testing.expectEqual(channel, got.canal.channel);
    try std.testing.expectEqual(message, got.canal.message);
}

test "discord://: canais e mensagens em todas as formas do host" {
    try expectCanal("discord://-/channels/123/456", 123, 456, 0);
    try expectCanal("discord://-/channels/123/456/789", 123, 456, 789);
    try expectCanal("discord:///channels/@me/55", 0, 55, 0);
    try expectCanal("discord://-/channels/%40me/55/66", 0, 55, 66);
    try expectCanal("discord://discord.com/channels/1/2", 1, 2, 0);
    try expectCanal("discord://canary.discord.com/channels/1/2/3", 1, 2, 3);
    try expectCanal("DISCORD://-/channels/1/2/", 1, 2, 0);
    try expectCanal("discord://channels/1/2", 1, 2, 0);
    try expectCanal("discord:/channels/1/2", 1, 2, 0);
    try expectCanal("discord:channels/1/2", 1, 2, 0);
    try expectCanal("discord://-/channels/1/2?utm=x#y", 1, 2, 0);
    try expectCanal("  discord://-/channels/1/2\n", 1, 2, 0);
    try expectCanal("discord://-/channels/1/2/threads/3", 1, 3, 0);
    try expectCanal("discord://-/channels/1/2/threads/3/4", 1, 3, 4);
    // E os do site, passados na linha de comando.
    try expectCanal("https://discord.com/channels/9/8/7", 9, 8, 7);
    try expectCanal("https://ptb.discord.com/channels/@me/8", 0, 8, 0);
}

test "discord://: servidor, início, convite, perfil e páginas do navegador" {
    var b: [256]u8 = undefined;
    try std.testing.expectEqual(@as(Id, 1), parseDestino(&b, "discord://-/channels/1").?.servidor);
    try std.testing.expectEqual(@as(Id, 7), parseDestino(&b, "discord://-/events/7/8").?.servidor);
    for ([_][]const u8{ "discord://", "discord://-", "discord://-/", "discord:///", "discord://-/channels/@me", "discord://-/channels", "discord://-/app" }) |u|
        try std.testing.expect(parseDestino(&b, u).? == .inicio);
    try std.testing.expectEqualStrings("abc-9", parseDestino(&b, "discord:///invite/abc-9").?.convite.slice());
    try std.testing.expectEqualStrings("abc", parseDestino(&b, "discord://-/invite/abc?event=1").?.convite.slice());
    try std.testing.expectEqualStrings("xyz", parseDestino(&b, "discord://discord.gg/xyz").?.convite.slice());
    try std.testing.expectEqualStrings("xyz", parseDestino(&b, "https://discord.gg/xyz").?.convite.slice());
    try std.testing.expectEqualStrings("xyz", parseDestino(&b, "https://discord.com/invite/xyz").?.convite.slice());
    try std.testing.expectEqual(@as(Id, 42), parseDestino(&b, "discord://-/users/42").?.usuario);
    try std.testing.expectEqual(@as(Id, 42), parseDestino(&b, "https://discord.com/users/42").?.usuario);
    try std.testing.expectEqualStrings("store", parseDestino(&b, "discord://-/store").?.web);
    try std.testing.expectEqualStrings("settings/account", parseDestino(&b, "discord:///settings/account?x=1").?.web);
    try std.testing.expectEqualStrings("guild-discovery", parseDestino(&b, "discord://-/guild-discovery/").?.web);
}

test "discord://: o que não abre (lixo, páginas de conta, ids errados)" {
    var b: [256]u8 = undefined;
    for ([_][]const u8{
        "discord://-/login/handoff?key=x",
        "discord://-/oauth2/authorize?client_id=1",
        "discord://-/register",
        "discord://-/channels/1/abc",
        "discord://-/channels/abc",
        "discord://-/channels/1/2/3/4",
        "discord://-/channels/@me/2/threads/3",
        "discord://-/users/abc",
        "discord://-/users/1/2",
        "discord://-/invite/",
        "discord://-/invite/a%20b",
        "discord://-/invite/a/b",
        "discord://-/channels/1/2/%zz",
        "discord://-/channels/1/2/%4",
        "discord://-/store/../../x",
        "discord://-/store/a%00b",
        "discord://evil.com/x",
        "https://evil.com/channels/1/2",
        "https://discord.com.evil.io/channels/1/2",
        "https://discord.com/login",
        "mailto:x@y",
        "",
    }) |u| {
        if (parseDestino(&b, u) != null) {
            std.debug.print("deveria recusar: {s}\n", .{u});
            return error.Aceitou;
        }
    }
    // Comprido demais, ou maior que o buffer do caminho.
    var long: [2100]u8 = undefined;
    @memcpy(long[0.."discord://-/store/".len], "discord://-/store/");
    @memset(long["discord://-/store/".len..], 'a');
    try std.testing.expect(parseDestino(&b, &long) == null);
    try std.testing.expect(parseDestino(&b, long[0..600]) == null);
}

test "discord://: o argumento de quem abre o app" {
    try std.testing.expect(isAppLink("discord://-/channels/1/2"));
    try std.testing.expect(isAppLink("Discord:///invite/x"));
    try std.testing.expect(isAppLink("https://discord.com/channels/1/2"));
    try std.testing.expect(isAppLink("https://discord.gg/abc"));
    try std.testing.expect(!isAppLink("https://example.com/channels/1/2"));
    try std.testing.expect(!isAppLink("--theme"));
    try std.testing.expect(!isAppLink("vidro"));
}
