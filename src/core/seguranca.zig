//! Segurança e privacidade da conta no Discord: e-mail, nome de usuário e senha, a
//! autenticação em duas etapas (app autenticador, SMS, códigos de backup), os aparelhos
//! conectados, os apps autorizados, as conexões, a privacidade que mora nas
//! configurações da conta, desativar e excluir a conta e o pedido dos dados.
//!
//! Aqui ficam os tipos, os textos JSON que vão para a API, a leitura das respostas e o
//! desafio de autenticação que o Discord manda nos pedidos sensíveis (o `mfa` com o
//! `ticket`), tudo sem rede nem disco (testado no `zig build test`). A rede fica em
//! net/seguranca_net.zig, o lado do app em app_seguranca.zig e as telas em
//! ui/settings_seguranca.zig e vizinhos.
//!
//! Senha, códigos, o segredo do app autenticador, os códigos de backup e tokens andam
//! como `Segredo` (a aba Eventos do Inspetor só mostra o ponteiro e o tamanho) e são
//! zerados ao sair da memória. Os corpos JSON que levam um deles são montados num
//! buffer do tamanho certo de uma vez (sem cópias pelo caminho) e zerados por `soltar`.
const std = @import("std");
const j = @import("../net/jsonx.zig");
const captcha = @import("captcha.zig");
const conta = @import("conta.zig");
const types = @import("types.zig");
const Id = types.Id;

pub const Segredo = captcha.Segredo;

/// Zera e devolve um corpo que levou um segredo.
pub fn soltar(gpa: std.mem.Allocator, body: []u8) void {
    std.crypto.secureZero(u8, body);
    gpa.free(body);
}

/// Um texto curto sem alocação (cortado sem partir um caractere). Começa zerado: no
/// Inspetor, um vetor de bytes aparece até o primeiro zero.
pub fn Texto(comptime n: usize) type {
    return struct {
        buf: [n]u8 = @splat(0),
        len: std.math.IntFittingRange(0, n) = 0,

        const Self = @This();

        pub fn init(s: []const u8) Self {
            var t: Self = .{};
            t.set(s);
            return t;
        }

        pub fn set(t: *Self, s: []const u8) void {
            var k = @min(s.len, n);
            while (k < s.len and k > 0 and s[k] & 0xC0 == 0x80) k -= 1;
            @memset(&t.buf, 0);
            @memcpy(t.buf[0..k], s[0..k]);
            t.len = @intCast(k);
        }

        pub fn slice(t: *const Self) []const u8 {
            return t.buf[0..t.len];
        }

        pub fn eql(t: *const Self, s: []const u8) bool {
            return std.mem.eql(u8, t.slice(), s);
        }
    };
}

