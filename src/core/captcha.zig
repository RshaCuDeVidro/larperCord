//! O captcha que o Discord pede numa resposta da API, e a volta dele. Quando um pedido
//! responde com `captcha_key` e `captcha_sitekey` (o serviço é o hCaptcha; às vezes vêm
//! também `captcha_rqdata`, `captcha_rqtoken` e `captcha_session_id`), o app abre a
//! janelinha do hCaptcha num processo à parte (platform/webview.zig). Resolvido, o MESMO
//! pedido sai de novo, uma vez, com `X-Captcha-Key` (a resposta), `X-Captcha-Rqtoken` e
//! `X-Captcha-Session-Id`, como o cliente oficial faz. Cancelado, fica o erro de antes.
//!
//! Nada daqui vai para disco, para o registro de depuração ou para o Inspetor: o que
//! é do desafio e a resposta andam como `Segredo` (a aba Eventos só mostra o ponteiro).
//! O token da conta nunca passa por aqui nem pela janelinha.
//!
//! Sem dependências (testado no `zig build test`).
const std = @import("std");
const j = @import("../net/jsonx.zig");
const links = @import("links.zig");
const types = @import("types.zig");
const conta = @import("conta.zig");

/// Os tetos de cada campo (um desafio fora deles não é mostrado: o erro fica).
pub const max_sitekey = 64;
pub const max_rqdata = 4096;
pub const max_rqtoken = 2048;
pub const max_sessao = 512;
/// A resposta do hCaptcha (o "passcode"): uns poucos KB.
pub const max_chave = 8192;
/// O maior corpo de erro que vale a pena ler.
const max_corpo = 64 * 1024;

/// Um texto que não aparece no Inspetor (que mostra `[]const u8` entre aspas): o
/// ponteiro e o tamanho. Alocado; `free` zera antes de devolver.
pub const Segredo = struct {
    ptr: [*]const u8 = "",
    len: u32 = 0,

    pub fn slice(s: Segredo) []const u8 {
        return s.ptr[0..s.len];
    }

    pub fn dupe(gpa: std.mem.Allocator, bytes: []const u8) !Segredo {
        if (bytes.len == 0) return .{};
        const m = try gpa.dupe(u8, bytes);
        return .{ .ptr = m.ptr, .len = @intCast(m.len) };
    }

    pub fn free(s: Segredo, gpa: std.mem.Allocator) void {
        if (s.len == 0) return;
        const m = @constCast(s.ptr[0..s.len]);
        std.crypto.secureZero(u8, m);
        gpa.free(m);
    }
};

/// O desafio de uma resposta (os textos alocados; `deinit` solta).
pub const Desafio = struct {
    /// A chave pública do site no hCaptcha (um UUID): não é segredo.
    sitekey: []const u8 = "",
    rqdata: Segredo = .{},
    rqtoken: Segredo = .{},
    sessao: Segredo = .{},
    /// `should_serve_invisible`: o hCaptcha invisível (só aparece se precisar).
    invisivel: bool = false,

    pub fn deinit(d: Desafio, gpa: std.mem.Allocator) void {
        if (d.sitekey.len > 0) gpa.free(d.sitekey);
        d.rqdata.free(gpa);
        d.rqtoken.free(gpa);
        d.sessao.free(gpa);
    }

    pub fn clone(d: *const Desafio, gpa: std.mem.Allocator) !Desafio {
        var out: Desafio = .{ .invisivel = d.invisivel };
        errdefer out.deinit(gpa);
        out.sitekey = try gpa.dupe(u8, d.sitekey);
        out.rqdata = try Segredo.dupe(gpa, d.rqdata.slice());
        out.rqtoken = try Segredo.dupe(gpa, d.rqtoken.slice());
        out.sessao = try Segredo.dupe(gpa, d.sessao.slice());
        return out;
    }
};

/// A chave pública: letras, números e hífen (o formato do UUID que o Discord manda).
pub fn sitekeyOk(s: []const u8) bool {
    if (s.len == 0 or s.len > max_sitekey) return false;
    for (s) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return false;
    return true;
}

