//! A segurança e a privacidade da conta no Discord de verdade (core/seguranca.zig): cada
//! comando vira um pedido, e a resposta volta como evento. Roda na thread da rede,
//! chamado pelo gateway de net/discord.zig (`g` é o `Gateway` de lá).
//!
//! O que pede autenticação: o Discord responde 401 com o código 60003 e um `ticket`. O
//! pedido fica guardado aqui (com a senha, que nunca volta para a interface), a janela
//! da autenticação abre, o código vai no /mfa/finish e o MESMO pedido sai de novo, uma
//! vez, com o `X-Discord-MFA-Authorization` que ele devolve. A moderação de um servidor
//! que exige 2FA passa pelo mesmo caminho (`guardarModeracao`), e as configurações do
//! servidor também (`guardarServidor`: o 2FA da moderação, o link personalizado…). Captcha também: o pedido
//! espera a janelinha do hCaptcha (core/captcha.zig, alvo `.seguranca`).
//!
//! Troca de senha e ligar ou desligar a 2FA devolvem um token novo (os outros deixam de
//! valer): a conexão passa a usar ele na hora, e o app guarda como guardava o de antes.
//! A resposta de tudo daqui é zerada antes de sair da memória, e nada vai para o
//! registro de depuração.
const std = @import("std");
const seg = @import("../core/seguranca.zig");
const ev = @import("../core/event.zig");
const servidor = @import("../core/servidor.zig");
const servidor_net = @import("servidor_net.zig");
const conta_json = @import("conta_json.zig");
const privacidade_proto = @import("privacidade_proto.zig");
const pastas_net = @import("pastas_net.zig");
const status_proto = @import("status_proto.zig");
const j = @import("jsonx.zig");
const i18n = @import("../ui/i18n.zig");
const Value = std.json.Value;

/// O relógio do app (o SDL); nos testes, um fixo (sem janela nem SDL).
fn nowMs() i64 {
    if (@import("builtin").is_test) return 1_000_000;
    return @import("fake_gateway.zig").nowMs();
}

const alloc = std.heap.c_allocator;

/// O que espera a autenticação ou o captcha para sair de novo.
pub const Retentavel = union(enum) {
    conta: seg.Cmd,
    moderacao: ev.Moderate,
    /// Só os que `servidor.copiavel` aceita (a cópia é o próprio valor).
    servidor: servidor.Cmd,

    fn deinit(r: Retentavel) void {
        switch (r) {
            .conta => |c| c.deinit(alloc),
            .moderacao => |m| if (m.motivo.len > 0) alloc.free(m.motivo),
            .servidor => |c| servidor.freeCmd(alloc, c),
        }
    }
};

const Pendente = struct {
    id: u32,
    alvo: Retentavel,
    /// O ticket do desafio de autenticação (null: esperando o captcha).
    ticket: ?seg.Segredo,

    fn deinit(p: Pendente) void {
        p.alvo.deinit();
        if (p.ticket) |t| t.free(alloc);
    }
};

/// O que o gateway guarda daqui.
pub const NetState = struct {
    pendente: ?Pendente = null,
    seq: u32 = 0,
    /// Os nonces do pedido dos códigos de backup (cada um vale uma vez).
    nonces: ?seg.Nonces = null,
    /// Quando o token da conta trocou: o Discord derruba a conexão com 4004 logo depois.
    token_trocado_ms: i64 = 0,

    /// A conexão caiu com 4004 logo depois da troca do token: volta com o novo.
    pub fn tokenNovo(s: *const NetState, now_ms: i64) bool {
        return s.token_trocado_ms != 0 and now_ms - s.token_trocado_ms < 120_000;
    }

    pub fn deinit(s: *NetState) void {
        if (s.pendente) |p| p.deinit();
        if (s.nonces) |n| n.deinit(alloc);
        s.* = .{};
    }
};

fn emit(g: anytype, e: seg.Event) void {
    g.emit(.{ .seguranca = e });
}

fn feito(g: anytype, op: seg.Op, ok: bool, why: []const u8) void {
    const w: []const u8 = if (why.len > 0) alloc.dupe(u8, why) catch "" else "";
    emit(g, .{ .feito = .{ .op = op, .ok = ok, .why = w } });
}

/// Zera e solta uma resposta (as daqui podem levar token, códigos ou o e-mail).
fn largar(resp: anytype) void {
    std.crypto.secureZero(u8, resp.body.items);
    resp.body.deinit(alloc);
}

/// O motivo que o Discord deu (o erro do campo, senão a mensagem), ou o HTTP.
fn motivo(ar: std.mem.Allocator, status: anytype, body: []const u8) []const u8 {
    return conta_json.refusal(ar, body, "") orelse std.fmt.allocPrint(ar, "HTTP {d}", .{status}) catch "";
}

// --- O que chega pelo gateway ----------------------------------------------------------

/// A nossa conta no READY: o telefone, a 2FA, o e-mail verificado, a sessão deste app e
/// a privacidade das configurações.
pub fn onReady(g: anytype, d: Value) void {
    if (j.get(d, "user")) |u| info(g, u);
    if (j.str(j.get(d, "auth_session_id_hash"))) |h| emit(g, .{ .sessao_atual = .init(h) });
    emitirPrivacidade(g);
}