fn chars(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

// --- Mostrar sem mostrar -----------------------------------------------------------

/// O e-mail escondido: as duas primeiras letras, o resto em bolinhas e só o fim do
/// domínio ("an••••••@••••••.com").
pub fn mascararEmail(buf: []u8, email: []const u8) []const u8 {
    const at = std.mem.indexOfScalar(u8, email, '@') orelse return "••••••••";
    const dot = std.mem.lastIndexOfScalar(u8, email, '.') orelse email.len;
    const head = email[0..@min(2, at)];
    const tail = if (dot > at) email[dot..] else "";
    return std.fmt.bufPrint(buf, "{s}••••••@••••••{s}", .{ head, tail }) catch "••••••••";
}

/// O telefone escondido: o "+" e os quatro últimos dígitos ("+•••••••0085").
pub fn mascararTelefone(buf: []u8, phone: []const u8) []const u8 {
    var digits: usize = 0;
    for (phone) |ch| if (std.ascii.isDigit(ch)) {
        digits += 1;
    };
    if (digits < 5) return "••••";
    var w: std.Io.Writer = .fixed(buf);
    if (phone[0] == '+') w.writeByte('+') catch return "••••";
    var seen: usize = 0;
    for (phone) |ch| {
        if (!std.ascii.isDigit(ch)) continue;
        seen += 1;
        if (seen + 4 <= digits) w.writeAll("•") catch return "••••" else w.writeByte(ch) catch return "••••";
    }
    return w.buffered();
}

// --- Regras do que a pessoa digita -------------------------------------------------

/// A senha do Discord: de 8 a 72 caracteres.
pub const min_senha = 8;
pub const max_senha = 72;
/// Nome de usuário novo: de 2 a 32, letras minúsculas, números, "_" e ".".
pub const min_nome = 2;
pub const max_nome = 32;
pub const max_email = 254;

/// O que falta na senha nova (cada regra que a tela mostra com um ✓ ou um ✗).
pub const Regras = struct {
    tamanho: bool,
    confere: bool,
    diferente: bool,

    pub fn ok(r: Regras) bool {
        return r.tamanho and r.confere and r.diferente;
    }
};

pub fn regrasSenha(atual: []const u8, nova: []const u8, confirma: []const u8) Regras {
    const n = chars(nova);
    return .{
        .tamanho = n >= min_senha and n <= max_senha,
        .confere = nova.len > 0 and std.mem.eql(u8, nova, confirma),
        .diferente = nova.len > 0 and !std.mem.eql(u8, nova, atual),
    };
}

pub const NomeProblema = enum { curto, longo, caractere, pontos };

/// O que o Discord recusaria no nome de usuário (null = nada). Maiúsculas descem
/// sozinhas (`nomeBody`), então não contam.
pub fn problemaNome(nome: []const u8) ?NomeProblema {
    const t = std.mem.trim(u8, nome, " ");
    if (t.len < min_nome) return .curto;
    if (t.len > max_nome) return .longo;
    for (t) |ch| {
        const okc = std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '.';
        if (!okc) return .caractere;
    }
    if (std.mem.indexOf(u8, t, "..") != null) return .pontos;
    return null;
}

/// Um e-mail que vale a pena mandar (quem decide de verdade é o Discord).
pub fn emailOk(email: []const u8) bool {
    const t = std.mem.trim(u8, email, " ");
    if (t.len < 3 or t.len > max_email) return false;
    const at = std.mem.indexOfScalar(u8, t, '@') orelse return false;
    if (at == 0 or at + 1 >= t.len) return false;
    if (std.mem.indexOfScalarPos(u8, t, at + 1, '@') != null) return false;
    if (std.mem.indexOfScalarPos(u8, t, at + 1, '.') == null) return false;
    for (t) |ch| if (ch <= ' ' or ch == 0x7f) return false;
    return true;
}

// --- Os corpos JSON ------------------------------------------------------------------

const Valor = union(enum) { s: []const u8, b: bool, i: i64 };
const Par = struct { k: []const u8, v: Valor };

/// `{"k":"v",…}` num buffer reservado de uma vez: com segredo dentro, nenhuma cópia
/// parcial fica para trás numa realocação.
fn objeto(gpa: std.mem.Allocator, pares: []const Par) ![]u8 {
    var cap: usize = 2;
    for (pares) |p| cap += p.k.len + 4 + switch (p.v) {
        .s => |s| s.len * 6 + 2,
        .b => 5,
        .i => 21,
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer {
        std.crypto.secureZero(u8, out.allocatedSlice());
        out.deinit(gpa);
    }
    try out.ensureTotalCapacityPrecise(gpa, cap);
    out.appendAssumeCapacity('{');
    for (pares, 0..) |p, i| {
        if (i > 0) out.appendAssumeCapacity(',');
        try conta.writeString(&out, gpa, p.k);
        out.appendAssumeCapacity(':');
        switch (p.v) {
            .s => |s| try conta.writeString(&out, gpa, s),
            .b => |b| out.appendSliceAssumeCapacity(if (b) "true" else "false"),
            .i => |n| try out.print(gpa, "{d}", .{n}),
        }
    }
    out.appendAssumeCapacity('}');
    std.debug.assert(out.items.len <= cap);
    // O tamanho exato vem depois: `toOwnedSlice` encolheria copiando.
    const all = out.allocatedSlice();
    const n = out.items.len;
    out = .empty;
    if (n == all.len) return all;
    if (gpa.resize(all, n)) return all[0..n];
    const copy = gpa.alloc(u8, n) catch {
        std.crypto.secureZero(u8, all);
        gpa.free(all);
        return error.OutOfMemory;
    };
    @memcpy(copy, all[0..n]);
    std.crypto.secureZero(u8, all);
    gpa.free(all);
    return copy;
}

/// PATCH /users/@me: senha nova (a resposta traz o token novo).
pub fn senhaBody(gpa: std.mem.Allocator, atual: []const u8, nova: []const u8) ![]u8 {
    return objeto(gpa, &.{ .{ .k = "password", .v = .{ .s = atual } }, .{ .k = "new_password", .v = .{ .s = nova } } });
}

/// PATCH /users/@me: nome de usuário novo, sempre em minúsculas.
pub fn nomeBody(gpa: std.mem.Allocator, nome: []const u8, senha: []const u8) ![]u8 {
    const t = std.mem.trim(u8, nome, " ");
    var low: [max_nome]u8 = undefined;
    if (t.len > low.len) return error.TooLong;
    return objeto(gpa, &.{ .{ .k = "username", .v = .{ .s = std.ascii.lowerString(low[0..t.len], t) } }, .{ .k = "password", .v = .{ .s = senha } } });
}

/// PATCH /users/@me: e-mail novo. `email_token` vazio: o e-mail de agora não foi
/// verificado, e o Discord troca sem o código.
pub fn emailBody(gpa: std.mem.Allocator, email: []const u8, email_token: []const u8, senha: []const u8) ![]u8 {
    const t = std.mem.trim(u8, email, " ");
    if (email_token.len == 0) return objeto(gpa, &.{ .{ .k = "email", .v = .{ .s = t } }, .{ .k = "password", .v = .{ .s = senha } } });
    return objeto(gpa, &.{ .{ .k = "email", .v = .{ .s = t } }, .{ .k = "email_token", .v = .{ .s = email_token } }, .{ .k = "password", .v = .{ .s = senha } } });
}

/// POST /users/@me/email/verify-code.
pub fn codigoBody(gpa: std.mem.Allocator, code: []const u8) ![]u8 {
    return objeto(gpa, &.{.{ .k = "code", .v = .{ .s = std.mem.trim(u8, code, " ") } }});
}

/// Só a senha: SMS, desativar, excluir e o pedido dos códigos de backup.
pub fn senhaSoBody(gpa: std.mem.Allocator, senha: []const u8) ![]u8 {
    return objeto(gpa, &.{.{ .k = "password", .v = .{ .s = senha } }});
}

/// POST /users/@me/mfa/totp/enable.
pub fn totpBody(gpa: std.mem.Allocator, segredo: []const u8, codigo: []const u8, senha: []const u8) ![]u8 {
    return objeto(gpa, &.{ .{ .k = "secret", .v = .{ .s = segredo } }, .{ .k = "code", .v = .{ .s = codigo } }, .{ .k = "password", .v = .{ .s = senha } } });
}

/// POST /users/@me/mfa/codes-verification: a chave do e-mail e o nonce daquele pedido.
pub fn codigosBody(gpa: std.mem.Allocator, chave: []const u8, nonce: []const u8, regenerar: bool) ![]u8 {
    return objeto(gpa, &.{ .{ .k = "key", .v = .{ .s = std.mem.trim(u8, chave, " ") } }, .{ .k = "nonce", .v = .{ .s = nonce } }, .{ .k = "regenerate", .v = .{ .b = regenerar } } });
}

/// POST /mfa/finish.
pub fn finishBody(gpa: std.mem.Allocator, ticket: []const u8, tipo: TipoMfa, dado: []const u8) ![]u8 {
    return objeto(gpa, &.{ .{ .k = "ticket", .v = .{ .s = ticket } }, .{ .k = "mfa_type", .v = .{ .s = @tagName(tipo) } }, .{ .k = "data", .v = .{ .s = dado } } });
}

/// POST /auth/mfa/sms/send.
pub fn smsBody(gpa: std.mem.Allocator, ticket: []const u8) ![]u8 {
    return objeto(gpa, &.{.{ .k = "ticket", .v = .{ .s = ticket } }});
}

/// POST /auth/sessions/logout: de 1 a 64 sessões.
pub fn logoutBody(gpa: std.mem.Allocator, hashes: []const Hash) ![]u8 {
    if (hashes.len == 0 or hashes.len > 64) return error.Invalid;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"session_id_hashes\":[");
    for (hashes, 0..) |h, i| {
        if (i > 0) try out.append(gpa, ',');
        try conta.writeString(&out, gpa, h.slice());
    }
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

/// O que muda numa conexão: "Mostrar no perfil" ou "Mostrar como atividade".
pub const Campo = enum(u8) { visivel, atividade };

/// PATCH /users/@me/connections/{tipo}/{id}.
pub fn conexaoBody(gpa: std.mem.Allocator, campo: Campo, valor: bool) ![]u8 {
    return switch (campo) {
        .visivel => objeto(gpa, &.{.{ .k = "visibility", .v = .{ .i = @intFromBool(valor) } }}),
        .atividade => objeto(gpa, &.{.{ .k = "show_activity", .v = .{ .b = valor } }}),
    };
}

/// O tipo de uma conexão vai no caminho: só letras minúsculas, números e "-".
pub fn tipoOk(tipo: []const u8) bool {
    if (tipo.len == 0 or tipo.len > 24) return false;
    for (tipo) |ch| if (!(std.ascii.isLower(ch) or std.ascii.isDigit(ch) or ch == '-')) return false;
    return true;
}

/// /users/@me/connections/{tipo}/{id}, com o id codificado (alguns são nomes ou URLs).
pub fn conexaoPath(buf: []u8, tipo: []const u8, id: []const u8) ?[]const u8 {
    if (!tipoOk(tipo) or id.len == 0) return null;
    var enc: [200]u8 = undefined;
    const e = j.urlEncode(&enc, id);
    if (e.len == 0) return null;
    return std.fmt.bufPrint(buf, "/users/@me/connections/{s}/{s}", .{ tipo, e }) catch null;
}

/// Os tipos que dá para conectar daqui (o Discord manda o link de autorização). Os que
/// ele não deixa mais adicionar e os que têm outro caminho (domínio, contatos) ficam fora.
pub const tipos_conectaveis = [_][]const u8{
    "amazon-music", "battlenet",   "bluesky", "bungie", "crunchyroll", "ebay",    "epicgames", "facebook", "github",  "leagueoflegends",
    "mastodon",     "paypal",      "playstation", "reddit", "roblox",  "riotgames", "soundcloud", "spotify", "steam", "tiktok",
    "twitch",       "twitter",     "xbox",    "youtube",
};

/// O nome de cada tipo como o Discord escreve.
pub fn nomeTipo(tipo: []const u8) []const u8 {
    const pares = [_][2][]const u8{
        .{ "amazon-music", "Amazon Music" }, .{ "battlenet", "Battle.net" },        .{ "bluesky", "Bluesky" },
        .{ "bungie", "Bungie.net" },         .{ "crunchyroll", "Crunchyroll" },      .{ "domain", "Domain" },
        .{ "ebay", "eBay" },                 .{ "epicgames", "Epic Games" },         .{ "facebook", "Facebook" },
        .{ "github", "GitHub" },             .{ "instagram", "Instagram" },          .{ "leagueoflegends", "League of Legends" },
        .{ "mastodon", "Mastodon" },         .{ "paypal", "PayPal" },                .{ "playstation", "PlayStation Network" },
        .{ "reddit", "Reddit" },             .{ "roblox", "Roblox" },                .{ "riotgames", "Riot Games" },
        .{ "samsung", "Samsung Galaxy" },    .{ "soundcloud", "SoundCloud" },        .{ "spotify", "Spotify" },
        .{ "skype", "Skype" },               .{ "steam", "Steam" },                  .{ "tiktok", "TikTok" },
        .{ "twitch", "Twitch" },             .{ "twitter", "X (Twitter)" },          .{ "xbox", "Xbox" },
        .{ "youtube", "YouTube" },           .{ "contacts", "Contact Sync" },
    };
    for (pares) |p| if (std.mem.eql(u8, p[0], tipo)) return p[1];
    return tipo;
}

// --- O desafio de autenticação (MFA) -------------------------------------------------

/// Como confirmar: o código do app autenticador, do SMS, um código de backup, a senha
/// (quando a conta não tem outro) ou uma chave de segurança (que este app não usa).
pub const TipoMfa = enum(u8) { totp, sms, backup, password, webauthn };

pub const Metodos = packed struct(u8) {
    totp: bool = false,
    sms: bool = false,
    backup: bool = false,
    password: bool = false,
    webauthn: bool = false,
    _pad: u3 = 0,

    pub fn tem(m: Metodos, t: TipoMfa) bool {
        return switch (t) {
            .totp => m.totp,
            .sms => m.sms,
            .backup => m.backup,
            .password => m.password,
            .webauthn => m.webauthn,
        };
    }

    /// Algum que dá para usar aqui (a chave de segurança não dá).
    pub fn usavel(m: Metodos) bool {
        return m.totp or m.sms or m.backup or m.password;
    }

    /// O que a janela oferece primeiro.
    pub fn primeiro(m: Metodos) ?TipoMfa {
        for ([_]TipoMfa{ .totp, .sms, .password, .backup }) |t| if (m.tem(t)) return t;
        return null;
    }
};

/// O maior ticket que vale a pena guardar.
pub const max_ticket = 4096;

/// O pedido sensível respondeu pedindo autenticação (HTTP 401, código 60003, com o
/// objeto `mfa`): o ticket (que vai no /mfa/finish) e os jeitos aceitos.
pub const DesafioMfa = struct {
    ticket: Segredo,
    metodos: Metodos,

    pub fn deinit(d: DesafioMfa, gpa: std.mem.Allocator) void {
        d.ticket.free(gpa);
    }
};

fn ticketOk(s: []const u8) bool {
    return captcha.visivel(s, max_ticket) and std.mem.indexOfAny(u8, s, "\"\\") == null;
}

/// O desafio de uma resposta. null: não é um, ou o ticket não serve.
pub fn lerMfa(gpa: std.mem.Allocator, status: i64, body: []const u8) ?DesafioMfa {
    if (status != 401 and status != 403) return null;
    if (body.len == 0 or body.len > 64 * 1024) return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{}) catch return null;
    if (v != .object) return null;
    if ((j.int(j.get(v, "code")) orelse 0) != 60003) return null;
    const m = j.get(v, "mfa") orelse return null;
    const ticket = j.str(j.get(m, "ticket")) orelse return null;
    if (!ticketOk(ticket)) return null;
    var met: Metodos = .{};
    for (j.array(j.get(m, "methods"))) |x| {
        const t = j.str(j.get(x, "type")) orelse continue;
        const tipo = std.meta.stringToEnum(TipoMfa, t) orelse continue;
        switch (tipo) {
            .totp => {
                met.totp = true;
                if (j.get(x, "backup_codes_allowed")) |b| if (b == .bool and b.bool) {
                    met.backup = true;
                };
            },
            .sms => met.sms = true,
            .backup => met.backup = true,
            .password => met.password = true,
            .webauthn => met.webauthn = true,
        }
    }
    return .{ .ticket = Segredo.dupe(gpa, ticket) catch return null, .metodos = met };
}

/// 60003 sem o objeto `mfa`: a ação pede a autenticação em duas etapas, e a conta não
/// tem (um servidor que exige 2FA para moderar, por exemplo).
pub fn exigeMfa(status: i64, body: []const u8) bool {
    if (status != 401 and status != 403) return false;
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{}) catch return false;
    return (j.int(j.get(v, "code")) orelse 0) == 60003 and j.get(v, "mfa") == null;
}