/// Texto que vai num cabeçalho ou na página: ASCII visível, sem espaço nem quebra (nada
/// de injeção de cabeçalho), de 1 a `max` bytes.
pub fn visivel(s: []const u8, max: usize) bool {
    if (s.len == 0 or s.len > max) return false;
    for (s) |ch| if (ch < 0x21 or ch > 0x7e) return false;
    return true;
}

/// A resposta do hCaptcha que vai no `X-Captcha-Key` (e, crua, na linha JSON da janelinha:
/// nada de aspas nem barra invertida, que o hCaptcha também não usa).
pub fn chaveOk(s: []const u8) bool {
    if (!visivel(s, max_chave)) return false;
    return std.mem.indexOfAny(u8, s, "\"\\") == null;
}

/// O que um campo opcional virou: ausente (ou nulo, ou vazio), aceito, ou estragado.
fn opcional(v: std.json.Value, campo: []const u8, max: usize) error{Estragado}!?[]const u8 {
    const x = j.get(v, campo) orelse return null;
    if (x == .null) return null;
    const s = j.str(x) orelse return error.Estragado;
    if (s.len == 0) return null;
    if (!visivel(s, max)) return error.Estragado;
    return s;
}

/// O desafio de uma resposta de erro da API. null: não é captcha, ou é um que não dá
/// para mostrar (outro serviço, campo estragado) e o erro de antes fica.
pub fn ler(gpa: std.mem.Allocator, status: i64, body: []const u8) ?Desafio {
    // Captcha vem como 400 (às vezes 403); 401 é a sessão e 429 é o rate limit.
    if (status < 400 or status >= 500 or status == 401 or status == 429) return null;
    if (body.len == 0 or body.len > max_corpo) return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{}) catch return null;
    if (v != .object) return null;
    if (j.get(v, "captcha_key") == null and j.get(v, "captcha_sitekey") == null) return null;
    if (j.str(j.get(v, "captcha_service"))) |svc| if (!std.ascii.eqlIgnoreCase(svc, "hcaptcha")) return null;
    const sitekey = j.str(j.get(v, "captcha_sitekey")) orelse return null;
    if (!sitekeyOk(sitekey)) return null;
    const rqdata = opcional(v, "captcha_rqdata", max_rqdata) catch return null;
    const rqtoken = opcional(v, "captcha_rqtoken", max_rqtoken) catch return null;
    const sessao = opcional(v, "captcha_session_id", max_sessao) catch return null;
    const inv = if (j.get(v, "should_serve_invisible")) |x| x == .bool and x.bool else false;
    var d: Desafio = .{ .invisivel = inv };
    d.sitekey = gpa.dupe(u8, sitekey) catch return null;
    d.rqdata = Segredo.dupe(gpa, rqdata orelse "") catch return fail(gpa, d);
    d.rqtoken = Segredo.dupe(gpa, rqtoken orelse "") catch return fail(gpa, d);
    d.sessao = Segredo.dupe(gpa, sessao orelse "") catch return fail(gpa, d);
    return d;
}

fn fail(gpa: std.mem.Allocator, d: Desafio) ?Desafio {
    d.deinit(gpa);
    return null;
}

// --- O pedido repetido --------------------------------------------------------------

/// As linhas de cabeçalho do pedido repetido (terminadas em zero, para o curl).
pub const Linhas = struct {
    chave: [max_chave + 16]u8 = undefined,
    rqtoken: [max_rqtoken + 24]u8 = undefined,
    sessao: [max_sessao + 28]u8 = undefined,
    /// Até três linhas, na ordem do cliente oficial; o resto é null.
    out: [3]?[:0]const u8 = .{ null, null, null },

    /// Zera o que levou a resposta (o desafio não é guardado em lugar nenhum).
    pub fn limpar(l: *Linhas) void {
        std.crypto.secureZero(u8, &l.chave);
        std.crypto.secureZero(u8, &l.rqtoken);
        std.crypto.secureZero(u8, &l.sessao);
        l.out = .{ null, null, null };
    }
};