/// USER_UPDATE da nossa conta (o e-mail, o nome ou a 2FA mudaram aqui ou em outro aparelho).
pub fn onUserUpdate(g: anytype, u: Value) void {
    info(g, u);
}

fn optDupe(s: ?[]const u8) ?[]const u8 {
    const x = s orelse return null;
    return alloc.dupe(u8, x) catch null;
}

fn info(g: anytype, u: Value) void {
    const tem = j.get(u, "email") != null or j.get(u, "phone") != null;
    const mfa: ?bool = if (j.get(u, "mfa_enabled")) |m| m == .bool and m.bool else null;
    const ver = if (j.get(u, "verified")) |m| m == .bool and m.bool else false;
    // MFA_SMS (1 << 4) nas flags da conta.
    const flags = j.int(j.get(u, "flags"));
    emit(g, .{ .info = .{
        .username = optDupe(j.str(j.get(u, "username"))),
        .email = optDupe(j.str(j.get(u, "email"))),
        .phone = optDupe(j.str(j.get(u, "phone"))),
        .tem_contato = tem,
        .verificado = ver,
        .mfa = mfa,
        .sms = if (flags) |f| f & (1 << 4) != 0 else null,
    } });
}

/// A privacidade como está na cópia das configurações (READY, USER_SETTINGS_PROTO_UPDATE,
/// a resposta de cada PATCH). Sem cópia, nada (a página pede quando abrir).
pub fn emitirPrivacidade(g: anytype) void {
    const cache: *pastas_net.Cache = g.settingsCache();
    if (!cache.have) return;
    const p = privacidade_proto.ler(alloc, cache.bytes.items) catch return;
    emit(g, .{ .privacidade = p });
}

// --- Os comandos ------------------------------------------------------------------------

pub fn execute(g: anytype, cmd: seg.Cmd) void {
    switch (cmd) {
        .mfa => |m| responder(g, m.id, m.tipo, m.dado),
        .mfa_sms => |id| mandarSms(g, id),
        .privacidade => |m| privacidade(g, m),
        else => rodar(g, cmd, null, null),
    }
}

const Pedido = struct {
    method: [:0]const u8,
    path: []const u8,
    /// Alocado; com segredo dentro (zerado por `seg.soltar`).
    body: ?[]u8 = null,
};

fn montar(cmd: *const seg.Cmd, nonces: ?seg.Nonces, pb: []u8) !Pedido {
    return switch (cmd.*) {
        .senha => |x| .{ .method = "PATCH", .path = "/users/@me", .body = try seg.senhaBody(alloc, x.atual.slice(), x.nova.slice()) },
        .nome => |x| .{ .method = "PATCH", .path = "/users/@me", .body = try seg.nomeBody(alloc, x.nome.slice(), x.senha.slice()) },
        .email_codigo => .{ .method = "PUT", .path = "/users/@me/email" },
        .email_verificar => |c| .{ .method = "POST", .path = "/users/@me/email/verify-code", .body = try seg.codigoBody(alloc, c.slice()) },
        .email => |x| .{ .method = "PATCH", .path = "/users/@me", .body = try seg.emailBody(alloc, x.email.slice(), x.email_token.slice(), x.senha.slice()) },
        .verificar_reenviar => .{ .method = "POST", .path = "/auth/verify/resend" },
        .totp_ativar => |x| .{ .method = "POST", .path = "/users/@me/mfa/totp/enable", .body = try seg.totpBody(alloc, x.segredo.slice(), x.codigo.slice(), x.senha.slice()) },
        .totp_desativar => .{ .method = "POST", .path = "/users/@me/mfa/totp/disable" },
        .codigos_pedir => |s| .{ .method = "POST", .path = "/auth/verify/view-backup-codes-challenge", .body = try seg.senhaSoBody(alloc, s.slice()) },
        .codigos_ver => |x| blk: {
            const n = nonces orelse return error.SemNonce;
            const nonce = if (x.regenerar) n.regenerar else n.ver;
            break :blk .{ .method = "POST", .path = "/users/@me/mfa/codes-verification", .body = try seg.codigosBody(alloc, x.chave.slice(), nonce.slice(), x.regenerar) };
        },
        .sms_ligar => |s| .{ .method = "POST", .path = "/users/@me/mfa/sms/enable", .body = try seg.senhaSoBody(alloc, s.slice()) },
        .sms_desligar => |s| .{ .method = "POST", .path = "/users/@me/mfa/sms/disable", .body = try seg.senhaSoBody(alloc, s.slice()) },
        .sessoes => .{ .method = "GET", .path = "/auth/sessions" },
        .sair_sessoes => |l| .{ .method = "POST", .path = "/auth/sessions/logout", .body = try seg.logoutBody(alloc, l) },
        .apps => .{ .method = "GET", .path = "/oauth2/tokens" },
        .desautorizar => |id| .{ .method = "DELETE", .path = try std.fmt.bufPrint(pb, "/oauth2/tokens/{d}", .{id}) },
        .conexoes => .{ .method = "GET", .path = "/users/@me/connections" },
        .conexao_mudar => |x| .{ .method = "PATCH", .path = seg.conexaoPath(pb, x.tipo.slice(), x.id.slice()) orelse return error.Invalid, .body = try seg.conexaoBody(alloc, x.campo, x.valor) },
        .conexao_remover => |x| .{ .method = "DELETE", .path = seg.conexaoPath(pb, x.tipo.slice(), x.id.slice()) orelse return error.Invalid },
        .conexao_autorizar => |tp| blk: {
            if (!seg.tipoOk(tp.slice())) return error.Invalid;
            break :blk .{ .method = "GET", .path = try std.fmt.bufPrint(pb, "/connections/{s}/authorize", .{tp.slice()}) };
        },
        .desativar => |s| .{ .method = "POST", .path = "/users/@me/disable", .body = try seg.senhaSoBody(alloc, s.slice()) },
        .excluir => |s| .{ .method = "POST", .path = "/users/@me/delete", .body = try seg.senhaSoBody(alloc, s.slice()) },
        .dados_ver => .{ .method = "GET", .path = "/users/@me/harvest" },
        .dados_pedir => .{ .method = "POST", .path = "/users/@me/harvest", .body = try alloc.dupe(u8, "{}") },
        .privacidade, .mfa, .mfa_sms => error.Invalid,
    };
}