/// O que a pessoa digitou, do jeito que o Discord quer: os 6 dígitos do app ou do SMS
/// (sem espaços), o código de backup de 8 letras e números (sem o "-", em minúsculas)
/// ou a senha como está. null: não é um código desse tipo.
pub fn normalizarCodigo(out: []u8, tipo: TipoMfa, s: []const u8) ?[]const u8 {
    switch (tipo) {
        .password => {
            if (s.len == 0 or s.len > 256 or s.len > out.len) return null;
            @memcpy(out[0..s.len], s);
            return out[0..s.len];
        },
        .webauthn => return null,
        .totp, .sms, .backup => {
            var n: usize = 0;
            for (s) |ch| {
                if (ch == ' ' or ch == '-' or ch == '\t') continue;
                if (n >= out.len) return null;
                out[n] = std.ascii.toLower(ch);
                n += 1;
            }
            const t = out[0..n];
            if (tipo == .backup) {
                if (n != 8) return null;
                for (t) |ch| if (!std.ascii.isAlphanumeric(ch)) return null;
            } else {
                if (n != 6) return null;
                for (t) |ch| if (!std.ascii.isDigit(ch)) return null;
            }
            return t;
        },
    }
}

/// O cabeçalho `X-Discord-MFA-Authorization` com o token que o /mfa/finish devolveu
/// (vale 5 minutos), para repetir o pedido. Terminado em zero, para o curl.
pub const LinhaMfa = struct {
    buf: [max_ticket + 40]u8 = undefined,

    pub fn montar(l: *LinhaMfa, token: []const u8) ?[:0]const u8 {
        if (!ticketOk(token)) return null;
        return std.fmt.bufPrintSentinel(&l.buf, "X-Discord-MFA-Authorization: {s}", .{token}, 0) catch null;
    }

    pub fn limpar(l: *LinhaMfa) void {
        std.crypto.secureZero(u8, &l.buf);
    }
};

/// O `token` de uma resposta (troca de senha, 2FA ligada ou desligada, /mfa/finish).
pub fn lerToken(gpa: std.mem.Allocator, body: []const u8) ?Segredo {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{}) catch return null;
    const t = j.str(j.get(v, "token")) orelse return null;
    if (!ticketOk(t)) return null;
    return Segredo.dupe(gpa, t) catch null;
}

/// O `code` de um erro (0 = sem).
pub fn codigoErro(body: []const u8) i64 {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{}) catch return 0;
    return j.int(j.get(v, "code")) orelse 0;
}

// --- O app autenticador --------------------------------------------------------------

/// O segredo tem 20 bytes sorteados: 32 letras em base32 (RFC 4648, sem "="), o
/// tamanho que o Discord pede.
pub const bytes_segredo = 20;
pub const len_segredo = 32;

pub fn segredoBase32(raw: *const [bytes_segredo]u8) [len_segredo]u8 {
    const alfabeto = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    var out: [len_segredo]u8 = undefined;
    var acc: u64 = 0;
    var bits: u6 = 0;
    var n: usize = 0;
    for (raw) |b| {
        acc = (acc << 8) | b;
        bits += 8;
        while (bits >= 5) {
            bits -= 5;
            out[n] = alfabeto[@intCast((acc >> bits) & 31)];
            n += 1;
        }
    }
    std.debug.assert(n == len_segredo and bits == 0);
    acc = 0;
    return out;
}

/// O segredo em grupos de 4 ("ABCD EFGH …"), para digitar à mão no celular.
pub fn segredoAgrupado(buf: []u8, s: []const u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (s, 0..) |ch, i| {
        if (i > 0 and i % 4 == 0) w.writeByte(' ') catch break;
        w.writeByte(ch) catch break;
    }
    return w.buffered();
}

/// O link do QR que o app autenticador lê: `otpauth://totp/Discord:<conta>?secret=…&issuer=Discord`.
pub fn otpauthUri(buf: []u8, conta_nome: []const u8, segredo: []const u8) ?[]const u8 {
    var enc: [200]u8 = undefined;
    const curto = if (conta_nome.len > 64) conta_nome[0..64] else conta_nome;
    const label = j.urlEncode(&enc, curto);
    return std.fmt.bufPrint(buf, "otpauth://totp/Discord:{s}?secret={s}&issuer=Discord", .{ label, segredo }) catch null;
}

// --- O que a API devolve -------------------------------------------------------------

pub const Hash = Texto(64);

/// Um aparelho conectado (GET /auth/sessions).
pub const Sessao = struct {
    hash: Hash = .{},
    /// ms desde 1970 (0 = não veio).
    ultimo_ms: i64 = 0,
    os: Texto(32) = .{},
    plataforma: Texto(48) = .{},
    local: Texto(80) = .{},
};

/// Um app autorizado (GET /oauth2/tokens).
pub const App = struct {
    id: Id = 0,
    app_id: Id = 0,
    nome: Texto(64) = .{},
    icone: Texto(40) = .{},
    /// Os escopos separados por espaço, como o Discord mostra.
    escopos: Texto(240) = .{},
};