/// Monta as linhas para repetir o pedido com a resposta `chave`. null: a resposta ou um
/// campo do desafio não pode ir num cabeçalho (o pedido não sai).
pub fn cabecalhos(l: *Linhas, d: *const Desafio, chave: []const u8) ?[]const ?[:0]const u8 {
    if (!chaveOk(chave)) return null;
    var n: usize = 0;
    l.out[n] = std.fmt.bufPrintSentinel(&l.chave, "X-Captcha-Key: {s}", .{chave}, 0) catch return null;
    n += 1;
    if (d.rqtoken.len > 0) {
        if (!visivel(d.rqtoken.slice(), max_rqtoken)) return null;
        l.out[n] = std.fmt.bufPrintSentinel(&l.rqtoken, "X-Captcha-Rqtoken: {s}", .{d.rqtoken.slice()}, 0) catch return null;
        n += 1;
    }
    if (d.sessao.len > 0) {
        if (!visivel(d.sessao.slice(), max_sessao)) return null;
        l.out[n] = std.fmt.bufPrintSentinel(&l.sessao, "X-Captcha-Session-Id: {s}", .{d.sessao.slice()}, 0) catch return null;
        n += 1;
    }
    return l.out[0..n];
}

// --- De quem é o desafio -------------------------------------------------------------

/// O pedido que levou o captcha: o app repete este, e só este.
pub const Alvo = union(enum) {
    /// Entrar num servidor pelo convite (ui/invites.zig).
    convite: links.InviteCode,
    /// Pedido de amizade pelo perfil, pelo menu ou pela página Amigos.
    amizade: struct { user: types.Id, from: conta.Origin },
    /// Pedido de amizade pelo nome de usuário: o corpo do POST (alocado).
    amizade_nome: []const u8,
    /// Outro pedido que a rede guardou para repetir (o número dele, em net/discord.zig).
    repetir: u32,
    /// Um pedido da segurança da conta guardado pela rede (net/seguranca_net.zig).
    seguranca: u32,

    pub fn deinit(a: Alvo, gpa: std.mem.Allocator) void {
        switch (a) {
            .amizade_nome => |b| gpa.free(b),
            else => {},
        }
    }
};

/// Da rede para o app: este pedido levou um captcha (alocado; quem recebe solta).
pub const Pedido = struct {
    alvo: Alvo,
    desafio: Desafio,
    /// Só do `repetir`: o caminho (sem a consulta), para dizer o que foi.
    rota: []const u8 = "",

    pub fn deinit(p: Pedido, gpa: std.mem.Allocator) void {
        p.alvo.deinit(gpa);
        p.desafio.deinit(gpa);
        if (p.rota.len > 0) gpa.free(p.rota);
    }
};

/// Do app para a rede: repita o pedido com a resposta (`chave`), ou largue-o (null:
/// a pessoa cancelou e o erro de antes fica). A rede solta tudo.
pub const Resposta = struct {
    alvo: Alvo,
    desafio: Desafio,
    chave: ?Segredo,

    pub fn deinit(r: Resposta, gpa: std.mem.Allocator) void {
        r.alvo.deinit(gpa);
        r.desafio.deinit(gpa);
        if (r.chave) |k| k.free(gpa);
    }
};