/// Um pedido. `mfa`: a repetição depois da autenticação (o cabeçalho); `captcha_hs`: a
/// repetição depois do captcha. Na primeira vez, um desafio guarda o pedido e abre a janela.
fn rodar(g: anytype, cmd: seg.Cmd, mfa: ?[:0]const u8, captcha_hs: ?[]const ?[:0]const u8) void {
    const op = cmd.op();
    var pb: [256]u8 = undefined;
    const p = montar(&cmd, g.seguranca.nonces, &pb) catch |err| {
        if (err == error.SemNonce) return feito(g, op, false, i18n.tr("o pedido dos códigos venceu: peça de novo com a senha", "the backup codes request expired: ask again with your password"));
        return feito(g, op, false, "");
    };
    defer if (p.body) |b| seg.soltar(alloc, b);
    // Nada daqui repete sozinho (a senha não sai duas vezes sem a pessoa saber).
    g.no_retry = true;
    defer g.no_retry = false;
    g.mfa_linha = mfa;
    g.captcha_proprio = true;
    g.captcha_linhas = captcha_hs;
    var resp = g.request(p.method, p.path, p.body) orelse return feito(g, op, false, "");
    defer largar(&resp);
    if (g.takeDesafio()) |d| {
        if (captcha_hs == null) {
            const id = guardar(g, .{ .conta = cmd }, null) orelse {
                d.deinit(alloc);
                return feito(g, op, false, "");
            };
            return g.emit(.{ .captcha = .{ .alvo = .{ .seguranca = id }, .desafio = d } });
        }
        d.deinit(alloc);
    }
    if (mfa == null) if (seg.lerMfa(alloc, resp.status, resp.body.items)) |dm| {
        const id = guardar(g, .{ .conta = cmd }, dm.ticket) orelse return feito(g, op, false, "");
        return emit(g, .{ .mfa = .{ .id = id, .metodos = dm.metodos, .op = op } });
    };
    concluir(g, cmd, resp.status, resp.body.items);
}

/// Guarda uma cópia do pedido (o comando é solto pelo gateway depois). Fica com `ticket`.
/// O que esperava antes é largado: quem pediu fica sabendo que não saiu.
fn guardar(g: anytype, alvo: Retentavel, ticket: ?seg.Segredo) ?u32 {
    const copia: Retentavel = switch (alvo) {
        .conta => |c| .{ .conta = c.clone(alloc) catch {
            if (ticket) |t| t.free(alloc);
            return null;
        } },
        .moderacao => |m| blk: {
            var x = m;
            x.motivo = if (m.motivo.len > 0) alloc.dupe(u8, m.motivo) catch "" else "";
            break :blk .{ .moderacao = x };
        },
        .servidor => |c| .{ .servidor = c },
    };
    if (g.seguranca.pendente) |old| {
        g.seguranca.pendente = null;
        falhou(g, old.alvo, "");
        old.deinit();
    }
    g.seguranca.seq +%= 1;
    if (g.seguranca.seq == 0) g.seguranca.seq = 1;
    g.seguranca.pendente = .{ .id = g.seguranca.seq, .alvo = copia, .ticket = ticket };
    return g.seguranca.seq;
}

/// A moderação pediu autenticação (servidor que exige 2FA): espera a janela como os
/// pedidos da conta. false: não deu para guardar (fica o erro).
pub fn guardarModeracao(g: anytype, m: ev.Moderate, d: seg.DesafioMfa) bool {
    const id = guardar(g, .{ .moderacao = m }, d.ticket) orelse return false;
    emit(g, .{ .mfa = .{ .id = id, .metodos = d.metodos, .op = .moderacao } });
    return true;
}

/// Uma mudança nas configurações do servidor pediu autenticação: espera a janela como os
/// pedidos da conta (só os comandos que `servidor.copiavel` aceita). false: não deu para
/// guardar (fica o erro).
pub fn guardarServidor(g: anytype, cmd: servidor.Cmd, d: seg.DesafioMfa) bool {
    if (!servidor.copiavel(cmd)) {
        d.deinit(alloc);
        return false;
    }
    const id = guardar(g, .{ .servidor = cmd }, d.ticket) orelse return false;
    emit(g, .{ .mfa = .{ .id = id, .metodos = d.metodos, .op = .servidor } });
    return true;
}