/// Uma conexão da conta (GET /users/@me/connections).
pub const Conexao = struct {
    tipo: Texto(24) = .{},
    id: Texto(96) = .{},
    nome: Texto(80) = .{},
    visivel: bool = false,
    atividade: bool = false,
    verificada: bool = false,
    revogada: bool = false,
};

/// O último pedido dos dados (GET/POST /users/@me/harvest).
pub const Dados = struct {
    /// Já houve um pedido.
    tem: bool = false,
    criado_ms: i64 = 0,
    /// Pronto (o link foi para o e-mail); 0 = ainda preparando.
    pronto_ms: i64 = 0,
};

/// Um código de backup (8 letras e números). Zerado ao sair.
pub const Codigo = struct {
    buf: [8]u8 = @splat(0),
    usado: bool = false,

    pub fn slice(c: *const Codigo) []const u8 {
        return &c.buf;
    }
};

pub fn zerarCodigos(gpa: std.mem.Allocator, l: []Codigo) void {
    if (l.len == 0) return;
    std.crypto.secureZero(u8, std.mem.sliceAsBytes(l));
    gpa.free(l);
}

fn parse(ar: std.mem.Allocator, body: []const u8) ?std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, ar, body, .{}) catch null;
}

fn isoMs(v: ?std.json.Value) i64 {
    const s = j.str(v) orelse return 0;
    return j.isoTime(s) * 1000;
}

pub fn lerSessoes(gpa: std.mem.Allocator, body: []const u8) ?[]Sessao {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = parse(arena.allocator(), body) orelse return null;
    const src = j.array(j.get(v, "user_sessions"));
    const out = gpa.alloc(Sessao, src.len) catch return null;
    var n: usize = 0;
    for (src) |x| {
        const h = j.str(j.get(x, "id_hash")) orelse continue;
        if (!captcha.visivel(h, 64)) continue;
        var s: Sessao = .{ .hash = .init(h), .ultimo_ms = isoMs(j.get(x, "approx_last_used_time")) };
        if (j.get(x, "client_info")) |ci| {
            s.os.set(j.str(j.get(ci, "os")) orelse "");
            s.plataforma.set(j.str(j.get(ci, "platform")) orelse "");
            s.local.set(j.str(j.get(ci, "location")) orelse "");
        }
        out[n] = s;
        n += 1;
    }
    // A mais recente em cima.
    std.mem.sort(Sessao, out[0..n], {}, struct {
        fn f(_: void, a: Sessao, b: Sessao) bool {
            return a.ultimo_ms > b.ultimo_ms;
        }
    }.f);
    return if (n == out.len) out else gpa.realloc(out, n) catch out[0..n];
}

pub fn lerApps(gpa: std.mem.Allocator, body: []const u8) ?[]App {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = parse(arena.allocator(), body) orelse return null;
    if (v != .array) return null;
    const src = v.array.items;
    const out = gpa.alloc(App, src.len) catch return null;
    var n: usize = 0;
    for (src) |x| {
        const tid = j.id(j.get(x, "id")) orelse continue;
        const app = j.get(x, "application") orelse continue;
        var a: App = .{ .id = tid, .app_id = j.id(j.get(app, "id")) orelse 0 };
        a.nome.set(j.str(j.get(app, "name")) orelse "?");
        if (j.str(j.get(app, "icon"))) |ic| if (captcha.visivel(ic, 40)) a.icone.set(ic);
        var sb: [240]u8 = undefined;
        var w: std.Io.Writer = .fixed(&sb);
        for (j.array(j.get(x, "scopes")), 0..) |sc, i| {
            const s = j.str(sc) orelse continue;
            if (i > 0) w.writeByte(' ') catch break;
            w.writeAll(s) catch break;
        }
        a.escopos.set(w.buffered());
        out[n] = a;
        n += 1;
    }
    return if (n == out.len) out else gpa.realloc(out, n) catch out[0..n];
}

pub fn lerConexoes(gpa: std.mem.Allocator, body: []const u8) ?[]Conexao {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = parse(arena.allocator(), body) orelse return null;
    if (v != .array) return null;
    const src = v.array.items;
    const out = gpa.alloc(Conexao, src.len) catch return null;
    var n: usize = 0;
    for (src) |x| {
        const tipo = j.str(j.get(x, "type")) orelse continue;
        const cid = j.str(j.get(x, "id")) orelse continue;
        if (!tipoOk(tipo) or cid.len == 0 or cid.len > 96) continue;
        var cx: Conexao = .{ .tipo = .init(tipo), .id = .init(cid) };
        cx.nome.set(j.str(j.get(x, "name")) orelse cid);
        cx.visivel = (j.int(j.get(x, "visibility")) orelse 0) == 1;
        cx.atividade = boolOf(j.get(x, "show_activity"));
        cx.verificada = boolOf(j.get(x, "verified"));
        cx.revogada = boolOf(j.get(x, "revoked"));
        out[n] = cx;
        n += 1;
    }
    return if (n == out.len) out else gpa.realloc(out, n) catch out[0..n];
}

fn boolOf(v: ?std.json.Value) bool {
    const x = v orelse return false;
    return x == .bool and x.bool;
}

/// O link de autorização de uma conexão nova (só https).
pub fn lerUrl(gpa: std.mem.Allocator, body: []const u8) ?[]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = parse(arena.allocator(), body) orelse return null;
    const u = j.str(j.get(v, "url")) orelse return null;
    if (!std.mem.startsWith(u8, u, "https://") or u.len > 2000) return null;
    for (u) |ch| if (ch <= ' ' or ch == 0x7f) return null;
    return gpa.dupe(u8, u) catch null;
}

/// O pedido de dados (vazio = nunca pediu).
pub fn lerDados(body: []const u8) Dados {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const v = parse(arena.allocator(), body) orelse return .{};
    if (v != .object) return .{};
    if (j.get(v, "harvest_id") == null and j.get(v, "created_at") == null) return .{};
    return .{ .tem = true, .criado_ms = isoMs(j.get(v, "created_at")), .pronto_ms = isoMs(j.get(v, "completed_at")) };
}

/// Os códigos de backup de uma resposta (`backup_codes`); null = não vieram.
pub fn lerCodigos(gpa: std.mem.Allocator, body: []const u8) ?[]Codigo {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = parse(arena.allocator(), body) orelse return null;
    const src = j.array(j.get(v, "backup_codes"));
    if (src.len == 0 or src.len > 20) return null;
    const out = gpa.alloc(Codigo, src.len) catch return null;
    var n: usize = 0;
    for (src) |x| {
        const code = j.str(j.get(x, "code")) orelse continue;
        if (code.len != 8) continue;
        var c: Codigo = .{ .usado = boolOf(j.get(x, "consumed")) };
        @memcpy(&c.buf, code);
        out[n] = c;
        n += 1;
    }
    // (Quem chama zera a resposta: os textos podem apontar para ela.)
    if (n == 0) {
        gpa.free(out);
        return null;
    }
    return if (n == out.len) out else gpa.realloc(out, n) catch out[0..n];
}

/// Os dois nonces do pedido dos códigos de backup (cada um vale uma vez, por 30 min).
pub const Nonces = struct {
    ver: Segredo = .{},
    regenerar: Segredo = .{},

    pub fn deinit(n: Nonces, gpa: std.mem.Allocator) void {
        n.ver.free(gpa);
        n.regenerar.free(gpa);
    }
};

pub fn lerNonces(gpa: std.mem.Allocator, body: []const u8) ?Nonces {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = parse(arena.allocator(), body) orelse return null;
    const a = j.str(j.get(v, "nonce")) orelse return null;
    const b = j.str(j.get(v, "regenerate_nonce")) orelse return null;
    if (!ticketOk(a) or !ticketOk(b)) return null;
    const ver = Segredo.dupe(gpa, a) catch return null;
    const reg = Segredo.dupe(gpa, b) catch {
        ver.free(gpa);
        return null;
    };
    return .{ .ver = ver, .regenerar = reg };
}

// --- A privacidade (nas configurações da conta) --------------------------------------

