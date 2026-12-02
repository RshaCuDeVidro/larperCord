//! Os cookies que o discord.com põe (`__dcfduid`, `__sdcfduid`, os da Cloudflare como
//! `__cfruid`, `_cfuvid` e `cf_clearance`), guardados e devolvidos como um navegador
//! faz: sem eles, cada abertura do app parece um aparelho novo, sem história nenhuma.
//!
//! Aqui fica só a lógica (RFC 6265, do jeito do Chrome): ler o `Set-Cookie`, escolher
//! os que vão num pedido e o formato do arquivo. Sem rede nem disco, testado no `zig
//! build test`. Quem guarda por conta, manda só para o discord.com e apaga junto com a
//! conta é o net/identidade.zig.
const std = @import("std");

/// O Discord e a Cloudflare põem uns poucos; um navegador guarda bem mais, mas
/// passar disto já não é deles.
pub const max = 16;
/// Nome, valor e caminho de um cookie (os do Discord e da Cloudflare têm poucas
/// centenas de bytes). Maior que isso fica de fora.
const cap = 1024;
/// O Chrome não deixa um cookie viver mais que 400 dias.
pub const max_vida_s: i64 = 400 * 24 * 60 * 60;
/// Um prazo que só andou isto não vale regravar o arquivo.
const folga_s: i64 = 24 * 60 * 60;

pub const Cookie = struct {
    buf: [cap]u8 = undefined,
    name_len: u16 = 0,
    value_len: u16 = 0,
    path_len: u16 = 0,
    /// Segundos Unix. 0 = de sessão: fica só na memória, como o navegador.
    expires: i64 = 0,

    pub fn name(k: *const Cookie) []const u8 {
        return k.buf[0..k.name_len];
    }
    pub fn value(k: *const Cookie) []const u8 {
        return k.buf[k.name_len..][0..k.value_len];
    }
    pub fn path(k: *const Cookie) []const u8 {
        return k.buf[k.name_len + k.value_len ..][0..k.path_len];
    }
    pub fn persistent(k: *const Cookie) bool {
        return k.expires != 0;
    }

    fn make(n: []const u8, v: []const u8, p: []const u8, expires: i64) ?Cookie {
        if (n.len + v.len + p.len > cap) return null;
        var k: Cookie = .{ .name_len = @intCast(n.len), .value_len = @intCast(v.len), .path_len = @intCast(p.len), .expires = expires };
        @memcpy(k.buf[0..n.len], n);
        @memcpy(k.buf[n.len..][0..v.len], v);
        @memcpy(k.buf[n.len + v.len ..][0..p.len], p);
        return k;
    }
};

/// O que um `Set-Cookie` mudou: nada, só a memória, ou o que vai para o disco.
pub const Mudou = enum(u2) {
    nada,
    sessao,
    disco,

    pub fn junta(a: Mudou, b: Mudou) Mudou {
        return @enumFromInt(@max(@intFromEnum(a), @intFromEnum(b)));
    }
};

/// Um `Set-Cookie` já lido.
pub const SetCookie = struct {
    name: []const u8,
    value: []const u8,
    path: []const u8,
    /// 0 = de sessão.
    expires: i64,
    /// O servidor está apagando (prazo no passado ou Max-Age <= 0).
    apagar: bool,
};