/// Quem esperava fica sabendo que não saiu. A moderação e o servidor respondem pelo
/// caminho deles; a janela da autenticação fecha pelo `feito` dela.
fn falhou(g: anytype, alvo: Retentavel, why: []const u8) void {
    switch (alvo) {
        .conta => |c| return feito(g, c.op(), false, why),
        .moderacao => |m| g.emit(.{ .moderated = .{ .req = m.req, .guild = m.guild, .user = m.user, .acao = m.acao, .ok = false, .status = 401, .code = 60003, .ate_s = m.ate_s } }),
        .servidor => |c| g.emit(.{ .servidor = .{ .feito = .{ .req = c.reqDe(), .ok = false, .status = 401, .code = 60003, .motivo = servidor.Motivo.de(why), .sem_autenticacao = true } } }),
    }
    feito(g, .mfa, false, why);
}

/// O pendente `id`, tirado da espera (null: já foi largado ou trocado por outro).
fn tirar(g: anytype, id: u32) ?Pendente {
    const p = g.seguranca.pendente orelse return null;
    if (p.id != id) return null;
    g.seguranca.pendente = null;
    return p;
}

/// A janela da autenticação respondeu. Código errado: ela continua aberta com o motivo.
fn responder(g: anytype, id: u32, tipo: seg.TipoMfa, dado: ?seg.Segredo) void {
    const d = dado orelse {
        const p = tirar(g, id) orelse return;
        defer p.deinit();
        return falhou(g, p.alvo, i18n.tr("a autenticação foi cancelada", "authentication was cancelled"));
    };
    const pend = g.seguranca.pendente orelse return emit(g, .{ .feito = .{ .op = .mfa, .ok = false } });
    if (pend.id != id) return emit(g, .{ .feito = .{ .op = .mfa, .ok = false } });
    const ticket = pend.ticket orelse return;
    const body = seg.finishBody(alloc, ticket.slice(), tipo, d.slice()) catch return;
    defer seg.soltar(alloc, body);
    g.no_retry = true;
    defer g.no_retry = false;
    var resp = g.request("POST", "/mfa/finish", body) orelse return erradoMfa(g, id, i18n.tr("sem conexão com o Discord", "no connection to Discord"));
    defer largar(&resp);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    if (resp.status >= 300) {
        const why = motivo(arena.allocator(), resp.status, resp.body.items);
        // Código errado (ou muitas tentativas): a janela fica. O resto acaba com o pedido.
        if (resp.status == 400 or resp.status == 429) return erradoMfa(g, id, why);
        const p = tirar(g, id) orelse return;
        defer p.deinit();
        return falhou(g, p.alvo, why);
    }
    const tok = seg.lerToken(alloc, resp.body.items) orelse {
        const p = tirar(g, id) orelse return;
        defer p.deinit();
        return falhou(g, p.alvo, i18n.tr("o Discord não devolveu a autorização", "Discord didn't return the authorization"));
    };
    defer tok.free(alloc);
    var linha: seg.LinhaMfa = .{};
    defer linha.limpar();
    const l = linha.montar(tok.slice()) orelse return;
    const p = tirar(g, id) orelse return;
    defer p.deinit();
    switch (p.alvo) {
        .conta => |c| rodar(g, c, l, null),
        .moderacao => |m| g.moderateEx(m, l),
        .servidor => |c| servidor_net.mudar(g, c, l),
    }
    // A conta responde pelo `feito` do pedido; a moderação e o servidor, pelo caminho
    // deles: a janela da autenticação fecha com este.
    if (p.alvo != .conta) feito(g, .mfa, true, "");
}

fn erradoMfa(g: anytype, id: u32, why: []const u8) void {
    const w: []const u8 = if (why.len > 0) alloc.dupe(u8, why) catch "" else "";
    emit(g, .{ .mfa_errado = .{ .id = id, .why = w } });
}

/// O código por SMS para o pedido que espera.
fn mandarSms(g: anytype, id: u32) void {
    const pend = g.seguranca.pendente orelse return;
    if (pend.id != id) return;
    const ticket = pend.ticket orelse return;
    const body = seg.smsBody(alloc, ticket.slice()) catch return;
    defer seg.soltar(alloc, body);
    g.no_retry = true;
    defer g.no_retry = false;
    var resp = g.request("POST", "/auth/mfa/sms/send", body) orelse return erradoMfa(g, id, i18n.tr("sem conexão com o Discord", "no connection to Discord"));
    defer largar(&resp);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();
    if (resp.status >= 300) return erradoMfa(g, id, motivo(ar, resp.status, resp.body.items));
    const v = std.json.parseFromSliceLeaky(Value, ar, resp.body.items, .{}) catch Value{ .null = {} };
    emit(g, .{ .mfa_sms = .{ .id = id, .para = .init(j.str(j.get(v, "phone")) orelse "") } });
}

/// A janelinha do captcha respondeu: o pedido guardado sai de novo com a resposta.
pub fn captchaRetry(g: anytype, id: u32, hs: []const ?[:0]const u8) void {
    const p = tirar(g, id) orelse return g.notice("o pedido do captcha já tinha sido largado", "the request for that captcha was already dropped", .{});
    defer p.deinit();
    switch (p.alvo) {
        .conta => |c| rodar(g, c, null, hs),
        .moderacao => |m| g.moderateEx(m, null),
        .servidor => |c| servidor_net.mudar(g, c, null),
    }
}