/// Filtro de DMs que podem ser spam (`dm_spam_filter_v2`): 0 = o padrão do Discord.
pub const Spam = enum(u8) { padrao = 0, desligado = 1, de_desconhecidos = 2, todos = 3 };
/// Mídia sensível (`ExplicitContentRedaction`): 0 = o padrão do Discord.
pub const Explicito = enum(u8) { padrao = 0, mostrar = 1, borrar = 2, bloquear = 3 };

/// Quem pode mandar pedido de amizade (`friend_source_flags`).
pub const amigos_de_amigos: u32 = 1 << 1;
pub const membros_servidor: u32 = 1 << 2;
/// "Todos": só vale com os dois de cima.
pub const qualquer_um: u32 = 1 << 3;
pub const amizade_todos: u32 = amigos_de_amigos | membros_servidor | qualquer_um;

/// O que a página de privacidade mostra, lido das configurações da conta.
pub const Privacidade = struct {
    /// Veio da conta (sem isso, a página espera).
    lida: bool = false,
    spam: Spam = .padrao,
    explicito_amigos: Explicito = .padrao,
    explicito_outros: Explicito = .padrao,
    explicito_servidores: Explicito = .padrao,
    /// "Permitir mensagens diretas de membros do servidor" para os servidores novos.
    dms_servidores: bool = true,
    /// Servidores onde as DMs dos membros estão fechadas (alocado; quem recebe solta).
    restritos: []Id = &.{},
    /// Pedidos de mensagem de quem você talvez não conheça.
    pedidos: bool = true,
    amizade: u32 = amizade_todos,
    /// "Mostrar a atividade atual como status".
    atividade: bool = true,
    /// Mandar a miniatura da nossa transmissão (o contrário do `disable_stream_previews`
    /// da conta): a foto da tela que quem passa o mouse no AO VIVO vê.
    previas_tela: bool = true,

    pub fn dmsDe(p: *const Privacidade, guild: Id) bool {
        return std.mem.indexOfScalar(Id, p.restritos, guild) == null;
    }
};

/// Uma mudança na privacidade, escolhida pela pessoa.
pub const Mudanca = union(enum) {
    spam: Spam,
    explicito_amigos: Explicito,
    explicito_outros: Explicito,
    explicito_servidores: Explicito,
    dms_servidores: bool,
    /// DMs dos membros de um servidor (a marca no menu do servidor).
    servidor_dms: struct { guild: Id, permitir: bool },
    pedidos: bool,
    amizade: u32,
    atividade: bool,
    previas_tela: bool,
};

/// A amizade depois de ligar ou desligar uma das três chaves, como o Discord faz:
/// "Todos" liga as outras duas; desligar uma delas desliga "Todos".
pub fn amizadeCom(atual: u32, bit: u32, on: bool) u32 {
    var f = atual;
    if (on) {
        f |= bit;
        if (bit == qualquer_um) f |= amigos_de_amigos | membros_servidor;
    } else {
        f &= ~bit;
        if (bit != qualquer_um) f &= ~qualquer_um;
    }
    return f & amizade_todos;
}

// --- Comandos, eventos e o estado da tela -------------------------------------------

/// Cada pedido, para dizer a quem a resposta pertence.
pub const Op = enum(u8) {
    senha,
    nome,
    email_codigo,
    email_verificar,
    email,
    verificar_reenviar,
    totp_ativar,
    totp_desativar,
    codigos_pedir,
    codigos_ver,
    sms_ligar,
    sms_desligar,
    sessoes,
    sair_sessoes,
    apps,
    desautorizar,
    conexoes,
    conexao_mudar,
    conexao_remover,
    conexao_autorizar,
    privacidade,
    desativar,
    excluir,
    dados_ver,
    dados_pedir,
    moderacao,
    /// Uma mudança nas configurações do servidor (net/servidor_net.zig `mudar`).
    servidor,
    mfa,
};

pub const TipoConexao = Texto(24);
pub const IdConexao = Texto(96);

/// Pedido para a rede. Os `Segredo` e as listas são alocados com o c_allocator (`deinit`
/// zera e solta); a rede guarda uma cópia (`clone`) do que espera a autenticação.
pub const Cmd = union(enum) {
    senha: struct { atual: Segredo, nova: Segredo },
    nome: struct { nome: Texto(max_nome) = .{}, senha: Segredo },
    /// Manda o código para o e-mail de agora (PUT /users/@me/email).
    email_codigo,
    /// O código que chegou nele: vira o `email_token`.
    email_verificar: Segredo,
    email: struct { email: Texto(max_email) = .{}, email_token: Segredo, senha: Segredo },
    verificar_reenviar,
    totp_ativar: struct { segredo: Segredo, codigo: Segredo, senha: Segredo },
    totp_desativar,
    /// A senha: o Discord manda a chave por e-mail e responde com os nonces.
    codigos_pedir: Segredo,
    /// A chave do e-mail; `regenerar`: códigos novos (os de antes deixam de valer).
    codigos_ver: struct { chave: Segredo, regenerar: bool },
    sms_ligar: Segredo,
    sms_desligar: Segredo,
    sessoes,
    sair_sessoes: []Hash,
    apps,
    desautorizar: Id,
    conexoes,
    conexao_mudar: struct { tipo: TipoConexao, id: IdConexao, campo: Campo, valor: bool },
    conexao_remover: struct { tipo: TipoConexao, id: IdConexao },
    conexao_autorizar: TipoConexao,
    privacidade: Mudanca,
    desativar: Segredo,
    excluir: Segredo,
    dados_ver,
    dados_pedir,
    /// A resposta da janela de autenticação para o pedido `id` (null = cancelou).
    mfa: struct { id: u32, tipo: TipoMfa, dado: ?Segredo },
    /// Mandar o código por SMS para o pedido `id`.
    mfa_sms: u32,

    pub fn op(cmd: Cmd) Op {
        return switch (cmd) {
            .senha => .senha,
            .nome => .nome,
            .email_codigo => .email_codigo,
            .email_verificar => .email_verificar,
            .email => .email,
            .verificar_reenviar => .verificar_reenviar,
            .totp_ativar => .totp_ativar,
            .totp_desativar => .totp_desativar,
            .codigos_pedir => .codigos_pedir,
            .codigos_ver => .codigos_ver,
            .sms_ligar => .sms_ligar,
            .sms_desligar => .sms_desligar,
            .sessoes => .sessoes,
            .sair_sessoes => .sair_sessoes,
            .apps => .apps,
            .desautorizar => .desautorizar,
            .conexoes => .conexoes,
            .conexao_mudar => .conexao_mudar,
            .conexao_remover => .conexao_remover,
            .conexao_autorizar => .conexao_autorizar,
            .privacidade => .privacidade,
            .desativar => .desativar,
            .excluir => .excluir,
            .dados_ver => .dados_ver,
            .dados_pedir => .dados_pedir,
            .mfa, .mfa_sms => .mfa,
        };
    }

    pub fn deinit(cmd: Cmd, gpa: std.mem.Allocator) void {
        switch (cmd) {
            .senha => |x| {
                x.atual.free(gpa);
                x.nova.free(gpa);
            },
            .nome => |x| x.senha.free(gpa),
            .email_verificar, .codigos_pedir, .sms_ligar, .sms_desligar, .desativar, .excluir => |s| s.free(gpa),
            .email => |x| {
                x.email_token.free(gpa);
                x.senha.free(gpa);
            },
            .totp_ativar => |x| {
                x.segredo.free(gpa);
                x.codigo.free(gpa);
                x.senha.free(gpa);
            },
            .codigos_ver => |x| x.chave.free(gpa),
            .sair_sessoes => |l| if (l.len > 0) gpa.free(l),
            .mfa => |x| if (x.dado) |s| s.free(gpa),
            else => {},
        }
    }

    /// Uma cópia que a rede guarda enquanto espera a autenticação ou o captcha.
    pub fn clone(cmd: Cmd, gpa: std.mem.Allocator) !Cmd {
        const S = Segredo;
        const d = struct {
            fn f(a: std.mem.Allocator, s: S) !S {
                return S.dupe(a, s.slice());
            }
        }.f;
        switch (cmd) {
            .senha => |x| {
                const a = try d(gpa, x.atual);
                errdefer a.free(gpa);
                return .{ .senha = .{ .atual = a, .nova = try d(gpa, x.nova) } };
            },
            .nome => |x| return .{ .nome = .{ .nome = x.nome, .senha = try d(gpa, x.senha) } },
            .email_verificar => |s| return .{ .email_verificar = try d(gpa, s) },
            .codigos_pedir => |s| return .{ .codigos_pedir = try d(gpa, s) },
            .sms_ligar => |s| return .{ .sms_ligar = try d(gpa, s) },
            .sms_desligar => |s| return .{ .sms_desligar = try d(gpa, s) },
            .desativar => |s| return .{ .desativar = try d(gpa, s) },
            .excluir => |s| return .{ .excluir = try d(gpa, s) },
            .email => |x| {
                const t = try d(gpa, x.email_token);
                errdefer t.free(gpa);
                return .{ .email = .{ .email = x.email, .email_token = t, .senha = try d(gpa, x.senha) } };
            },
            .totp_ativar => |x| {
                const a = try d(gpa, x.segredo);
                errdefer a.free(gpa);
                const b = try d(gpa, x.codigo);
                errdefer b.free(gpa);
                return .{ .totp_ativar = .{ .segredo = a, .codigo = b, .senha = try d(gpa, x.senha) } };
            },
            .codigos_ver => |x| return .{ .codigos_ver = .{ .chave = try d(gpa, x.chave), .regenerar = x.regenerar } },
            .sair_sessoes => |l| return .{ .sair_sessoes = try gpa.dupe(Hash, l) },
            .mfa => |x| return .{ .mfa = .{ .id = x.id, .tipo = x.tipo, .dado = if (x.dado) |s| try d(gpa, s) else null } },
            else => return cmd,
        }
    }
};