/// Lê o valor de um `Set-Cookie` de uma resposta a `req_path` (o caminho da URL, sem a
/// consulta). null = recusado: malformado, de outro domínio ou grande demais.
pub fn parseSetCookie(line: []const u8, req_path: []const u8, now: i64) ?SetCookie {
    var parts = std.mem.splitScalar(u8, line, ';');
    const pair = parts.first();
    const eq = std.mem.indexOfScalar(u8, pair, '=') orelse return null;
    const n = std.mem.trim(u8, pair[0..eq], " \t");
    const v = std.mem.trim(u8, pair[eq + 1 ..], " \t");
    if (!validName(n) or !validValue(v)) return null;
    var max_age: ?i64 = null;
    var expires_at: ?i64 = null;
    var p: ?[]const u8 = null;
    while (parts.next()) |raw| {
        const a = std.mem.trim(u8, raw, " \t");
        const ae = std.mem.indexOfScalar(u8, a, '=');
        const key = std.mem.trim(u8, a[0 .. ae orelse a.len], " \t");
        const val = if (ae) |i| std.mem.trim(u8, a[i + 1 ..], " \t") else "";
        // Atributo repetido: vale o último, como manda a RFC.
        if (std.ascii.eqlIgnoreCase(key, "max-age")) {
            max_age = parseMaxAge(val) orelse max_age;
        } else if (std.ascii.eqlIgnoreCase(key, "expires")) {
            expires_at = parseDate(val) orelse expires_at;
        } else if (std.ascii.eqlIgnoreCase(key, "domain")) {
            // Só o próprio discord.com (com ou sem o ponto na frente): um cookie para
            // outro site, ou só para um subdomínio, não é desta API.
            const d = std.mem.trimStart(u8, val, ".");
            if (d.len > 0 and !std.ascii.eqlIgnoreCase(d, "discord.com")) return null;
        } else if (std.ascii.eqlIgnoreCase(key, "path")) {
            p = if (val.len > 0 and val[0] == '/' and validPath(val)) val else null;
        }
    }
    var exp: i64 = 0;
    var apagar = false;
    if (max_age) |ma| {
        if (ma <= 0) apagar = true else exp = now +| @min(ma, max_vida_s);
    } else if (expires_at) |t| {
        if (t <= now) apagar = true else exp = @min(t, now +| max_vida_s);
    }
    return .{ .name = n, .value = v, .path = p orelse defaultPath(req_path), .expires = exp, .apagar = apagar };
}

fn parseMaxAge(s: []const u8) ?i64 {
    if (s.len == 0) return null;
    const neg = s[0] == '-';
    const digits = if (neg) s[1..] else s;
    if (digits.len == 0) return null;
    for (digits) |ch| if (!std.ascii.isDigit(ch)) return null;
    const v = std.fmt.parseInt(i64, digits[0..@min(digits.len, 12)], 10) catch return null;
    return if (neg) -v else v;
}

/// Um token HTTP: o nome não leva separador nenhum.
fn validName(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (ch <= 0x20 or ch >= 0x7f) return false;
        if (std.mem.indexOfScalar(u8, "()<>@,;:\\\"/[]?={}", ch) != null) return false;
    }
    return true;
}

/// O valor pode vir entre aspas (e volta como veio); dentro, nada de espaço, aspas,
/// vírgula, ponto e vírgula ou barra invertida.
fn validValue(raw: []const u8) bool {
    const s = if (raw.len >= 2 and raw[0] == '"' and raw[raw.len - 1] == '"') raw[1 .. raw.len - 1] else raw;
    for (s) |ch| {
        if (ch <= 0x20 or ch >= 0x7f) return false;
        if (ch == '"' or ch == ',' or ch == ';' or ch == '\\') return false;
    }
    return true;
}

fn validPath(s: []const u8) bool {
    if (s.len > 256) return false;
    for (s) |ch| if (ch < 0x20 or ch >= 0x7f) return false;
    return true;
}

/// O caminho padrão (RFC 6265 5.1.4): o do pedido até a última barra.
pub fn defaultPath(req_path: []const u8) []const u8 {
    if (req_path.len == 0 or req_path[0] != '/') return "/";
    const last = std.mem.lastIndexOfScalar(u8, req_path, '/').?;
    return if (last == 0) "/" else req_path[0..last];
}

/// O cookie de `cookie_path` vai num pedido a `req_path` (RFC 6265 5.1.4)?
pub fn pathMatches(req_path: []const u8, cookie_path: []const u8) bool {
    if (std.mem.eql(u8, req_path, cookie_path)) return true;
    if (!std.mem.startsWith(u8, req_path, cookie_path)) return false;
    return cookie_path[cookie_path.len - 1] == '/' or req_path[cookie_path.len] == '/';
}