/// A pessoa desistiu do captcha (ou a janelinha não abre aqui): fica o erro.
pub fn captchaCancel(g: anytype, id: u32) void {
    const p = tirar(g, id) orelse return;
    defer p.deinit();
    falhou(g, p.alvo, i18n.tr("o Discord pediu uma verificação e ela não foi feita", "Discord asked for a security check and it wasn't done"));
}

/// Troca o token da conexão pelo novo (o de antes deixou de valer) e avisa o app, que guarda.
fn trocarToken(g: anytype, tk: seg.Segredo) void {
    const z = alloc.dupeSentinel(u8, tk.slice(), 0) catch return tk.free(alloc);
    std.crypto.secureZero(u8, g.token);
    alloc.free(g.token);
    g.token = z;
    g.seguranca.token_trocado_ms = nowMs();
    emit(g, .{ .token = tk });
}

/// A resposta de um pedido que saiu (o desafio, se havia, já passou).
fn concluir(g: anytype, cmd: seg.Cmd, status: anytype, body: []const u8) void {
    const op = cmd.op();
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();
    if (status >= 300) {
        switch (op) {
            .sessoes => emit(g, .{ .sessoes = null }),
            .apps => emit(g, .{ .apps = null }),
            .conexoes => emit(g, .{ .conexoes = null }),
            .dados_ver => emit(g, .{ .dados = null }),
            // Os códigos são de um pedido só: depois de um não, pede de novo com a senha.
            .codigos_ver => if (status != 400) if (g.seguranca.nonces) |n| {
                n.deinit(alloc);
                g.seguranca.nonces = null;
            },
            else => {},
        }
        return feito(g, op, false, motivo(ar, status, body));
    }
    switch (cmd) {
        .senha, .totp_ativar, .totp_desativar => {
            if (seg.lerToken(alloc, body)) |tk| trocarToken(g, tk);
            if (cmd == .totp_ativar) if (seg.lerCodigos(alloc, body)) |l| emit(g, .{ .codigos = l });
        },
        .email_verificar => {
            const tk = seg.lerToken(alloc, body) orelse return feito(g, op, false, i18n.tr("o Discord não devolveu o token do e-mail", "Discord didn't return the email token"));
            emit(g, .{ .email_token = tk });
        },
        .codigos_pedir => {
            const n = seg.lerNonces(alloc, body) orelse return feito(g, op, false, i18n.tr("o Discord respondeu sem o que o app precisa para mostrar os códigos", "Discord answered without what the app needs to show the codes"));
            if (g.seguranca.nonces) |old| old.deinit(alloc);
            g.seguranca.nonces = n;
            emit(g, .codigos_desafio);
        },
        .codigos_ver => {
            if (g.seguranca.nonces) |n| n.deinit(alloc);
            g.seguranca.nonces = null;
            const l = seg.lerCodigos(alloc, body) orelse return feito(g, op, false, i18n.tr("o Discord não mandou os códigos", "Discord didn't send the codes"));
            emit(g, .{ .codigos = l });
        },
        .sessoes => emit(g, .{ .sessoes = seg.lerSessoes(alloc, body) }),
        .apps => emit(g, .{ .apps = seg.lerApps(alloc, body) }),
        .conexoes => emit(g, .{ .conexoes = seg.lerConexoes(alloc, body) }),
        .conexao_autorizar => {
            const u = seg.lerUrl(alloc, body) orelse return feito(g, op, false, i18n.tr("o Discord não mandou um link de autorização para esse tipo", "Discord didn't send an authorization link for that type"));
            emit(g, .{ .conexao_url = u });
        },
        // 204 = nunca pediu.
        .dados_ver, .dados_pedir => emit(g, .{ .dados = if (status == 204) seg.Dados{} else seg.lerDados(body) }),
        else => {},
    }
    feito(g, op, true, "");
}

// --- A privacidade (nas configurações da conta) -----------------------------------------

/// As configurações gerais como estão na conta (sem cópia guardada).
fn atuais(g: anytype, ar: std.mem.Allocator) ?[]u8 {
    var resp = g.request("GET", "/users/@me/settings-proto/1", null) orelse return null;
    defer resp.body.deinit(alloc);
    if (resp.status != 200) return null;
    const v = std.json.parseFromSliceLeaky(Value, ar, resp.body.items, .{}) catch return null;
    return status_proto.decodeBase64(ar, j.str(j.get(v, "settings")) orelse return null) catch null;
}