/// A conta como o READY e o USER_UPDATE contam (textos alocados; quem recebe solta).
pub const Info = struct {
    username: ?[]const u8 = null,
    email: ?[]const u8 = null,
    phone: ?[]const u8 = null,
    /// O campo veio (o USER_UPDATE pode vir sem e-mail e telefone).
    tem_contato: bool = false,
    verificado: bool = false,
    /// null = o campo não veio (não muda o que a tela sabe).
    mfa: ?bool = null,
    /// O código por SMS ligado (a flag MFA_SMS, 1 << 4, da conta).
    sms: ?bool = null,

    pub fn deinit(i: Info, gpa: std.mem.Allocator) void {
        for ([_]?[]const u8{ i.username, i.email, i.phone }) |s| if (s) |x| gpa.free(x);
    }
};

/// O que a rede devolve (alocado com o c_allocator; quem recebe solta).
pub const Event = union(enum) {
    info: Info,
    /// O `auth_session_id_hash` do READY: a sessão deste app na lista de aparelhos.
    sessao_atual: Hash,
    privacidade: Privacidade,
    /// O pedido `id` precisa de autenticação: a janela abre com estes jeitos.
    mfa: struct { id: u32, metodos: Metodos, op: Op },
    /// O código não valeu: a janela continua aberta, com o motivo.
    mfa_errado: struct { id: u32, why: []const u8 = "" },
    /// O SMS saiu para este número (escondido pelo Discord).
    mfa_sms: struct { id: u32, para: Texto(32) = .{} },
    /// Como acabou cada pedido. `why`: o motivo do Discord (alocado; vazio = sem).
    feito: struct { op: Op, ok: bool, why: []const u8 = "" },
    /// O token novo da conta (senha trocada, 2FA ligada ou desligada): guardar.
    token: Segredo,
    /// O código do e-mail valeu: este token vai na troca do e-mail.
    email_token: Segredo,
    /// O Discord mandou a chave dos códigos de backup para o e-mail.
    codigos_desafio,
    codigos: []Codigo,
    sessoes: ?[]Sessao,
    apps: ?[]App,
    conexoes: ?[]Conexao,
    /// O link de autorização de uma conexão nova (abre no navegador).
    conexao_url: []const u8,
    dados: ?Dados,

    pub fn deinit(e: Event, gpa: std.mem.Allocator) void {
        switch (e) {
            .info => |i| i.deinit(gpa),
            .privacidade => |p| if (p.restritos.len > 0) gpa.free(p.restritos),
            .mfa_errado => |m| if (m.why.len > 0) gpa.free(m.why),
            .feito => |f| if (f.why.len > 0) gpa.free(f.why),
            .token, .email_token => |s| s.free(gpa),
            .codigos => |l| zerarCodigos(gpa, l),
            .sessoes => |l| if (l) |x| gpa.free(x),
            .apps => |l| if (l) |x| gpa.free(x),
            .conexoes => |l| if (l) |x| gpa.free(x),
            .conexao_url => |u| gpa.free(u),
            else => {},
        }
    }
};

/// Uma lista que a página pede ao abrir.
pub const Carga = enum(u8) { nada, carregando, ok, falhou };

/// O que a interface sabe (tudo com o c_allocator).
pub const State = struct {
    phone: Texto(32) = .{},
    verificado: bool = false,
    mfa: bool = false,
    sms: bool = false,
    /// O READY já contou.
    lida: bool = false,
    sessao_atual: Hash = .{},
    priv: Privacidade = .{},
    /// Pedidos indo (um de cada tipo por vez).
    indo: std.EnumSet(Op) = .empty,
    /// O último "não" do Discord e a qual pedido ele pertence.
    erro_op: ?Op = null,
    erro: Texto(240) = .{},
    /// A janela de autenticação: o pedido esperando e os jeitos aceitos.
    mfa_id: u32 = 0,
    mfa_metodos: Metodos = .{},
    mfa_op: Op = .mfa,
    mfa_erro: Texto(200) = .{},
    mfa_sms_para: Texto(32) = .{},
    /// A troca de e-mail: o código já foi para o e-mail de agora e o token do código.
    email_codigo_enviado: bool = false,
    email_token: ?Segredo = null,
    /// Os códigos de backup: a chave já foi para o e-mail, e os códigos na tela.
    codigos_desafio: bool = false,
    codigos: []Codigo = &.{},
    sessoes: []Sessao = &.{},
    sessoes_carga: Carga = .nada,
    apps: []App = &.{},
    apps_carga: Carga = .nada,
    conexoes: []Conexao = &.{},
    conexoes_carga: Carga = .nada,
    dados: Dados = .{},
    dados_carga: Carga = .nada,

    const ca = std.heap.c_allocator;

    pub fn setErro(s: *State, op: Op, why: []const u8) void {
        s.erro_op = op;
        s.erro.set(why);
    }

    pub fn erroDe(s: *const State, op: Op) ?[]const u8 {
        return if (s.erro_op == op and s.erro.len > 0) s.erro.slice() else null;
    }

    pub fn limparErro(s: *State, op: Op) void {
        if (s.erro_op == op) s.erro_op = null;
    }

    pub fn setPrivacidade(s: *State, p: Privacidade) void {
        if (s.priv.restritos.len > 0) ca.free(s.priv.restritos);
        s.priv = p;
    }

    pub fn setEmailToken(s: *State, t: ?Segredo) void {
        if (s.email_token) |old| old.free(ca);
        s.email_token = t;
    }

    pub fn setCodigos(s: *State, l: []Codigo) void {
        zerarCodigos(ca, s.codigos);
        s.codigos = l;
    }

    /// A janela dos códigos fechou: some da memória.
    pub fn esquecerCodigos(s: *State) void {
        s.setCodigos(&.{});
        s.codigos_desafio = false;
    }

    pub fn setSessoes(s: *State, l: ?[]Sessao) void {
        if (l) |x| {
            if (s.sessoes.len > 0) ca.free(s.sessoes);
            s.sessoes = x;
            s.sessoes_carga = .ok;
        } else s.sessoes_carga = .falhou;
    }

    pub fn setApps(s: *State, l: ?[]App) void {
        if (l) |x| {
            if (s.apps.len > 0) ca.free(s.apps);
            s.apps = x;
            s.apps_carga = .ok;
        } else s.apps_carga = .falhou;
    }

    pub fn setConexoes(s: *State, l: ?[]Conexao) void {
        if (l) |x| {
            if (s.conexoes.len > 0) ca.free(s.conexoes);
            s.conexoes = x;
            s.conexoes_carga = .ok;
        } else s.conexoes_carga = .falhou;
    }

    pub fn fecharMfa(s: *State) void {
        s.mfa_id = 0;
        s.mfa_erro = .{};
        s.mfa_sms_para = .{};
    }

    /// Outra conta: nada daqui vale mais.
    pub fn reset(s: *State) void {
        if (s.priv.restritos.len > 0) ca.free(s.priv.restritos);
        if (s.sessoes.len > 0) ca.free(s.sessoes);
        if (s.apps.len > 0) ca.free(s.apps);
        if (s.conexoes.len > 0) ca.free(s.conexoes);
        zerarCodigos(ca, s.codigos);
        if (s.email_token) |t| t.free(ca);
        s.* = .{};
    }

    pub fn deinit(s: *State) void {
        s.reset();
    }
};