/// Uma data de `Expires` como os navegadores leem (RFC 6265 5.1.1): aceita
/// "Mon, 01 Dec 2031 16:17:41 GMT", "Mon, 01-Dec-2031 ..." e os formatos antigos.
pub fn parseDate(s: []const u8) ?i64 {
    var hms: ?[3]u32 = null;
    var dia: ?u32 = null;
    var mes: ?u32 = null;
    var ano: ?u32 = null;
    var i: usize = 0;
    while (i < s.len) {
        while (i < s.len and isDelim(s[i])) i += 1;
        const start = i;
        while (i < s.len and !isDelim(s[i])) i += 1;
        const tok = s[start..i];
        if (tok.len == 0) continue;
        if (hms == null) if (parseTime(tok)) |t| {
            hms = t;
            continue;
        };
        if (dia == null) if (leadingDigits(tok, 1, 2)) |d| {
            dia = d;
            continue;
        };
        if (mes == null) if (monthOf(tok)) |m| {
            mes = m;
            continue;
        };
        if (ano == null) if (leadingDigits(tok, 2, 4)) |y| {
            ano = y;
            continue;
        };
    }
    const t = hms orelse return null;
    const d = dia orelse return null;
    const m = mes orelse return null;
    var y = ano orelse return null;
    if (y >= 70 and y <= 99) y += 1900 else if (y <= 69) y += 2000;
    if (y < 1601 or d < 1 or d > diasNoMes(y, m) or t[0] > 23 or t[1] > 59 or t[2] > 59) return null;
    return diasDesde1970(y, m, d) * 86400 + @as(i64, t[0]) * 3600 + @as(i64, t[1]) * 60 + t[2];
}

fn isDelim(ch: u8) bool {
    return ch == 0x09 or (ch >= 0x20 and ch <= 0x2f) or (ch >= 0x3b and ch <= 0x40) or (ch >= 0x5b and ch <= 0x60) or (ch >= 0x7b and ch <= 0x7e);
}

/// `min`..`max` dígitos no começo, seguidos do fim ou de algo que não é dígito.
fn leadingDigits(tok: []const u8, min: usize, maxd: usize) ?u32 {
    var n: usize = 0;
    while (n < tok.len and std.ascii.isDigit(tok[n])) n += 1;
    if (n < min or n > maxd) return null;
    return std.fmt.parseInt(u32, tok[0..n], 10) catch null;
}

fn parseTime(tok: []const u8) ?[3]u32 {
    var out: [3]u32 = undefined;
    var rest = tok;
    for (0..3) |k| {
        var n: usize = 0;
        while (n < rest.len and std.ascii.isDigit(rest[n])) n += 1;
        if (n < 1 or n > 2) return null;
        out[k] = std.fmt.parseInt(u32, rest[0..n], 10) catch return null;
        rest = rest[n..];
        if (k < 2) {
            if (rest.len == 0 or rest[0] != ':') return null;
            rest = rest[1..];
        }
    }
    if (rest.len > 0 and std.ascii.isDigit(rest[0])) return null;
    return out;
}

fn monthOf(tok: []const u8) ?u32 {
    if (tok.len < 3) return null;
    const names = [_][]const u8{ "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec" };
    for (names, 1..) |nm, k| if (std.ascii.eqlIgnoreCase(tok[0..3], nm)) return @intCast(k);
    return null;
}

fn bissexto(y: u32) bool {
    return (y % 4 == 0 and y % 100 != 0) or y % 400 == 0;
}