/// Lê a cópia das configurações, troca só o campo que mudou e grava, com a versão da
/// cópia: um pedido. Outro aparelho gravou no meio (`out_of_date`): aplica de novo sobre
/// o que a resposta trouxe, uma vez. Dando certo ou não, a página recebe o que vale.
fn privacidade(g: anytype, m: seg.Mudanca) void {
    const cache: *pastas_net.Cache = g.settingsCache();
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();
    defer emitirPrivacidade(g);
    var tries: u8 = 0;
    while (true) : (tries += 1) {
        if (!cache.have) {
            const got = atuais(g, ar) orelse return feito(g, .privacidade, false, i18n.tr("não deu para ler as configurações", "couldn't read the settings"));
            cache.set(got);
        }
        const raw = ar.dupe(u8, cache.bytes.items) catch return feito(g, .privacidade, false, "");
        const e = privacidade_proto.editar(ar, raw, m) catch
            return feito(g, .privacidade, false, i18n.tr("as configurações vieram num formato que o app não entende: nada foi mudado", "the settings came in a format the app doesn't understand: nothing was changed"));
        const body = privacidade_proto.patchBody(ar, raw, e) catch return feito(g, .privacidade, false, "");
        var resp = g.request("PATCH", "/users/@me/settings-proto/1", body) orelse return feito(g, .privacidade, false, "");
        defer resp.body.deinit(alloc);
        if (resp.status >= 300) return feito(g, .privacidade, false, motivo(ar, resp.status, resp.body.items));
        const v = std.json.parseFromSliceLeaky(Value, ar, resp.body.items, .{}) catch null;
        const stale = if (v) |x| if (j.get(x, "out_of_date")) |o| o == .bool and o.bool else false else false;
        // A resposta traz as configurações como ficaram: é a cópia nova.
        const saved = if (v) |x| if (j.str(j.get(x, "settings"))) |st| status_proto.decodeBase64(ar, st) catch null else null else null;
        if (saved) |x| cache.set(x) else cache.forget();
        if (stale) {
            if (tries == 0) continue;
            return feito(g, .privacidade, false, i18n.tr("as configurações mudaram em outro aparelho: tente de novo", "the settings changed on another device: try again"));
        }
        return feito(g, .privacidade, true, "");
    }
}

// --- Testes ---------------------------------------------------------------------------

const tst = std.testing;

/// Um gateway de mentira: responde na ordem de `respostas` e anota cada pedido (o
/// método, o caminho, o cabeçalho da autenticação e uma cópia do corpo).
const Falso = struct {
    seguranca: NetState = .{},
    no_retry: bool = false,
    mfa_linha: ?[:0]const u8 = null,
    captcha_proprio: bool = false,
    captcha_linhas: ?[]const ?[:0]const u8 = null,
    token: [:0]u8,
    settings1: pastas_net.Cache = .{},
    respostas: []const struct { status: c_long, body: []const u8 },
    n: usize = 0,
    pedidos: std.ArrayList(Anotado) = .empty,
    eventos: std.ArrayList(ev.Event) = .empty,

    const Anotado = struct { method: []const u8, path: []u8, mfa: []u8, body: []u8 };
    const Resp = struct { status: c_long, body: std.ArrayList(u8) };

    pub fn request(f: *Falso, method: [:0]const u8, path: []const u8, body: ?[]const u8) ?Resp {
        f.pedidos.append(alloc, .{
            .method = method,
            .path = alloc.dupe(u8, path) catch unreachable,
            .mfa = alloc.dupe(u8, f.mfa_linha orelse "") catch unreachable,
            .body = alloc.dupe(u8, body orelse "") catch unreachable,
        }) catch unreachable;
        // Como o de verdade: o cabeçalho e o captcha são só deste pedido.
        f.mfa_linha = null;
        f.captcha_proprio = false;
        f.captcha_linhas = null;
        if (f.n >= f.respostas.len) return null;
        const r = f.respostas[f.n];
        f.n += 1;
        var b: std.ArrayList(u8) = .empty;
        b.appendSlice(alloc, r.body) catch unreachable;
        return .{ .status = r.status, .body = b };
    }
    pub fn takeDesafio(_: *Falso) ?@import("../core/captcha.zig").Desafio {
        return null;
    }
    pub fn emit(f: *Falso, e: ev.Event) void {
        f.eventos.append(alloc, e) catch unreachable;
    }
    pub fn notice(_: *Falso, comptime _: []const u8, comptime _: []const u8, _: anytype) void {}
    pub fn settingsCache(f: *Falso) *pastas_net.Cache {
        return &f.settings1;
    }
    pub fn moderateEx(_: *Falso, _: ev.Moderate, _: ?[:0]const u8) void {}

    fn deinit(f: *Falso) void {
        for (f.pedidos.items) |p| {
            alloc.free(p.path);
            alloc.free(p.mfa);
            alloc.free(p.body);
        }
        f.pedidos.deinit(alloc);
        for (f.eventos.items) |e| switch (e) {
            .seguranca => |x| x.deinit(alloc),
            else => {},
        };
        f.eventos.deinit(alloc);
        f.seguranca.deinit();
        f.settings1.deinit();
        alloc.free(f.token);
    }

    fn evento(f: *Falso, i: usize) seg.Event {
        return f.eventos.items[i].seguranca;
    }
};

const pede_mfa =
    \\{"message":"Two factor is required for this operation","code":60003,"mfa":{"ticket":"tk.1","methods":[{"type":"totp","backup_codes_allowed":true},{"type":"password"}]}}
;

fn senhaCmd() !seg.Cmd {
    return .{ .senha = .{ .atual = try seg.Segredo.dupe(alloc, "velha-senha"), .nova = try seg.Segredo.dupe(alloc, "nova-senha-boa") } };
}