// --- Testes ---------------------------------------------------------------------------

const tst = std.testing;

test "segurança: e-mail e telefone escondidos" {
    var b: [64]u8 = undefined;
    try tst.expectEqualStrings("an••••••@••••••.com", mascararEmail(&b, "ana.silva@exemplo.com"));
    try tst.expectEqualStrings("a••••••@••••••.br", mascararEmail(&b, "a@x.com.br"));
    try tst.expectEqualStrings("••••••••", mascararEmail(&b, "sem-arroba"));
    try tst.expectEqualStrings("+•••••••••0085", mascararTelefone(&b, "+5511987650085"));
    try tst.expectEqualStrings("••••••0085", mascararTelefone(&b, "1198760085"));
    try tst.expectEqualStrings("••••", mascararTelefone(&b, "+123"));
    // Nada do número além dos quatro últimos.
    try tst.expect(std.mem.indexOf(u8, mascararTelefone(&b, "+5511987650085"), "5511") == null);
}

test "segurança: regras da senha, do nome e do e-mail" {
    try tst.expect(regrasSenha("velha123", "nova-senha-boa", "nova-senha-boa").ok());
    const curta = regrasSenha("velha123", "curta", "curta");
    try tst.expect(!curta.tamanho and curta.confere and curta.diferente);
    try tst.expect(!regrasSenha("a", "abcdefgh", "abcdefgx").confere);
    try tst.expect(!regrasSenha("abcdefgh", "abcdefgh", "abcdefgh").diferente);
    try tst.expect(!regrasSenha("x", &@as([73]u8, @splat('a')), &@as([73]u8, @splat('a'))).tamanho);
    // 8 letras acentuadas valem 8, não 16.
    try tst.expect(regrasSenha("x", "éééééééé", "éééééééé").tamanho);

    try tst.expectEqual(@as(?NomeProblema, null), problemaNome("ana.exe_2"));
    try tst.expectEqual(@as(?NomeProblema, null), problemaNome("Ana"));
    try tst.expectEqual(@as(?NomeProblema, .curto), problemaNome("a"));
    try tst.expectEqual(@as(?NomeProblema, .longo), problemaNome(&@as([33]u8, @splat('a'))));
    try tst.expectEqual(@as(?NomeProblema, .caractere), problemaNome("ana silva"));
    try tst.expectEqual(@as(?NomeProblema, .caractere), problemaNome("ana#1"));
    try tst.expectEqual(@as(?NomeProblema, .pontos), problemaNome("ana..exe"));

    try tst.expect(emailOk("ana@exemplo.com"));
    try tst.expect(!emailOk("ana@exemplo"));
    try tst.expect(!emailOk("@exemplo.com"));
    try tst.expect(!emailOk("a b@exemplo.com"));
    try tst.expect(!emailOk("a@b@c.com"));
}

test "segurança: corpos dos pedidos" {
    const a = tst.allocator;
    const cases = [_]struct { got: anyerror![]u8, want: []const u8 }{
        .{ .got = senhaBody(a, "velha\"1", "nova\\2"), .want = "{\"password\":\"velha\\\"1\",\"new_password\":\"nova\\\\2\"}" },
        .{ .got = nomeBody(a, " Ana.Exe ", "s"), .want = "{\"username\":\"ana.exe\",\"password\":\"s\"}" },
        .{ .got = emailBody(a, " nova@x.com ", "tok.1", "s"), .want = "{\"email\":\"nova@x.com\",\"email_token\":\"tok.1\",\"password\":\"s\"}" },
        .{ .got = emailBody(a, "nova@x.com", "", "s"), .want = "{\"email\":\"nova@x.com\",\"password\":\"s\"}" },
        .{ .got = codigoBody(a, " 123456 "), .want = "{\"code\":\"123456\"}" },
        .{ .got = senhaSoBody(a, "s\n"), .want = "{\"password\":\"s\\n\"}" },
        .{ .got = totpBody(a, "ABCD", "123456", "s"), .want = "{\"secret\":\"ABCD\",\"code\":\"123456\",\"password\":\"s\"}" },
        .{ .got = codigosBody(a, "k1", "n1", true), .want = "{\"key\":\"k1\",\"nonce\":\"n1\",\"regenerate\":true}" },
        .{ .got = finishBody(a, "tk", .backup, "abcd1234"), .want = "{\"ticket\":\"tk\",\"mfa_type\":\"backup\",\"data\":\"abcd1234\"}" },
        .{ .got = smsBody(a, "tk"), .want = "{\"ticket\":\"tk\"}" },
        .{ .got = conexaoBody(a, .visivel, true), .want = "{\"visibility\":1}" },
        .{ .got = conexaoBody(a, .visivel, false), .want = "{\"visibility\":0}" },
        .{ .got = conexaoBody(a, .atividade, false), .want = "{\"show_activity\":false}" },
    };
    for (cases) |cs| {
        const b = try cs.got;
        defer soltar(a, b);
        try tst.expectEqualStrings(cs.want, b);
    }
    const hs = [_]Hash{ .init("aGFzaDE="), .init("aGFzaDI=") };
    const lb = try logoutBody(a, &hs);
    defer a.free(lb);
    try tst.expectEqualStrings("{\"session_id_hashes\":[\"aGFzaDE=\",\"aGFzaDI=\"]}", lb);
    try tst.expectError(error.Invalid, logoutBody(a, &.{}));
    try tst.expectError(error.TooLong, nomeBody(a, &@as([40]u8, @splat('a')), "s"));

    var pb: [128]u8 = undefined;
    try tst.expectEqualStrings("/users/@me/connections/steam/7656", conexaoPath(&pb, "steam", "7656").?);
    try tst.expectEqualStrings("/users/@me/connections/domain/a.b%2Fc", conexaoPath(&pb, "domain", "a.b/c").?);
    try tst.expect(conexaoPath(&pb, "../x", "1") == null);
    try tst.expect(conexaoPath(&pb, "steam", "") == null);
}

test "segurança: o desafio de autenticação do Discord" {
    const a = tst.allocator;
    const body =
        \\{"message":"Two factor is required for this operation","code":60003,"mfa":{"ticket":"WzEsIjEyMyJd.abc_-","methods":[{"type":"password"},{"type":"totp","backup_codes_allowed":true},{"type":"sms"},{"type":"webauthn","challenge":"{}"}]}}
    ;
    const d = lerMfa(a, 401, body).?;
    defer d.deinit(a);
    try tst.expectEqualStrings("WzEsIjEyMyJd.abc_-", d.ticket.slice());
    try tst.expect(d.metodos.totp and d.metodos.backup and d.metodos.sms and d.metodos.password and d.metodos.webauthn);
    try tst.expectEqual(@as(?TipoMfa, .totp), d.metodos.primeiro());
    // Só a chave de segurança: o app não tem como usar.
    const w = lerMfa(a, 401, "{\"code\":60003,\"mfa\":{\"ticket\":\"t\",\"methods\":[{\"type\":\"webauthn\"}]}}").?;
    defer w.deinit(a);
    try tst.expect(!w.metodos.usavel() and w.metodos.primeiro() == null);
    // Outros erros, ticket estragado, sucesso.
    try tst.expect(lerMfa(a, 401, "{\"code\":0,\"message\":\"401: Unauthorized\"}") == null);
    try tst.expect(lerMfa(a, 200, body) == null);
    try tst.expect(lerMfa(a, 401, "{\"code\":60003,\"mfa\":{\"ticket\":\"a\\r\\nX: 1\",\"methods\":[]}}") == null);
    try tst.expect(lerMfa(a, 401, "{\"code\":60003}") == null);
    try tst.expect(exigeMfa(403, "{\"code\":60003,\"message\":\"Two factor is required\"}"));
    try tst.expect(!exigeMfa(401, body));

    var cb: [64]u8 = undefined;
    try tst.expectEqualStrings("123456", normalizarCodigo(&cb, .totp, " 123 456 ").?);
    try tst.expect(normalizarCodigo(&cb, .totp, "12345") == null);
    try tst.expect(normalizarCodigo(&cb, .sms, "12a456") == null);
    try tst.expectEqualStrings("abcd1234", normalizarCodigo(&cb, .backup, "ABCD-1234").?);
    try tst.expect(normalizarCodigo(&cb, .backup, "abcd123") == null);
    try tst.expectEqualStrings("minha senha", normalizarCodigo(&cb, .password, "minha senha").?);
    try tst.expect(normalizarCodigo(&cb, .password, "") == null);
    try tst.expect(normalizarCodigo(&cb, .webauthn, "x") == null);

    var l: LinhaMfa = .{};
    try tst.expectEqualStrings("X-Discord-MFA-Authorization: eyJ.abc.def", l.montar("eyJ.abc.def").?);
    try tst.expect(l.montar("a\r\nb") == null);
    l.limpar();

    const tok = lerToken(a, "{\"id\":\"1\",\"token\":\"novo.token.x\"}").?;
    defer tok.free(a);
    try tst.expectEqualStrings("novo.token.x", tok.slice());
    try tst.expect(lerToken(a, "{\"id\":\"1\"}") == null);
    try tst.expectEqual(@as(i64, 60008), codigoErro("{\"code\":60008}"));
}