fn diasNoMes(y: u32, m: u32) u32 {
    const dias = [_]u32{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    return if (m == 2 and bissexto(y)) 29 else dias[m - 1];
}

/// Dias desde 1970-01-01 (o algoritmo "days from civil").
fn diasDesde1970(y0: u32, m: u32, d: u32) i64 {
    const y: i64 = @as(i64, y0) - @intFromBool(m <= 2);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp: i64 = if (m > 2) m - 3 else m + 9;
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// Os cookies de uma conta (só do discord.com), do mais velho para o mais novo.
pub const Jar = struct {
    items: [max]Cookie = undefined,
    len: usize = 0,

    pub fn slice(j: *const Jar) []const Cookie {
        return j.items[0..j.len];
    }

    pub fn clear(j: *Jar) void {
        std.crypto.secureZero(u8, std.mem.sliceAsBytes(j.items[0..j.len]));
        j.len = 0;
    }

    fn find(j: *const Jar, n: []const u8, p: []const u8) ?usize {
        for (j.items[0..j.len], 0..) |*k, i| {
            if (std.mem.eql(u8, k.name(), n) and std.mem.eql(u8, k.path(), p)) return i;
        }
        return null;
    }

    fn remove(j: *Jar, i: usize) void {
        std.mem.copyForwards(Cookie, j.items[i .. j.len - 1], j.items[i + 1 .. j.len]);
        j.len -= 1;
        std.crypto.secureZero(u8, std.mem.asBytes(&j.items[j.len]));
    }

    /// Tira os vencidos.
    fn expire(j: *Jar, now: i64) Mudou {
        var out: Mudou = .nada;
        var i: usize = 0;
        while (i < j.len) {
            const k = &j.items[i];
            if (k.persistent() and k.expires <= now) {
                j.remove(i);
                out = .disco;
            } else i += 1;
        }
        return out;
    }

    /// Um `Set-Cookie` de uma resposta do discord.com a `req_path`.
    pub fn set(j: *Jar, line: []const u8, req_path: []const u8, now: i64) Mudou {
        var out = j.expire(now);
        const sc = parseSetCookie(line, req_path, now) orelse return out;
        const at = j.find(sc.name, sc.path);
        const old_persistent = if (at) |i| j.items[i].persistent() else false;
        if (sc.apagar) {
            if (at) |i| {
                j.remove(i);
                out = out.junta(if (old_persistent) .disco else .sessao);
            }
            return out;
        }
        const novo = Cookie.make(sc.name, sc.value, sc.path, sc.expires) orelse return out;
        if (at) |i| {
            const k = &j.items[i];
            if (std.mem.eql(u8, k.value(), sc.value)) {
                // Renovado com o mesmo valor: fica no lugar dele na ordem.
                const andou = k.persistent() != novo.persistent() or @abs(k.expires - novo.expires) > folga_s;
                k.* = novo;
                return out.junta(if (andou) .disco else .nada);
            }
            // Valor novo conta como cookie novo (vai para o fim, como no Chrome).
            j.remove(i);
        } else if (j.len == max) {
            // Cheio: sai o de sessão mais velho; sem nenhum, o mais velho de todos.
            var victim: usize = 0;
            for (j.items[0..j.len], 0..) |*k, i| if (!k.persistent()) {
                victim = i;
                break;
            };
            if (j.items[victim].persistent()) out = out.junta(.disco);
            j.remove(victim);
        }
        j.items[j.len] = novo;
        j.len += 1;
        return out.junta(if (novo.persistent() or old_persistent) .disco else .sessao);
    }

    /// Os que vão num pedido a `req_path`, na ordem do Chrome: caminho mais comprido
    /// primeiro e, empatados, o mais velho. Devolve os índices em `out`.
    pub fn forRequest(j: *const Jar, req_path: []const u8, now: i64, out: *[max]u8) []const u8 {
        var n: usize = 0;
        for (j.items[0..j.len], 0..) |*k, i| {
            if (k.persistent() and k.expires <= now) continue;
            if (!pathMatches(req_path, k.path())) continue;
            out[n] = @intCast(i);
            n += 1;
        }
        // Inserção estável: poucos itens.
        var a: usize = 1;
        while (a < n) : (a += 1) {
            const x = out[a];
            var b = a;
            while (b > 0 and j.items[out[b - 1]].path_len < j.items[x].path_len) : (b -= 1) out[b] = out[b - 1];
            out[b] = x;
        }
        return out[0..n];
    }

    /// "a=1; b=2" para um cabeçalho `Cookie` só (HTTP/1.1). null = nenhum.
    pub fn header(j: *const Jar, req_path: []const u8, now: i64, buf: []u8) ?[]const u8 {
        var idx: [max]u8 = undefined;
        const list = j.forRequest(req_path, now, &idx);
        if (list.len == 0) return null;
        var w: std.Io.Writer = .fixed(buf);
        for (list, 0..) |i, n| {
            const k = &j.items[i];
            w.print("{s}{s}={s}", .{ if (n > 0) "; " else "", k.name(), k.value() }) catch return null;
        }
        return w.buffered();
    }

    /// Os persistentes, uma linha cada: nome, valor, caminho e prazo, separados por tab.
    pub fn write(j: *const Jar, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        for (j.items[0..j.len]) |*k| {
            if (!k.persistent()) continue;
            try out.print(gpa, "{s}\t{s}\t{s}\t{d}\n", .{ k.name(), k.value(), k.path(), k.expires });
        }
    }

    /// O contrário de `write`: o que não dá para ler, já venceu ou passou do limite fica
    /// de fora. Os de antes saem.
    pub fn load(j: *Jar, data: []const u8, now: i64) void {
        j.clear();
        var lines = std.mem.splitScalar(u8, data, '\n');
        while (lines.next()) |line| {
            if (j.len == max) break;
            var f = std.mem.splitScalar(u8, line, '\t');
            const n = f.next() orelse continue;
            const v = f.next() orelse continue;
            const p = f.next() orelse continue;
            const e = std.fmt.parseInt(i64, f.next() orelse continue, 10) catch continue;
            if (f.next() != null) continue;
            if (!validName(n) or !validValue(v) or p.len == 0 or p[0] != '/' or !validPath(p)) continue;
            if (e <= now or e > now +| max_vida_s) continue;
            if (j.find(n, p) != null) continue;
            j.items[j.len] = Cookie.make(n, v, p, e) orelse continue;
            j.len += 1;
        }
    }

    /// Junta `other` por cima deste (os de `other` são mais novos).
    pub fn merge(j: *Jar, other: *const Jar, now: i64) void {
        for (other.items[0..other.len]) |*k| {
            if (k.persistent() and k.expires <= now) continue;
            if (j.find(k.name(), k.path())) |i| j.remove(i) else if (j.len == max) j.remove(0);
            j.items[j.len] = k.*;
            j.len += 1;
        }
    }
};

/// O ID da conta de um token de usuário, pela primeira parte dele (o ID em base64).
/// null = um token sem essa parte (aí os cookies ficam só na memória).
pub fn contaDoToken(token: []const u8) ?u64 {
    const head = token[0 .. std.mem.indexOfScalar(u8, token, '.') orelse return null];
    return contaDaCabeca(head);
}

fn contaDaCabeca(head: []const u8) ?u64 {
    if (head.len == 0 or head.len > 32) return null;
    var buf: [24]u8 = undefined;
    const trimmed = std.mem.trimEnd(u8, head, "=");
    for ([_]std.base64.Base64Decoder{ std.base64.standard_no_pad.Decoder, std.base64.url_safe_no_pad.Decoder }) |dec| {
        const n = dec.calcSizeForSlice(trimmed) catch continue;
        if (n == 0 or n > buf.len) continue;
        dec.decode(buf[0..n], trimmed) catch continue;
        for (buf[0..n]) |ch| if (!std.ascii.isDigit(ch)) return null;
        const id = std.fmt.parseInt(u64, buf[0..n], 10) catch return null;
        return if (id == 0) null else id;
    }
    return null;
}

test "cookies: o Set-Cookie do Discord e da Cloudflare" {
    const now: i64 = 1796228261; // 2026-12-02 16:17:41
    const a = parseSetCookie("__dcfduid=0a1b2c; Expires=Mon, 01 Dec 2031 16:17:41 GMT; Max-Age=157680000; Path=/; Secure; HttpOnly; SameSite=Lax", "/app", now).?;
    try std.testing.expectEqualStrings("__dcfduid", a.name);
    try std.testing.expectEqualStrings("0a1b2c", a.value);
    try std.testing.expectEqualStrings("/", a.path);
    // O Max-Age manda, e ninguém vive mais de 400 dias.
    try std.testing.expectEqual(now + max_vida_s, a.expires);
    // Sem Max-Age, o Expires (com traço ou espaço); sem os dois, é de sessão.
    const b = parseSetCookie("x=1; Expires=Thu, 03-Dec-2026 16:17:41 GMT; Path=/api", "/api/v9/x", now).?;
    try std.testing.expectEqual(now + 86400, b.expires);
    try std.testing.expectEqualStrings("/api", b.path);
    const s = parseSetCookie("_cfuvid=abc.def-123_456; HttpOnly; SameSite=None; Secure; Path=/; Domain=discord.com", "/api/v9/experiments", now).?;
    try std.testing.expectEqual(@as(i64, 0), s.expires);
    try std.testing.expect(!s.apagar);
    // Caminho padrão: o do pedido até a última barra.
    try std.testing.expectEqualStrings("/api/v9", parseSetCookie("y=2", "/api/v9/experiments", now).?.path);
    // Apagar: prazo no passado ou Max-Age zero.
    try std.testing.expect(parseSetCookie("x=; Max-Age=0; Path=/", "/", now).?.apagar);
    try std.testing.expect(parseSetCookie("x=1; Expires=Thu, 01 Jan 1970 00:00:00 GMT", "/", now).?.apagar);
    // Recusados: outro domínio, sem nome, valor com espaço.
    try std.testing.expect(parseSetCookie("x=1; Domain=evil.example", "/", now) == null);
    try std.testing.expect(parseSetCookie("x=1; Domain=cdn.discord.com", "/", now) == null);
    try std.testing.expect(parseSetCookie("x=1; Domain=.discord.com", "/", now) != null);
    try std.testing.expect(parseSetCookie("=1", "/", now) == null);
    try std.testing.expect(parseSetCookie("semigual", "/", now) == null);
    try std.testing.expect(parseSetCookie("x=a b", "/", now) == null);
    try std.testing.expect(parseSetCookie("x=\"citado\"", "/", now) != null);
}

test "cookies: datas do Expires" {
    try std.testing.expectEqual(@as(?i64, 1953908261), parseDate("Mon, 01 Dec 2031 16:17:41 GMT"));
    try std.testing.expectEqual(@as(?i64, 1953908261), parseDate("Mon, 01-Dec-2031 16:17:41 GMT"));
    try std.testing.expectEqual(@as(?i64, 784111777), parseDate("Sunday, 06-Nov-94 08:49:37 GMT"));
    try std.testing.expectEqual(@as(?i64, 784111777), parseDate("Sun Nov  6 08:49:37 1994"));
    try std.testing.expectEqual(@as(?i64, 0), parseDate("Thu, 01 Jan 1970 00:00:00 GMT"));
    try std.testing.expectEqual(@as(?i64, 951782400), parseDate("Tue, 29 Feb 2000 00:00:00 GMT"));
    try std.testing.expect(parseDate("Wed, 29 Feb 2001 00:00:00 GMT") == null);
    try std.testing.expect(parseDate("Mon, 01 Dec 2031 25:00:00 GMT") == null);
    try std.testing.expect(parseDate("amanhã") == null);
    try std.testing.expect(parseDate("") == null);
}

test "cookies: guardar, renovar, apagar e a ordem do Chrome" {
    var j: Jar = .{};
    const now: i64 = 1796228261;
    try std.testing.expectEqual(Mudou.disco, j.set("__dcfduid=a1; Max-Age=1000; Path=/", "/app", now));
    try std.testing.expectEqual(Mudou.sessao, j.set("__cfruid=c1; Path=/", "/api/v10/x", now));
    try std.testing.expectEqual(Mudou.disco, j.set("api=z; Max-Age=1000; Path=/api", "/api/v10/x", now));
    // O mesmo valor com o prazo quase igual: nada para gravar, e o lugar não muda.
    try std.testing.expectEqual(Mudou.nada, j.set("__dcfduid=a1; Max-Age=1100; Path=/", "/", now));
    var b: [256]u8 = undefined;
    try std.testing.expectEqualStrings("api=z; __dcfduid=a1; __cfruid=c1", j.header("/api/v10/users/@me", now, &b).?);
    try std.testing.expectEqualStrings("__dcfduid=a1; __cfruid=c1", j.header("/app", now, &b).?);
    // Valor novo vai para o fim; o "/apix" não casa com "/api".
    try std.testing.expectEqual(Mudou.disco, j.set("__dcfduid=a2; Max-Age=1000; Path=/", "/", now));
    try std.testing.expectEqualStrings("__cfruid=c1; __dcfduid=a2", j.header("/apix", now, &b).?);
    // Apagado pelo servidor; e os vencidos somem sozinhos.
    try std.testing.expectEqual(Mudou.sessao, j.set("__cfruid=; Max-Age=0; Path=/", "/", now));
    try std.testing.expectEqualStrings("api=z; __dcfduid=a2", j.header("/api/x", now, &b).?);
    try std.testing.expect(j.header("/api/x", now + 2000, &b) == null);
    try std.testing.expectEqual(Mudou.disco, j.set("outro=1", "/", now + 2000));
    try std.testing.expectEqual(@as(usize, 1), j.len);
}

test "cookies: arquivo só com os persistentes, e o limite" {
    var j: Jar = .{};
    const now: i64 = 1796228261;
    _ = j.set("__dcfduid=a1; Max-Age=1000; Path=/", "/", now);
    _ = j.set("__cfruid=sessao; Path=/", "/", now);
    _ = j.set("cf_clearance=x.y-z_1; Max-Age=500; Path=/", "/", now);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try j.write(&out, std.testing.allocator);
    try std.testing.expectEqualStrings("__dcfduid\ta1\t/\t1796229261\ncf_clearance\tx.y-z_1\t/\t1796228761\n", out.items);
    var k: Jar = .{};
    k.load(out.items, now);
    try std.testing.expectEqual(@as(usize, 2), k.len);
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("__dcfduid=a1; cf_clearance=x.y-z_1", k.header("/", now, &b).?);
    // Vencido, linha quebrada ou com tab a mais: fora.
    k.load("a\t1\t/\t10\nb\t2\t/\nc\t3\t/\t1796229261\tx\nd\t4\t/\t1796229261\n", now);
    try std.testing.expectEqual(@as(usize, 1), k.len);
    try std.testing.expectEqualStrings("d", k.items[0].name());
    // Cheio: o de sessão mais velho dá lugar.
    var c: Jar = .{};
    var nb: [32]u8 = undefined;
    for (0..max) |i| _ = c.set(std.fmt.bufPrint(&nb, "p{d}=1; Max-Age=60", .{i}) catch unreachable, "/", now);
    _ = c.set("sessao=1", "/", now);
    try std.testing.expectEqual(@as(usize, max), c.len);
    try std.testing.expectEqualStrings("p1", c.items[0].name());
    try std.testing.expectEqual(Mudou.sessao, c.set("outra=1", "/", now));
    try std.testing.expectEqualStrings("p1", c.items[0].name());
    try std.testing.expectEqualStrings("outra", c.items[max - 1].name());
    // Juntar: o de fora ganha.
    var d: Jar = .{};
    _ = d.set("p1=novo; Max-Age=60", "/", now);
    c.merge(&d, now);
    try std.testing.expectEqualStrings("p1", c.items[max - 1].name());
    try std.testing.expectEqualStrings("novo", c.items[max - 1].value());
}

test "cookies: a conta pela primeira parte do token" {
    // Só a parte do ID (base64 de "123456789012345678"), sem o resto do token.
    try std.testing.expectEqual(@as(?u64, 123456789012345678), contaDaCabeca("MTIzNDU2Nzg5MDEyMzQ1Njc4"));
    try std.testing.expectEqual(@as(?u64, 123456), contaDaCabeca("MTIzNDU2"));
    try std.testing.expectEqual(@as(?u64, null), contaDaCabeca("bmFvLWUtaWQ"));
    try std.testing.expectEqual(@as(?u64, null), contaDaCabeca(""));
    try std.testing.expectEqual(@as(?u64, null), contaDoToken("sem-ponto-nenhum"));
}