/// Como o gateway: executa e solta o comando.
fn rodarCmd(f: *Falso, cmd: seg.Cmd) void {
    execute(f, cmd);
    cmd.deinit(alloc);
}

test "segurança na rede: o pedido que pede autenticação sai de novo com a autorização" {
    var f: Falso = .{ .token = try alloc.dupeSentinel(u8, "token.velho", 0), .respostas = &.{
        .{ .status = 401, .body = pede_mfa },
        .{ .status = 200, .body = "{\"token\":\"jwt.da.autenticacao\"}" },
        .{ .status = 200, .body = "{\"id\":\"1\",\"token\":\"token.novo\"}" },
    } };
    defer f.deinit();
    rodarCmd(&f, try senhaCmd());
    // Primeiro: o desafio vira a janela, e o pedido fica guardado (com a senha).
    try tst.expectEqual(@as(usize, 1), f.eventos.items.len);
    const m = f.evento(0).mfa;
    try tst.expect(m.metodos.totp and m.metodos.backup and m.metodos.password and !m.metodos.sms);
    try tst.expectEqual(seg.Op.senha, m.op);
    try tst.expect(f.seguranca.pendente != null);
    try tst.expectEqualStrings("/users/@me", f.pedidos.items[0].path);
    try tst.expect(f.pedidos.items[0].mfa.len == 0);
    // O código: /mfa/finish com o ticket, e o MESMO pedido com o cabeçalho que ele devolveu.
    rodarCmd(&f, .{ .mfa = .{ .id = m.id, .tipo = .totp, .dado = try seg.Segredo.dupe(alloc, "123456") } });
    try tst.expectEqual(@as(usize, 3), f.pedidos.items.len);
    try tst.expectEqualStrings("/mfa/finish", f.pedidos.items[1].path);
    try tst.expectEqualStrings("{\"ticket\":\"tk.1\",\"mfa_type\":\"totp\",\"data\":\"123456\"}", f.pedidos.items[1].body);
    try tst.expectEqualStrings("PATCH", f.pedidos.items[2].method);
    try tst.expectEqualStrings("/users/@me", f.pedidos.items[2].path);
    try tst.expectEqualStrings("X-Discord-MFA-Authorization: jwt.da.autenticacao", f.pedidos.items[2].mfa);
    try tst.expectEqualStrings(f.pedidos.items[0].body, f.pedidos.items[2].body);
    try tst.expect(std.mem.indexOf(u8, f.pedidos.items[2].body, "nova-senha-boa") != null);
    // O token novo vale na conexão e vai para o app guardar; o pedido acabou.
    try tst.expectEqualStrings("token.novo", f.token);
    try tst.expectEqualStrings("token.novo", f.evento(1).token.slice());
    try tst.expect(f.evento(2).feito.ok and f.evento(2).feito.op == .senha);
    try tst.expect(f.seguranca.pendente == null);
    try tst.expect(f.seguranca.tokenNovo(nowMs()));
}

test "segurança na rede: código errado deixa a janela; cancelar larga o pedido" {
    var f: Falso = .{ .token = try alloc.dupeSentinel(u8, "token.velho", 0), .respostas = &.{
        .{ .status = 401, .body = pede_mfa },
        .{ .status = 400, .body = "{\"message\":\"Invalid two-factor code\",\"code\":60008}" },
    } };
    defer f.deinit();
    rodarCmd(&f, try senhaCmd());
    const id = f.evento(0).mfa.id;
    rodarCmd(&f, .{ .mfa = .{ .id = id, .tipo = .totp, .dado = try seg.Segredo.dupe(alloc, "000000") } });
    const errado = f.evento(1).mfa_errado;
    try tst.expectEqual(id, errado.id);
    try tst.expectEqualStrings("Invalid two-factor code", errado.why);
    try tst.expect(f.seguranca.pendente != null);
    // Uma resposta para outro pedido não mexe neste.
    rodarCmd(&f, .{ .mfa = .{ .id = id + 7, .tipo = .totp, .dado = null } });
    try tst.expect(f.seguranca.pendente != null);
    rodarCmd(&f, .{ .mfa = .{ .id = id, .tipo = .totp, .dado = null } });
    try tst.expect(f.seguranca.pendente == null);
    const fim = f.evento(f.eventos.items.len - 1).feito;
    try tst.expect(!fim.ok and fim.op == .senha and fim.why.len > 0);
    // Nada saiu depois do código errado, e o token não mudou.
    try tst.expectEqual(@as(usize, 2), f.pedidos.items.len);
    try tst.expectEqualStrings("token.velho", f.token);
}