test "segurança: a repetição leva a mesma senha e libera tudo" {
    const a = tst.allocator;
    const cmd: Cmd = .{ .senha = .{ .atual = try Segredo.dupe(a, "velha"), .nova = try Segredo.dupe(a, "nova-senha") } };
    defer cmd.deinit(a);
    const copy = try cmd.clone(a);
    defer copy.deinit(a);
    try tst.expectEqualStrings("velha", copy.senha.atual.slice());
    try tst.expect(copy.senha.atual.ptr != cmd.senha.atual.ptr);
    try tst.expectEqual(Op.senha, copy.op());
    const hs = try a.dupe(Hash, &.{Hash.init("x")});
    const s: Cmd = .{ .sair_sessoes = hs };
    defer s.deinit(a);
    const sc = try s.clone(a);
    defer sc.deinit(a);
    try tst.expectEqualStrings("x", sc.sair_sessoes[0].slice());
    const m: Cmd = .{ .mfa = .{ .id = 3, .tipo = .totp, .dado = try Segredo.dupe(a, "123456") } };
    defer m.deinit(a);
    const mc = try m.clone(a);
    defer mc.deinit(a);
    try tst.expectEqual(Op.mfa, mc.op());
}

test "segurança: o segredo do app autenticador e o link do QR" {
    // RFC 4648: "foobar" -> MZXW6YTBOI (aqui com 20 bytes, que dão 32 letras sem "=").
    var raw: [bytes_segredo]u8 = @splat(0);
    @memcpy(raw[0..6], "foobar");
    const s = segredoBase32(&raw);
    try tst.expectEqualStrings("MZXW6YTBOIAAAAAAAAAAAAAAAAAAAAAA", &s);
    var all: [bytes_segredo]u8 = @splat(0xff);
    try tst.expectEqualStrings(&@as([32]u8, @splat('7')), &segredoBase32(&all));
    var gb: [64]u8 = undefined;
    try tst.expectEqualStrings("MZXW 6YTB OIAA", segredoAgrupado(&gb, "MZXW6YTBOIAA"));
    var ub: [256]u8 = undefined;
    try tst.expectEqualStrings("otpauth://totp/Discord:ana.exe?secret=MZXW6YTB&issuer=Discord", otpauthUri(&ub, "ana.exe", "MZXW6YTB").?);
    // Um nome com espaço ou ":" não quebra o link.
    try tst.expectEqualStrings("otpauth://totp/Discord:a%20b%3Ac?secret=S&issuer=Discord", otpauthUri(&ub, "a b:c", "S").?);
}

test "segurança: aparelhos, apps, conexões, dados e códigos de backup" {
    const a = tst.allocator;
    const ses = lerSessoes(a,
        \\{"user_sessions":[{"id_hash":"b2xk","approx_last_used_time":"2026-11-01T10:00:00+00:00","client_info":{"os":"Linux","platform":"Discord Client","location":"São Paulo, Brasil"}},
        \\{"id_hash":"bm92bw==","approx_last_used_time":"2026-12-01T10:00:00+00:00","client_info":{"os":null,"platform":"Chrome","location":null}},
        \\{"id_hash":"com espaço"}]}
    ).?;
    defer a.free(ses);
    try tst.expectEqual(@as(usize, 2), ses.len);
    try tst.expectEqualStrings("bm92bw==", ses[0].hash.slice());
    try tst.expectEqualStrings("Linux", ses[1].os.slice());
    try tst.expectEqualStrings("São Paulo, Brasil", ses[1].local.slice());
    try tst.expect(ses[0].ultimo_ms > ses[1].ultimo_ms);

    const apps = lerApps(a,
        \\[{"id":"11","scopes":["identify","guilds"],"application":{"id":"22","name":"Bot Legal","icon":"abc"}},{"id":"x"}]
    ).?;
    defer a.free(apps);
    try tst.expectEqual(@as(usize, 1), apps.len);
    try tst.expectEqual(@as(Id, 11), apps[0].id);
    try tst.expectEqualStrings("identify guilds", apps[0].escopos.slice());

    const cx = lerConexoes(a,
        \\[{"type":"steam","id":"7656","name":"ana","visibility":1,"show_activity":true,"verified":true,"revoked":false},
        \\{"type":"../x","id":"1","name":"mau"},{"type":"github","id":"9","name":"ana-gh","visibility":0}]
    ).?;
    defer a.free(cx);
    try tst.expectEqual(@as(usize, 2), cx.len);
    try tst.expect(cx[0].visivel and cx[0].atividade and cx[0].verificada);
    try tst.expect(!cx[1].visivel and !cx[1].atividade);

    const u = lerUrl(a, "{\"url\":\"https://steamcommunity.com/openid/login?x=1\"}").?;
    defer a.free(u);
    try tst.expect(lerUrl(a, "{\"url\":\"javascript:alert(1)\"}") == null);

    const dd = lerDados("{\"harvest_id\":\"1\",\"created_at\":\"2026-11-01T00:00:00+00:00\",\"completed_at\":null}");
    try tst.expect(dd.tem and dd.criado_ms > 0 and dd.pronto_ms == 0);
    try tst.expect(!lerDados("").tem);

    const cods = lerCodigos(a, "{\"token\":\"x\",\"backup_codes\":[{\"code\":\"abcd1234\",\"consumed\":false},{\"code\":\"efgh5678\",\"consumed\":true},{\"code\":\"curto\"}]}").?;
    defer zerarCodigos(a, cods);
    try tst.expectEqual(@as(usize, 2), cods.len);
    try tst.expectEqualStrings("abcd1234", cods[0].slice());
    try tst.expect(cods[1].usado);
    try tst.expect(lerCodigos(a, "{\"backup_codes\":[]}") == null);

    const n = lerNonces(a, "{\"nonce\":\"n.1\",\"regenerate_nonce\":\"r.2\"}").?;
    defer n.deinit(a);
    try tst.expectEqualStrings("r.2", n.regenerar.slice());
}

test "segurança: quem pode mandar pedido de amizade" {
    try tst.expectEqual(amizade_todos, amizadeCom(0, qualquer_um, true));
    try tst.expectEqual(membros_servidor, amizadeCom(amizade_todos, amigos_de_amigos, false));
    try tst.expectEqual(amigos_de_amigos | membros_servidor, amizadeCom(amizade_todos, qualquer_um, false));
    try tst.expectEqual(amigos_de_amigos, amizadeCom(0, amigos_de_amigos, true));
}

test "segurança: textos curtos não partem um caractere" {
    const T = Texto(4);
    const x = T.init("aéé");
    try tst.expectEqualStrings("aé", x.slice());
    try tst.expect(std.unicode.utf8ValidateSlice(x.slice()));
}