/// Um pedido que deu captcha e que a rede pode guardar para repetir depois que a pessoa
/// resolver: só os que mudam algo e saem de um clique. Os automáticos (marcar como lido,
/// "digitando", configurações, interações com prazo de segundos) não abrem janela.
pub fn repetivel(method: []const u8, path: []const u8) bool {
    if (std.mem.eql(u8, method, "GET") or std.mem.eql(u8, method, "HEAD")) return false;
    const rota = path[0 .. std.mem.indexOfScalar(u8, path, '?') orelse path.len];
    const fora = [_][]const u8{ "/ack", "/typing", "/science", "/track", "settings-proto", "/read-states", "/interactions", "/auth/", "/remote-auth", "/settings" };
    for (fora) |f| if (std.mem.indexOf(u8, rota, f) != null) return false;
    return true;
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

/// `n` vezes o byte `ch` (para os testes).
fn rep(comptime ch: u8, comptime n: usize) *const [n]u8 {
    const a: [n]u8 = @splat(ch);
    return &a;
}

test "captcha: lê o desafio inteiro do Discord" {
    const body =
        \\{"captcha_key":["captcha-required"],"captcha_sitekey":"a9b5fb07-92ff-493f-86fe-352a2803b3df","captcha_service":"hcaptcha","captcha_rqdata":"Zm9v+YmFy/YmF6==","captcha_rqtoken":"IjEyMyI.abc_-","captcha_session_id":"f3a1c2d4-0000-1111-2222-333344445555","should_serve_invisible":true}
    ;
    const d = ler(t.allocator, 400, body).?;
    defer d.deinit(t.allocator);
    try t.expectEqualStrings("a9b5fb07-92ff-493f-86fe-352a2803b3df", d.sitekey);
    try t.expectEqualStrings("Zm9v+YmFy/YmF6==", d.rqdata.slice());
    try t.expectEqualStrings("IjEyMyI.abc_-", d.rqtoken.slice());
    try t.expectEqualStrings("f3a1c2d4-0000-1111-2222-333344445555", d.sessao.slice());
    try t.expect(d.invisivel);
    const c = try d.clone(t.allocator);
    defer c.deinit(t.allocator);
    try t.expectEqualStrings(d.rqdata.slice(), c.rqdata.slice());
}

test "captcha: só a chave do site basta; o resto é opcional" {
    const d = ler(t.allocator, 400, "{\"captcha_key\":[\"captcha-required\"],\"captcha_sitekey\":\"00000000-0000-0000-0000-000000000000\",\"captcha_service\":\"hcaptcha\",\"captcha_rqdata\":null,\"captcha_rqtoken\":\"\"}").?;
    defer d.deinit(t.allocator);
    try t.expectEqual(@as(u32, 0), d.rqdata.len);
    try t.expectEqual(@as(u32, 0), d.rqtoken.len);
    try t.expect(!d.invisivel);
    // Sem `captcha_service` (respostas antigas): é o hCaptcha.
    const e = ler(t.allocator, 403, "{\"captcha_sitekey\":\"abc-123\"}").?;
    e.deinit(t.allocator);
}

test "captcha: o que não é desafio, ou não dá para mostrar, fica como erro" {
    const a = t.allocator;
    // Sucesso, sessão, rate limit e erro do servidor nem são lidos.
    try t.expect(ler(a, 200, "{\"captcha_sitekey\":\"x\"}") == null);
    try t.expect(ler(a, 401, "{\"captcha_sitekey\":\"x\"}") == null);
    try t.expect(ler(a, 429, "{\"captcha_sitekey\":\"x\"}") == null);
    try t.expect(ler(a, 500, "{\"captcha_sitekey\":\"x\"}") == null);
    // Outro erro, JSON estragado, lista.
    try t.expect(ler(a, 400, "{\"code\":50035,\"message\":\"Invalid Form Body\"}") == null);
    try t.expect(ler(a, 400, "{\"captcha_sitekey\":\"x\"") == null);
    try t.expect(ler(a, 400, "[\"captcha_sitekey\"]") == null);
    // Sem a chave do site não há o que mostrar.
    try t.expect(ler(a, 400, "{\"captcha_key\":[\"captcha-required\"]}") == null);
    // Outro serviço.
    try t.expect(ler(a, 400, "{\"captcha_key\":[\"x\"],\"captcha_sitekey\":\"abc\",\"captcha_service\":\"recaptcha\"}") == null);
    // Chave do site com coisa que iria parar na página.
    try t.expect(ler(a, 400, "{\"captcha_sitekey\":\"abc\\\"};alert(1)//\"}") == null);
    try t.expect(ler(a, 400, "{\"captcha_sitekey\":\"" ++ rep('a', 65) ++ "\"}") == null);
    // Campo opcional estragado: quebra de linha, tipo errado, grande demais.
    try t.expect(ler(a, 400, "{\"captcha_sitekey\":\"abc\",\"captcha_rqtoken\":\"a\\r\\nX-Evil: 1\"}") == null);
    try t.expect(ler(a, 400, "{\"captcha_sitekey\":\"abc\",\"captcha_rqdata\":123}") == null);
    try t.expect(ler(a, 400, "{\"captcha_sitekey\":\"abc\",\"captcha_session_id\":\"" ++ rep('s', 513) ++ "\"}") == null);
}

test "captcha: os cabeçalhos do pedido repetido" {
    const a = t.allocator;
    const d = ler(a, 400, "{\"captcha_sitekey\":\"abc\",\"captcha_rqtoken\":\"rq.tok\",\"captcha_session_id\":\"sess-1\"}").?;
    defer d.deinit(a);
    var l: Linhas = .{};
    const hs = cabecalhos(&l, &d, "P1_eyJ0eXAi.abc-def_ghi").?;
    try t.expectEqual(@as(usize, 3), hs.len);
    try t.expectEqualStrings("X-Captcha-Key: P1_eyJ0eXAi.abc-def_ghi", hs[0].?);
    try t.expectEqualStrings("X-Captcha-Rqtoken: rq.tok", hs[1].?);
    try t.expectEqualStrings("X-Captcha-Session-Id: sess-1", hs[2].?);
    l.limpar();
    try t.expect(l.out[0] == null);

    // Sem rqtoken nem sessão: só a resposta.
    const s = ler(a, 400, "{\"captcha_sitekey\":\"abc\"}").?;
    defer s.deinit(a);
    var l2: Linhas = .{};
    const hs2 = cabecalhos(&l2, &s, "resposta").?;
    try t.expectEqual(@as(usize, 1), hs2.len);
    try t.expectEqualStrings("X-Captcha-Key: resposta", hs2[0].?);

    // A resposta não pode virar outro cabeçalho nem passar do teto.
    try t.expect(cabecalhos(&l2, &s, "abc\r\nAuthorization: x") == null);
    try t.expect(cabecalhos(&l2, &s, "com espaço") == null);
    try t.expect(cabecalhos(&l2, &s, "") == null);
    try t.expect(cabecalhos(&l2, &s, "a\"b") == null);
    try t.expect(cabecalhos(&l2, &s, "a\\b") == null);
    const grande = rep('k', max_chave + 1).*;
    try t.expect(cabecalhos(&l2, &s, &grande) == null);
    const cheia = rep('k', max_chave).*;
    try t.expect(cabecalhos(&l2, &s, &cheia) != null);
}

test "captcha: só os pedidos de um clique são repetidos" {
    try t.expect(repetivel("POST", "/users/@me/channels"));
    try t.expect(repetivel("POST", "/channels/1/messages"));
    try t.expect(repetivel("PUT", "/channels/1/recipients/2"));
    try t.expect(!repetivel("GET", "/users/@me"));
    try t.expect(!repetivel("POST", "/channels/1/messages/2/ack"));
    try t.expect(!repetivel("POST", "/channels/1/typing"));
    try t.expect(!repetivel("PATCH", "/users/@me/settings-proto/1"));
    try t.expect(!repetivel("POST", "/interactions"));
    try t.expect(!repetivel("POST", "/auth/logout"));
    try t.expect(!repetivel("PATCH", "/users/@me/guilds/1/settings"));
}

test "captcha: o segredo some do jeito que entrou" {
    const s = try Segredo.dupe(t.allocator, "abc");
    try t.expectEqualStrings("abc", s.slice());
    s.free(t.allocator);
    const v = try Segredo.dupe(t.allocator, "");
    try t.expectEqual(@as(u32, 0), v.len);
    v.free(t.allocator);
}