test "segurança na rede: listas, recusas e o pedido sem autenticação" {
    var f: Falso = .{ .token = try alloc.dupeSentinel(u8, "t", 0), .respostas = &.{
        .{ .status = 200, .body = "{\"user_sessions\":[{\"id_hash\":\"aGFzaA==\",\"approx_last_used_time\":\"2026-11-01T10:00:00+00:00\",\"client_info\":{\"os\":\"Linux\"}}]}" },
        .{ .status = 400, .body = "{\"code\":50035,\"errors\":{\"username\":{\"_errors\":[{\"code\":\"USERNAME_ALREADY_TAKEN\",\"message\":\"Username is unavailable.\"}]}},\"message\":\"Invalid Form Body\"}" },
    } };
    defer f.deinit();
    rodarCmd(&f, .sessoes);
    const l = f.evento(0).sessoes.?;
    try tst.expectEqual(@as(usize, 1), l.len);
    try tst.expectEqualStrings("Linux", l[0].os.slice());
    try tst.expect(f.evento(1).feito.ok);
    rodarCmd(&f, .{ .nome = .{ .nome = .init("Ana.Nova"), .senha = try seg.Segredo.dupe(alloc, "s") } });
    try tst.expectEqualStrings("{\"username\":\"ana.nova\",\"password\":\"s\"}", f.pedidos.items[1].body);
    const r = f.evento(2).feito;
    try tst.expect(!r.ok and r.op == .nome);
    // O motivo é o do campo, não o "Invalid Form Body" de cima.
    try tst.expectEqualStrings("Username is unavailable.", r.why);
    try tst.expect(f.seguranca.pendente == null);
}

test "segurança na rede: o 2FA da moderação do servidor pede autenticação e sai de novo com ela" {
    var f: Falso = .{ .token = try alloc.dupeSentinel(u8, "t", 0), .respostas = &.{
        .{ .status = 401, .body = pede_mfa },
        .{ .status = 200, .body = "{\"token\":\"jwt.da.autenticacao\"}" },
        .{ .status = 200, .body = "{\"level\":1}" },
    } };
    defer f.deinit();
    // Como o gateway manda (servidor_net.execute cai no mesmo caminho).
    servidor_net.mudar(&f, .{ .mfa = .{ .req = 42, .guild = 7, .nivel = 1 } }, null);
    // A tela do servidor ainda não recebe nada: a janela da autenticação abre.
    try tst.expectEqual(@as(usize, 1), f.eventos.items.len);
    const m = f.evento(0).mfa;
    try tst.expectEqual(seg.Op.servidor, m.op);
    try tst.expectEqualStrings("POST", f.pedidos.items[0].method);
    try tst.expectEqualStrings("/guilds/7/mfa", f.pedidos.items[0].path);
    rodarCmd(&f, .{ .mfa = .{ .id = m.id, .tipo = .totp, .dado = try seg.Segredo.dupe(alloc, "123456") } });
    try tst.expectEqual(@as(usize, 3), f.pedidos.items.len);
    try tst.expectEqualStrings("/mfa/finish", f.pedidos.items[1].path);
    try tst.expectEqualStrings("/guilds/7/mfa", f.pedidos.items[2].path);
    try tst.expectEqualStrings("X-Discord-MFA-Authorization: jwt.da.autenticacao", f.pedidos.items[2].mfa);
    try tst.expectEqualStrings(f.pedidos.items[0].body, f.pedidos.items[2].body);
    // A tela do servidor recebe o "feito" do pedido dela, e a janela fecha com o dela.
    const sf = f.eventos.items[1].servidor.feito;
    try tst.expect(sf.ok and sf.req == 42);
    try tst.expect(f.evento(2).feito.ok and f.evento(2).feito.op == .mfa);
    try tst.expect(f.seguranca.pendente == null);
}

test "segurança na rede: no servidor, cancelar devolve o 60003 marcado e sem ticket fica o erro de sempre" {
    const InviteCode = @import("../core/links.zig").InviteCode;
    var f: Falso = .{ .token = try alloc.dupeSentinel(u8, "t", 0), .respostas = &.{
        .{ .status = 401, .body = pede_mfa },
        .{ .status = 403, .body = "{\"message\":\"Two factor is required for this operation\",\"code\":60003}" },
        .{ .status = 401, .body = pede_mfa },
    } };
    defer f.deinit();
    servidor_net.mudar(&f, .{ .salvar_vanity = .{ .req = 9, .guild = 7, .code = InviteCode.init("larper") } }, null);
    const id = f.evento(0).mfa.id;
    rodarCmd(&f, .{ .mfa = .{ .id = id, .tipo = .totp, .dado = null } });
    const c1 = f.eventos.items[1].servidor.feito;
    try tst.expect(!c1.ok and c1.req == 9 and c1.code == 60003 and c1.sem_autenticacao);
    try tst.expect(!f.evento(2).feito.ok and f.evento(2).feito.op == .mfa);
    try tst.expect(f.seguranca.pendente == null);
    // 60003 sem o objeto `mfa` (a conta não tem 2FA): a janela não abre, fica o erro.
    servidor_net.mudar(&f, .{ .mfa = .{ .req = 10, .guild = 7, .nivel = 1 } }, null);
    const c2 = f.eventos.items[3].servidor.feito;
    try tst.expect(!c2.ok and c2.req == 10 and c2.code == 60003 and !c2.sem_autenticacao);
    try tst.expect(f.seguranca.pendente == null);
    // Um comando com textos alocados não espera a janela: fica o erro (60003).
    servidor_net.mudar(&f, .{ .criar_canal = .{ .req = 11, .guild = 7, .tipo = .texto, .nome = "geral" } }, null);
    const c3 = f.eventos.items[4].servidor.feito;
    try tst.expect(!c3.ok and c3.req == 11 and c3.code == 60003);
    try tst.expect(f.seguranca.pendente == null);
    try tst.expectEqual(@as(usize, 5), f.eventos.items.len);
}
