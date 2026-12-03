//! As janelas da segurança da conta (state.Popup.seguranca): trocar o nome de usuário,
//! o e-mail e a senha, ligar o app autenticador (o QR, a chave e os códigos de backup),
//! tirar a 2FA, ver e refazer os códigos de backup, ligar e desligar o SMS, desativar e
//! excluir a conta, pedir os dados e a autenticação que o Discord pede num pedido
//! sensível (a de um servidor que exige 2FA para moderar também).
//!
//! Senhas e códigos ficam só nestes buffers, mascarados na tela, até o clique: aí vão
//! como `Segredo` (o Inspetor não mostra) e os buffers são zerados. Fechando a janela
//! (botão, Esc, clique fora ou outra janela por cima), `vigiar` zera tudo, e a
//! autenticação que ficou sem resposta é cancelada.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const state = @import("state.zig");
const sys = @import("../platform/sys.zig");
const seg = @import("../core/seguranca.zig");
const qr = @import("../core/qr.zig");
const servidor_ui = @import("servidor.zig");

const ca = std.heap.c_allocator;

pub const Tipo = state.SegurancaDialogo;

extern fn RAND_bytes(buf: [*]u8, num: c_int) c_int;

// --- Os buffers (zerados ao fechar) ------------------------------------------------------

var senha_buf: [300]u8 = @splat(0);
var nova_buf: [300]u8 = @splat(0);
var confirma_buf: [300]u8 = @splat(0);
var codigo_buf: [64]u8 = @splat(0);
/// E-mail novo, nome de usuário novo ou o nome digitado para confirmar.
var texto_buf: [260]u8 = @splat(0);
/// O segredo do app autenticador e o QR dele.
var segredo: [seg.len_segredo]u8 = @splat(0);
var segredo_ok = false;
var qr_code: qr.Code = .{};
var qr_ok = false;
/// Que janela estava aberta no quadro anterior.
var aberto: ?Tipo = null;
/// O jeito escolhido na janela da autenticação.
var mfa_tipo: seg.TipoMfa = .totp;
/// Refazer os códigos de backup: o segundo clique confirma.
var confirmar_refazer = false;

fn buf0(b: []const u8) []const u8 {
    return std.mem.sliceTo(b, 0);
}

fn limpar() void {
    std.crypto.secureZero(u8, &senha_buf);
    std.crypto.secureZero(u8, &nova_buf);
    std.crypto.secureZero(u8, &confirma_buf);
    std.crypto.secureZero(u8, &codigo_buf);
    std.crypto.secureZero(u8, &texto_buf);
    std.crypto.secureZero(u8, &segredo);
    segredo_ok = false;
    // O QR leva o segredo: zera também.
    std.crypto.secureZero(u8, std.mem.asBytes(&qr_code));
    qr_ok = false;
    confirmar_refazer = false;
}

/// Abre uma janela, do zero.
pub fn abrir(ctx: *d.Ctx, kind: Tipo) void {
    limpar();
    const s = &ctx.st.seguranca;
    s.limparErro(opDe(kind));
    switch (kind) {
        .nome => if (ctx.store.me_username) |u| copiar(&texto_buf, u),
        .email => {
            s.email_codigo_enviado = false;
            s.setEmailToken(null);
        },
        .codigos => s.esquecerCodigos(),
        .totp_ativar => {
            s.esquecerCodigos();
            novoSegredo(ctx);
        },
        else => {},
    }
    ctx.st.popup = .{ .seguranca = .{ .kind = kind } };
    aberto = kind;
}

fn copiar(dst: []u8, s: []const u8) void {
    @memset(dst, 0);
    const n = d.utf8Prefix(s, dst.len - 1).len;
    @memcpy(dst[0..n], s[0..n]);
}

/// Sorteia o segredo (20 bytes do OpenSSL) e monta o QR do `otpauth://`.
fn novoSegredo(ctx: *d.Ctx) void {
    if (comptime sys.web) return;
    var raw: [seg.bytes_segredo]u8 = undefined;
    defer std.crypto.secureZero(u8, &raw);
    if (RAND_bytes(&raw, raw.len) != 1) return;
    segredo = seg.segredoBase32(&raw);
    segredo_ok = true;
    var ub: [400]u8 = undefined;
    defer std.crypto.secureZero(u8, &ub);
    const uri = seg.otpauthUri(&ub, ctx.store.me_username orelse "conta", &segredo) orelse return;
    qr.encode(uri, .medium, null, &qr_code) catch return;
    qr_ok = true;
}

/// O pedido de cada janela (para o motivo do Discord aparecer nela).
fn opDe(kind: Tipo) seg.Op {
    return switch (kind) {
        .mfa => .mfa,
        .nome => .nome,
        .email => .email,
        .senha => .senha,
        .totp_ativar => .totp_ativar,
        .totp_desativar => .totp_desativar,
        .codigos => .codigos_ver,
        .sms_ligar => .sms_ligar,
        .sms_desligar => .sms_desligar,
        .desativar => .desativar,
        .excluir => .excluir,
        .dados => .dados_pedir,
    };
}

/// A cada quadro (ui/popup.zig): a janela que fechou leva os segredos dela, e a
/// autenticação sem janela é cancelada (o pedido que esperava fica sabendo).
pub fn vigiar(ctx: *d.Ctx) void {
    const st = ctx.st;
    const atual: ?Tipo = if (st.popup == .seguranca) st.popup.seguranca.kind else null;
    if (atual == aberto) return;
    const antes = aberto;
    aberto = atual;
    limpar();
    const s = &st.seguranca;
    if (antes) |k| switch (k) {
        .mfa => if (s.mfa_id != 0 and !s.indo.contains(.mfa)) {
            ctx.act(.{ .seguranca = .{ .mfa = .{ .id = s.mfa_id, .tipo = .totp, .dado = null } } });
        },
        .codigos, .totp_ativar => if (atual != .codigos) s.esquecerCodigos(),
        else => {},
    };
    // Abriu por outro caminho (a autenticação, os códigos que chegaram): começa do zero.
    if (atual) |k| switch (k) {
        .mfa => mfa_tipo = s.mfa_metodos.primeiro() orelse .totp,
        .totp_ativar => novoSegredo(ctx),
        .nome => if (ctx.store.me_username) |u| copiar(&texto_buf, u),
        else => {},
    };
}

pub fn draw(ctx: *d.Ctx, kind: Tipo) void {
    if (ctx.store.demo) return popup.close(ctx);
    switch (kind) {
        .mfa => mfa(ctx),
        .nome => nome(ctx),
        .email => email(ctx),
        .senha => senha(ctx),
        .totp_ativar => totpAtivar(ctx),
        .totp_desativar => totpDesativar(ctx),
        .codigos => codigos(ctx),
        .sms_ligar, .sms_desligar => sms(ctx, kind == .sms_ligar),
        .desativar, .excluir => remover(ctx, kind == .excluir),
        .dados => dados(ctx),
    }
}

// --- Peças de desenho --------------------------------------------------------------------

const Janela = struct {
    r: d.Rect,
    dl: *c.ImDrawList,
    /// Onde o corpo começa e acaba (o pé com os botões fica embaixo).
    y: f32,
    x: f32,
    w: f32,
    fim: f32,
};

/// A janela com o título e a frase de baixo; o corpo vai numa região que rola quando
/// não cabe (janela pequena, interface grande, frases longas de outro idioma).
fn janela(ctx: *d.Ctx, id: [*:0]const u8, wd: f32, h: f32, titulo: []const u8, sub: []const u8, perigo: bool) Janela {
    const r = forum.dialogRect(ctx, wd, h);
    const dl = popup.beginWindow(id, r);
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "seg-dlg", .{});
    const fam = ctx.ui;
    _ = d.textClipped(dl, fam.get(.bold), 18, r.x + 20, r.y + 18, if (perigo) ctx.col(.danger) else ctx.col(.text), titulo, r.w - 40);
    var y = r.y + 50;
    if (sub.len > 0) y += inbox.wrapText(dl, fam.get(.regular), 13.5, r.x + 20, y, r.w - 40, sub, 5, ctx.col(.muted)) + 10;
    return .{ .r = r, .dl = dl, .y = y, .x = r.x + 20, .w = r.w - 40, .fim = r.bottom() - 62 };
}

/// O corpo rolável: começa a região e devolve onde desenhar.
fn corpo(ctx: *d.Ctx, j: *Janela, id: [*:0]const u8) void {
    j.dl = d.beginRegion(ctx, id, .{ .x = j.r.x + 1, .y = j.y, .w = j.r.w - 2, .h = @max(j.fim - j.y, 40) }, 0);
    ctx.dl = j.dl;
    j.y = c.ImGui_GetCursorScreenPos().y;
}

fn fimCorpo(ctx: *d.Ctx, j: *Janela) void {
    d.endRegion(ctx, j.y + 4, j.x);
    j.dl = c.ImGui_GetWindowDrawList();
    ctx.dl = j.dl;
}

fn texto(ctx: *d.Ctx, j: *Janela, t: []const u8, cor: d.Rgba) void {
    j.y += inbox.wrapText(j.dl, ctx.ui.get(.regular), 13.5, j.x, j.y, j.w, t, 8, cor) + 8;
}

fn rotulo(ctx: *d.Ctx, j: *Janela, t: []const u8) void {
    var up: [128]u8 = undefined;
    _ = d.textClipped(j.dl, ctx.ui.get(.bold), 12, j.x, j.y, ctx.col(.muted), d.upper(&up, t), j.w);
    j.y += 20;
}

/// Uma caixa de texto com o rótulo em cima. `segredo_campo`: mostra bolinhas. Devolve
/// true quando a pessoa aperta Enter.
fn campo(ctx: *d.Ctx, j: *Janela, label: []const u8, id: [*:0]const u8, hint: [:0]const u8, buf: []u8, segredo_campo: bool, foco: bool) bool {
    rotulo(ctx, j, label);
    const r: d.Rect = .{ .x = j.x, .y = j.y, .w = @min(j.w, 420), .h = 34 };
    qa.mark(r, "seg-campo", .{});
    if (foco and popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const flags = c.ImGuiInputTextFlags_EnterReturnsTrue | (if (segredo_campo) c.ImGuiInputTextFlags_Password else 0);
    const enter = forum.textInput(ctx, j.dl, r, id, hint.ptr, buf, flags);
    j.y += 46;
    return enter;
}

/// O "não" do Discord para o pedido desta janela.
fn erro(ctx: *d.Ctx, j: *Janela, op: seg.Op) void {
    const s = &ctx.st.seguranca;
    const why = s.erroDe(op) orelse return;
    var b: [300]u8 = undefined;
    const t = if (why.len > 0) i18n.fmt(&b, "O Discord recusou: {s}", "Discord refused: {s}", .{why}) else i18n.tr("O Discord recusou.", "Discord refused.");
    j.y += inbox.wrapText(j.dl, ctx.ui.get(.medium), 13, j.x, j.y, j.w, t, 5, ctx.col(.danger)) + 8;
}

/// Uma regra com ✓ ou ✗.
fn regra(ctx: *d.Ctx, j: *Janela, ok: bool, t: []const u8) void {
    const cor = if (ok) ctx.col(.online) else ctx.col(.faint);
    d.text(j.dl, ctx.ui.get(.bold), 13, j.x, j.y, cor, if (ok) "✓" else "•");
    j.y += inbox.wrapText(j.dl, ctx.ui.get(.regular), 13, j.x + 18, j.y, j.w - 18, t, 3, if (ok) ctx.col(.text) else ctx.col(.muted)) + 4;
}

/// Cancelar e o botão principal no pé. 1 = principal, 2 = cancelar.
fn rodape(ctx: *d.Ctx, j: *const Janela, principal: []const u8, tipo: servidor_ui.Botao, on: bool) u8 {
    const r = j.r;
    const fam = ctx.ui;
    var cancelar = i18n.tr("Cancelar", "Cancel");
    if (principal.len == 0) cancelar = i18n.tr("Fechar", "Close");
    var x = r.right() - 20;
    if (principal.len > 0) {
        const bw = @max(d.width(fam.get(.semibold), 14, principal) + 32, 96);
        const br: d.Rect = .{ .x = x - bw, .y = r.bottom() - 50, .w = bw, .h = 34 };
        qa.mark(br, "seg-dlg-ok", .{});
        if (servidor_ui.botaoEm(ctx, j.dl, 0x5EC01, br, principal, tipo, on)) return 1;
        x = br.x - 10;
    }
    const cw = inbox.buttonWidth(ctx, cancelar);
    const cr: d.Rect = .{ .x = x - cw, .y = r.bottom() - 47, .w = cw, .h = 28 };
    qa.mark(cr, "seg-dlg-cancelar", .{});
    if (inbox.button(ctx, j.dl, 0x5EC02, cr, cancelar, false)) return 2;
    return 0;
}

/// Um botão no meio do corpo (mandar o código, copiar…). Anda a linha.
fn botao(ctx: *d.Ctx, j: *Janela, id: usize, label: []const u8, tipo: servidor_ui.Botao, on: bool) bool {
    const bw = d.width(ctx.ui.get(.semibold), 14, label) + 32;
    const br: d.Rect = .{ .x = j.x, .y = j.y, .w = @min(bw, j.w), .h = 32 };
    const hit = servidor_ui.botaoEm(ctx, j.dl, id, br, label, tipo, on);
    j.y += 42;
    return hit;
}

fn segredoDe(buf: []const u8) ?seg.Segredo {
    const t = buf0(buf);
    if (t.len == 0) return null;
    return seg.Segredo.dupe(ca, t) catch null;
}

fn indo(ctx: *d.Ctx, op: seg.Op) bool {
    return ctx.st.seguranca.indo.contains(op);
}

// --- A autenticação --------------------------------------------------------------------

fn oQue(op: seg.Op) []const u8 {
    return switch (op) {
        .senha => i18n.tr("O Discord pede a autenticação para trocar a senha.", "Discord asks for authentication to change the password."),
        .nome => i18n.tr("O Discord pede a autenticação para trocar o nome de usuário.", "Discord asks for authentication to change the username."),
        .email, .email_codigo, .email_verificar => i18n.tr("O Discord pede a autenticação para trocar o e-mail.", "Discord asks for authentication to change the email."),
        .totp_ativar, .totp_desativar, .sms_ligar, .sms_desligar => i18n.tr("O Discord pede a autenticação para mudar a autenticação em duas etapas.", "Discord asks for authentication to change two-factor authentication."),
        .codigos_pedir, .codigos_ver => i18n.tr("O Discord pede a autenticação para mostrar os códigos de backup.", "Discord asks for authentication to show the backup codes."),
        .sair_sessoes => i18n.tr("O Discord pede a autenticação para desconectar um aparelho.", "Discord asks for authentication to log out a device."),
        .desautorizar => i18n.tr("O Discord pede a autenticação para desautorizar o app.", "Discord asks for authentication to deauthorize the app."),
        .desativar, .excluir => i18n.tr("O Discord pede a autenticação para remover a conta.", "Discord asks for authentication to remove the account."),
        .moderacao => i18n.tr("Este servidor exige a autenticação em duas etapas para moderar.", "This server requires two-factor authentication for moderation."),
        .servidor => i18n.tr("O Discord pede a autenticação para mudar esta configuração do servidor.", "Discord asks for authentication to change this server setting."),
        else => i18n.tr("O Discord pede a autenticação para este pedido.", "Discord asks for authentication for this request."),
    };
}

fn nomeMetodo(t: seg.TipoMfa) []const u8 {
    return switch (t) {
        .totp => i18n.tr("App autenticador", "Authenticator app"),
        .sms => i18n.tr("SMS", "SMS"),
        .backup => i18n.tr("Código de backup", "Backup code"),
        .password => i18n.tr("Senha", "Password"),
        .webauthn => i18n.tr("Chave de segurança", "Security key"),
    };
}

fn mfa(ctx: *d.Ctx) void {
    const s = &ctx.st.seguranca;
    if (s.mfa_id == 0) return popup.close(ctx);
    var j = janela(ctx, "##seg-mfa", 470, 400, i18n.tr("Confirme que é você", "Confirm it's you"), oQue(s.mfa_op), false);
    defer c.ImGui_End();
    const met = s.mfa_metodos;
    const enviando = s.indo.contains(.mfa);
    if (!met.usavel()) {
        corpo(ctx, &j, "##seg-mfa-corpo");
        texto(ctx, &j, i18n.tr("Para isto, o Discord só aceita uma chave de segurança (WebAuthn), que este app não usa. Faça pelo app oficial ou pelo site, ou ative outro jeito de confirmar na conta.", "For this, Discord only accepts a security key (WebAuthn), which this app doesn't use. Do it in the official app or website, or turn on another way to confirm on the account."), ctx.col(.text));
        fimCorpo(ctx, &j);
        if (rodape(ctx, &j, "", .primario, false) == 2) return popup.close(ctx);
        return;
    }
    if (!met.tem(mfa_tipo)) mfa_tipo = met.primeiro() orelse .totp;
    corpo(ctx, &j, "##seg-mfa-corpo");
    // Os jeitos aceitos, lado a lado (a chave de segurança fica de fora).
    {
        var x = j.x;
        const fam = ctx.ui;
        for ([_]seg.TipoMfa{ .totp, .sms, .backup, .password }, 0..) |t, i| {
            if (!met.tem(t)) continue;
            const lbl = nomeMetodo(t);
            const bw = d.width(fam.get(.semibold), 13, lbl) + 24;
            if (x + bw > j.x + j.w and x > j.x) {
                x = j.x;
                j.y += 36;
            }
            const br: d.Rect = .{ .x = x, .y = j.y, .w = bw, .h = 28 };
            const hb = d.hit(ctx, 0x5EC10 + i, br);
            qa.mark(br, "seg-mfa-tipo:{s}", .{@tagName(t)});
            const sel = mfa_tipo == t;
            d.rect(j.dl, br, if (sel) ctx.col(.accent) else if (hb.hovered) ctx.col(.hover) else ctx.col(.elevated), br.h / 2);
            d.text(j.dl, fam.get(.semibold), 13, br.x + 12, d.centerY(br, 13), if (sel) ctx.col(.accent_text) else ctx.col(.text), lbl);
            if (hb.clicked and !sel) {
                mfa_tipo = t;
                std.crypto.secureZero(u8, &codigo_buf);
                std.crypto.secureZero(u8, &senha_buf);
                s.mfa_erro = .{};
            }
            x += bw + 8;
        }
        j.y += 40;
    }
    if (met.webauthn) texto(ctx, &j, i18n.tr("Chave de segurança: não dá para usar aqui. Escolha outro jeito acima.", "Security key: not supported here. Pick another method above."), ctx.col(.faint));
    var enter = false;
    switch (mfa_tipo) {
        .totp => enter = campo(ctx, &j, i18n.tr("Código do app autenticador", "Authenticator app code"), "##seg-mfa-totp", "123456", &codigo_buf, false, true),
        .backup => enter = campo(ctx, &j, i18n.tr("Código de backup", "Backup code"), "##seg-mfa-backup", "abcd-1234", &codigo_buf, false, true),
        .password => enter = campo(ctx, &j, i18n.tr("Sua senha do Discord", "Your Discord password"), "##seg-mfa-senha", i18n.trZ("senha", "password"), &senha_buf, true, true),
        .sms => {
            const para = s.mfa_sms_para.slice();
            if (para.len > 0) {
                var b: [120]u8 = undefined;
                texto(ctx, &j, i18n.fmt(&b, "Código mandado por SMS para {s}.", "Code sent by SMS to {s}.", .{para}), ctx.col(.muted));
            }
            if (botao(ctx, &j, 0x5EC03, if (para.len > 0) i18n.tr("Mandar de novo", "Send again") else i18n.tr("Mandar o código por SMS", "Send the code by SMS"), .suave, !enviando))
                ctx.act(.{ .seguranca = .{ .mfa_sms = s.mfa_id } });
            enter = campo(ctx, &j, i18n.tr("Código do SMS", "SMS code"), "##seg-mfa-sms", "123456", &codigo_buf, false, para.len > 0);
        },
        .webauthn => {},
    }
    if (s.mfa_erro.len > 0) {
        var b: [300]u8 = undefined;
        texto(ctx, &j, i18n.fmt(&b, "O Discord recusou: {s}", "Discord refused: {s}", .{s.mfa_erro.slice()}), ctx.col(.danger));
    }
    fimCorpo(ctx, &j);
    var nb: [300]u8 = undefined;
    const fonte: []const u8 = if (mfa_tipo == .password) &senha_buf else &codigo_buf;
    const normal = seg.normalizarCodigo(&nb, mfa_tipo, buf0(fonte));
    defer std.crypto.secureZero(u8, &nb);
    const ok = normal != null and !enviando;
    const res = rodape(ctx, &j, if (enviando) i18n.tr("Confirmando…", "Confirming…") else i18n.tr("Confirmar", "Confirm"), .primario, ok);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or enter) and ok) {
        const dado = seg.Segredo.dupe(ca, normal.?) catch return;
        std.crypto.secureZero(u8, &codigo_buf);
        std.crypto.secureZero(u8, &senha_buf);
        ctx.act(.{ .seguranca = .{ .mfa = .{ .id = s.mfa_id, .tipo = mfa_tipo, .dado = dado } } });
    }
}

// --- Nome de usuário, e-mail e senha ------------------------------------------------------

fn nome(ctx: *d.Ctx) void {
    var j = janela(ctx, "##seg-nome", 470, 420, i18n.tr("Trocar o nome de usuário", "Change your username"), i18n.tr("O nome único da conta (o @). Quem tem você como amigo continua tendo.", "The account's unique name (the @). Your friends keep you."), false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-nome-corpo");
    var e1 = campo(ctx, &j, i18n.tr("Nome de usuário novo", "New username"), "##seg-nome-novo", i18n.trZ("nome.novo", "new.name"), &texto_buf, false, true);
    const n = buf0(&texto_buf);
    const prob = seg.problemaNome(n);
    regra(ctx, &j, n.len > 0 and prob != .curto and prob != .longo, i18n.tr("De 2 a 32 caracteres", "2 to 32 characters"));
    regra(ctx, &j, n.len > 0 and prob != .caractere and prob != .pontos, i18n.tr("Só letras, números, \"_\" e \".\" (sem dois pontos seguidos); maiúsculas viram minúsculas", "Only letters, numbers, \"_\" and \".\" (no two dots in a row); capitals become lowercase"));
    j.y += 6;
    e1 = campo(ctx, &j, i18n.tr("Senha atual", "Current password"), "##seg-nome-senha", i18n.trZ("senha", "password"), &senha_buf, true, false) or e1;
    erro(ctx, &j, .nome);
    fimCorpo(ctx, &j);
    const atual = ctx.store.me_username orelse "";
    const ok = prob == null and buf0(&senha_buf).len > 0 and !std.ascii.eqlIgnoreCase(std.mem.trim(u8, n, " "), atual) and !indo(ctx, .nome);
    const res = rodape(ctx, &j, if (indo(ctx, .nome)) i18n.tr("Salvando…", "Saving…") else i18n.tr("Trocar", "Change"), .primario, ok);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or e1) and ok) {
        const sn = segredoDe(&senha_buf) orelse return;
        std.crypto.secureZero(u8, &senha_buf);
        ctx.act(.{ .seguranca = .{ .nome = .{ .nome = .init(std.mem.trim(u8, n, " ")), .senha = sn } } });
    }
}

fn email(ctx: *d.Ctx) void {
    const s = &ctx.st.seguranca;
    var mb: [128]u8 = undefined;
    const atual = if (ctx.store.me_email) |e| seg.mascararEmail(&mb, e) else "—";
    var sb: [300]u8 = undefined;
    const sub = i18n.fmt(&sb, "O e-mail de agora: {s}.", "Current email: {s}.", .{atual});
    var j = janela(ctx, "##seg-email", 480, 470, i18n.tr("Trocar o e-mail", "Change your email"), sub, false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-email-corpo");
    // E-mail verificado: primeiro um código no e-mail de agora, que vira o `email_token`.
    const precisa_codigo = s.verificado and s.email_token == null;
    if (precisa_codigo) {
        texto(ctx, &j, i18n.tr("Primeiro, o Discord manda um código para o e-mail de agora, para conferir que ele é seu.", "First, Discord sends a code to your current email, to check it's yours."), ctx.col(.text));
        const indo_codigo = indo(ctx, .email_codigo);
        if (botao(ctx, &j, 0x5EC04, if (indo_codigo) i18n.tr("Mandando…", "Sending…") else if (s.email_codigo_enviado) i18n.tr("Mandar de novo", "Send again") else i18n.tr("Mandar o código", "Send the code"), if (s.email_codigo_enviado) .suave else .primario, !indo_codigo))
            ctx.act(.{ .seguranca = .email_codigo });
        erro(ctx, &j, .email_codigo);
        var enter = false;
        if (s.email_codigo_enviado) {
            texto(ctx, &j, i18n.tr("O código chegou no e-mail de agora (veja também o spam).", "The code went to your current email (check spam too)."), ctx.col(.muted));
            enter = campo(ctx, &j, i18n.tr("Código do e-mail", "Email code"), "##seg-email-codigo", i18n.trZ("código", "code"), &codigo_buf, false, true);
        }
        erro(ctx, &j, .email_verificar);
        fimCorpo(ctx, &j);
        const cod = std.mem.trim(u8, buf0(&codigo_buf), " ");
        const ok = s.email_codigo_enviado and cod.len > 0 and !indo(ctx, .email_verificar);
        const res = rodape(ctx, &j, if (indo(ctx, .email_verificar)) i18n.tr("Conferindo…", "Checking…") else i18n.tr("Conferir o código", "Check the code"), .primario, ok);
        if (res == 2) return popup.close(ctx);
        if ((res == 1 or enter) and ok) {
            const code = seg.Segredo.dupe(ca, cod) catch return;
            std.crypto.secureZero(u8, &codigo_buf);
            ctx.act(.{ .seguranca = .{ .email_verificar = code } });
        }
        return;
    }
    if (!s.verificado) {
        texto(ctx, &j, i18n.tr("O e-mail de agora ainda não foi verificado: o Discord troca sem o código.", "Your current email isn't verified yet: Discord changes it without the code."), ctx.col(.muted));
        if (botao(ctx, &j, 0x5EC05, i18n.tr("Mandar o e-mail de verificação de novo", "Resend the verification email"), .suave, !indo(ctx, .verificar_reenviar)))
            ctx.act(.{ .seguranca = .verificar_reenviar });
    }
    var enter = campo(ctx, &j, i18n.tr("E-mail novo", "New email"), "##seg-email-novo", i18n.trZ("voce@exemplo.com", "you@example.com"), &texto_buf, false, true);
    enter = campo(ctx, &j, i18n.tr("Senha atual", "Current password"), "##seg-email-senha", i18n.trZ("senha", "password"), &senha_buf, true, false) or enter;
    texto(ctx, &j, i18n.tr("Depois, o Discord manda um link para confirmar o e-mail novo.", "Then Discord sends a link to confirm the new email."), ctx.col(.faint));
    erro(ctx, &j, .email);
    fimCorpo(ctx, &j);
    const novo = buf0(&texto_buf);
    const ok = seg.emailOk(novo) and buf0(&senha_buf).len > 0 and !indo(ctx, .email);
    const res = rodape(ctx, &j, if (indo(ctx, .email)) i18n.tr("Salvando…", "Saving…") else i18n.tr("Trocar", "Change"), .primario, ok);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or enter) and ok) {
        const sn = segredoDe(&senha_buf) orelse return;
        const tk = seg.Segredo.dupe(ca, if (s.email_token) |t| t.slice() else "") catch {
            sn.free(ca);
            return;
        };
        std.crypto.secureZero(u8, &senha_buf);
        ctx.act(.{ .seguranca = .{ .email = .{ .email = .init(std.mem.trim(u8, novo, " ")), .email_token = tk, .senha = sn } } });
    }
}

fn senha(ctx: *d.Ctx) void {
    var j = janela(ctx, "##seg-senha", 470, 520, i18n.tr("Trocar a senha", "Change your password"), i18n.tr("Os outros aparelhos saem da conta; este app passa a usar a sessão nova na hora.", "Your other devices get logged out; this app switches to the new session right away."), false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-senha-corpo");
    var enter = campo(ctx, &j, i18n.tr("Senha atual", "Current password"), "##seg-senha-atual", i18n.trZ("senha atual", "current password"), &senha_buf, true, true);
    enter = campo(ctx, &j, i18n.tr("Senha nova", "New password"), "##seg-senha-nova", i18n.trZ("senha nova", "new password"), &nova_buf, true, false) or enter;
    enter = campo(ctx, &j, i18n.tr("Confirme a senha nova", "Confirm the new password"), "##seg-senha-confirma", i18n.trZ("senha nova de novo", "new password again"), &confirma_buf, true, false) or enter;
    const rg = seg.regrasSenha(buf0(&senha_buf), buf0(&nova_buf), buf0(&confirma_buf));
    regra(ctx, &j, rg.tamanho, i18n.tr("De 8 a 72 caracteres", "8 to 72 characters"));
    regra(ctx, &j, rg.confere, i18n.tr("As duas senhas novas são iguais", "Both new passwords match"));
    regra(ctx, &j, rg.diferente, i18n.tr("Diferente da senha atual", "Different from the current password"));
    texto(ctx, &j, i18n.tr("O Discord também recusa senhas fracas ou comuns demais: o motivo dele aparece aqui.", "Discord also refuses weak or very common passwords: its reason shows here."), ctx.col(.faint));
    erro(ctx, &j, .senha);
    fimCorpo(ctx, &j);
    const ok = rg.ok() and buf0(&senha_buf).len > 0 and !indo(ctx, .senha);
    const res = rodape(ctx, &j, if (indo(ctx, .senha)) i18n.tr("Salvando…", "Saving…") else i18n.tr("Trocar a senha", "Change password"), .primario, ok);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or enter) and ok) {
        const a = segredoDe(&senha_buf) orelse return;
        const n = segredoDe(&nova_buf) orelse {
            a.free(ca);
            return;
        };
        std.crypto.secureZero(u8, &senha_buf);
        std.crypto.secureZero(u8, &nova_buf);
        std.crypto.secureZero(u8, &confirma_buf);
        ctx.act(.{ .seguranca = .{ .senha = .{ .atual = a, .nova = n } } });
    }
}

// --- Autenticação em duas etapas ------------------------------------------------------------

/// O QR escuro no fundo branco, com a margem de 4 módulos, cada módulo com um número
/// inteiro de pixels (nítido em qualquer escala). Devolve a altura.
fn desenharQr(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, lado: f32) f32 {
    const q = &qr_code;
    const quiet = 4;
    const n: f32 = @floatFromInt(@as(u32, q.size) + 2 * quiet);
    const fbs = @max(ctx.io.*.DisplayFramebufferScale.x, 0.5);
    const m = @max(1, @floor(lado * fbs / n)) / fbs;
    const total = m * n;
    const ox = @round(x * fbs) / fbs;
    const oy = @round(y * fbs) / fbs;
    const box: d.Rect = .{ .x = ox, .y = oy, .w = total, .h = total };
    d.rect(dl, box, d.Rgba.white, 8);
    qa.mark(box, "seg-totp-qr", .{});
    for (0..q.size) |row| {
        var col: usize = 0;
        while (col < q.size) {
            if (!q.get(col, row)) {
                col += 1;
                continue;
            }
            const start = col;
            while (col < q.size and q.get(col, row)) col += 1;
            const fx = ox + @as(f32, @floatFromInt(start + quiet)) * m;
            const fy = oy + @as(f32, @floatFromInt(row + quiet)) * m;
            d.rect(dl, .{ .x = fx, .y = fy, .w = @as(f32, @floatFromInt(col - start)) * m, .h = m }, d.Rgba.black, 0);
        }
    }
    return total;
}

/// Põe na área de transferência sem passar pelo barramento (que o Inspetor mostra).
fn copiarSegredo(ctx: *d.Ctx, t: []const u8) void {
    var b: [600]u8 = undefined;
    defer std.crypto.secureZero(u8, &b);
    const z = std.fmt.bufPrintSentinel(&b, "{s}", .{t}, 0) catch return;
    _ = c.SDL_SetClipboardText(z.ptr);
    ctx.st.showToast(ctx.now_ms, false, "copiado ✓", "copied ✓", .{});
}

fn totpAtivar(ctx: *d.Ctx) void {
    const s = &ctx.st.seguranca;
    // Ligada: os códigos de backup aparecem (a resposta trouxe).
    if (s.codigos.len > 0) return mostrarCodigos(ctx, i18n.tr("Autenticação em duas etapas ativada", "Two-factor authentication is on"));
    var j = janela(ctx, "##seg-totp", 520, 640, i18n.tr("Ativar o app autenticador", "Enable the authenticator app"), i18n.tr("Depois disso, entrar e fazer coisas sensíveis na conta pede o código de 6 dígitos do app (Aegis, 2FAS, Google Authenticator, Authy…).", "After this, signing in and sensitive actions ask for the app's 6-digit code (Aegis, 2FAS, Google Authenticator, Authy…)."), false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-totp-corpo");
    if (!segredo_ok or !qr_ok) {
        texto(ctx, &j, i18n.tr("Não deu para gerar a chave aqui.", "Couldn't generate the key here."), ctx.col(.danger));
        fimCorpo(ctx, &j);
        if (rodape(ctx, &j, "", .primario, false) == 2) return popup.close(ctx);
        return;
    }
    texto(ctx, &j, i18n.tr("1. Escaneie o código com o app autenticador, ou digite a chave.", "1. Scan the code with your authenticator app, or type in the key."), ctx.col(.text));
    const lado: f32 = 168;
    const h = desenharQr(ctx, j.dl, j.x, j.y, lado);
    // A chave ao lado do QR (ou embaixo, numa janela estreita).
    var kx = j.x + h + 16;
    var ky = j.y + 8;
    if (kx + 150 > j.x + j.w) {
        kx = j.x;
        ky = j.y + h + 10;
    }
    var gb: [64]u8 = undefined;
    rotuloEm(ctx, j.dl, kx, ky, i18n.tr("Chave", "Key"));
    const grupos = seg.segredoAgrupado(&gb, &segredo);
    defer std.crypto.secureZero(u8, &gb);
    // Em duas linhas de 4 grupos.
    const meio = @min(grupos.len, 19);
    d.text(j.dl, ctx.mono.get(.regular), 14, kx, ky + 20, ctx.col(.text), grupos[0..meio]);
    if (grupos.len > meio) d.text(j.dl, ctx.mono.get(.regular), 14, kx, ky + 40, ctx.col(.text), std.mem.trimStart(u8, grupos[meio..], " "));
    const cl = i18n.tr("Copiar a chave", "Copy key");
    const cbr: d.Rect = .{ .x = kx, .y = ky + 66, .w = d.width(ctx.ui.get(.semibold), 14, cl) + 28, .h = 30 };
    if (servidor_ui.botaoEm(ctx, j.dl, 0x5EC06, cbr, cl, .suave, true)) copiarSegredo(ctx, &segredo);
    j.y = @max(j.y + h, cbr.bottom()) + 14;
    texto(ctx, &j, i18n.tr("2. Digite o código que o app mostra e a sua senha.", "2. Type the code the app shows and your password."), ctx.col(.text));
    var enter = campo(ctx, &j, i18n.tr("Código de 6 dígitos", "6-digit code"), "##seg-totp-codigo", "123456", &codigo_buf, false, true);
    enter = campo(ctx, &j, i18n.tr("Senha atual", "Current password"), "##seg-totp-senha", i18n.trZ("senha", "password"), &senha_buf, true, false) or enter;
    erro(ctx, &j, .totp_ativar);
    fimCorpo(ctx, &j);
    var nb: [16]u8 = undefined;
    defer std.crypto.secureZero(u8, &nb);
    const code = seg.normalizarCodigo(&nb, .totp, buf0(&codigo_buf));
    const ok = code != null and buf0(&senha_buf).len > 0 and !indo(ctx, .totp_ativar);
    const res = rodape(ctx, &j, if (indo(ctx, .totp_ativar)) i18n.tr("Ativando…", "Enabling…") else i18n.tr("Ativar", "Enable"), .primario, ok);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or enter) and ok) {
        const sg = seg.Segredo.dupe(ca, &segredo) catch return;
        const cd = seg.Segredo.dupe(ca, code.?) catch {
            sg.free(ca);
            return;
        };
        const sn = segredoDe(&senha_buf) orelse {
            sg.free(ca);
            cd.free(ca);
            return;
        };
        std.crypto.secureZero(u8, &codigo_buf);
        std.crypto.secureZero(u8, &senha_buf);
        ctx.act(.{ .seguranca = .{ .totp_ativar = .{ .segredo = sg, .codigo = cd, .senha = sn } } });
    }
}

fn rotuloEm(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, t: []const u8) void {
    var up: [64]u8 = undefined;
    d.text(dl, ctx.ui.get(.bold), 12, x, y, ctx.col(.muted), d.upper(&up, t));
}

fn totpDesativar(ctx: *d.Ctx) void {
    var j = janela(ctx, "##seg-totp-off", 470, 330, i18n.tr("Remover a autenticação em duas etapas", "Remove two-factor authentication"), i18n.tr("Sem ela, quem descobrir a sua senha entra na conta. O Discord pede o código uma última vez para confirmar.", "Without it, anyone who learns your password can get in. Discord asks for the code one last time to confirm."), true);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-totp-off-corpo");
    texto(ctx, &j, i18n.tr("Servidores que exigem a 2FA para moderar deixam de aceitar as suas ações de moderação.", "Servers that require 2FA for moderation stop accepting your moderation actions."), ctx.col(.muted));
    erro(ctx, &j, .totp_desativar);
    fimCorpo(ctx, &j);
    const ok = !indo(ctx, .totp_desativar);
    const res = rodape(ctx, &j, if (indo(ctx, .totp_desativar)) i18n.tr("Removendo…", "Removing…") else i18n.tr("Remover a 2FA", "Remove 2FA"), .perigo, ok);
    if (res == 2) return popup.close(ctx);
    if (res == 1 and ok) ctx.act(.{ .seguranca = .totp_desativar });
}

/// Os códigos de backup na tela, com copiar e salvar.
fn mostrarCodigos(ctx: *d.Ctx, titulo: []const u8) void {
    const s = &ctx.st.seguranca;
    var j = janela(ctx, "##seg-codigos-lista", 480, 520, titulo, i18n.tr("Guarde estes códigos num lugar seguro: cada um entra uma vez no lugar do código do app, se você perder o celular.", "Keep these codes somewhere safe: each one works once instead of the app's code, if you lose your phone."), false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-codigos-lista-corpo");
    const fam = ctx.mono;
    const colw = j.w / 2;
    for (s.codigos, 0..) |*cd, i| {
        const x = j.x + @as(f32, @floatFromInt(i % 2)) * colw;
        const y = j.y + @as(f32, @floatFromInt(i / 2)) * 26;
        var b: [16]u8 = undefined;
        defer std.crypto.secureZero(u8, &b);
        const t = std.fmt.bufPrint(&b, "{s}-{s}", .{ cd.buf[0..4], cd.buf[4..8] }) catch "";
        d.text(j.dl, fam.get(.regular), 15, x, y, if (cd.usado) ctx.col(.faint) else ctx.col(.text), t);
        if (cd.usado) d.line(j.dl, x, y + 9, x + d.width(fam.get(.regular), 15, t), y + 9, ctx.col(.faint), 1);
    }
    j.y += @as(f32, @floatFromInt((s.codigos.len + 1) / 2)) * 26 + 10;
    if (botao(ctx, &j, 0x5EC07, i18n.tr("Copiar todos", "Copy all"), .suave, true)) {
        var b: [400]u8 = undefined;
        defer std.crypto.secureZero(u8, &b);
        copiarSegredo(ctx, listaCodigos(&b, s.codigos));
    }
    if (comptime !sys.web) if (botao(ctx, &j, 0x5EC08, i18n.tr("Salvar em Downloads", "Save to Downloads"), .suave, true)) salvarCodigos(ctx);
    fimCorpo(ctx, &j);
    if (rodape(ctx, &j, i18n.tr("Pronto", "Done"), .primario, true) != 0) popup.close(ctx);
}

fn listaCodigos(buf: []u8, l: []const seg.Codigo) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (l) |cd| {
        if (cd.usado) continue;
        w.print("{s}-{s}\n", .{ cd.buf[0..4], cd.buf[4..8] }) catch break;
    }
    return w.buffered();
}

/// `discord-backup-codes-<nome>.txt` na Downloads, só o dono lê.
fn salvarCodigos(ctx: *d.Ctx) void {
    if (comptime sys.web) return;
    const pastas = @import("../platform/pastas.zig");
    const fsutil = @import("../platform/fsutil.zig");
    var db: [600]u8 = undefined;
    const dir = pastas.downloads(&db) orelse return ctx.st.showToast(ctx.now_ms, true, "não achei a pasta Downloads", "couldn't find the Downloads folder", .{});
    const quem = d.utf8Prefix(ctx.store.me_username orelse "conta", 40);
    var pb: [720]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}/discord-backup-codes-{s}.txt", .{ dir, std.mem.trim(u8, quem, "./\\") }, 0) catch return;
    var lb: [300]u8 = undefined;
    defer std.crypto.secureZero(u8, &lb);
    var b: [400]u8 = undefined;
    defer std.crypto.secureZero(u8, &b);
    var w: std.Io.Writer = .fixed(&b);
    w.print("Discord backup codes (@{s})\n\n{s}", .{ quem, listaCodigos(&lb, ctx.st.seguranca.codigos) }) catch return;
    if (!fsutil.writePrivate(path, w.buffered())) return ctx.st.showToast(ctx.now_ms, true, "não consegui salvar os códigos", "couldn't save the codes", .{});
    ctx.st.showToast(ctx.now_ms, false, "códigos salvos em {s}", "codes saved to {s}", .{path});
}

fn codigos(ctx: *d.Ctx) void {
    const s = &ctx.st.seguranca;
    if (s.codigos.len > 0) return mostrarCodigos(ctx, i18n.tr("Códigos de backup", "Backup codes"));
    var j = janela(ctx, "##seg-codigos", 480, 430, i18n.tr("Códigos de backup", "Backup codes"), i18n.tr("Para mostrar os códigos, o Discord confere a senha e manda uma chave para o seu e-mail.", "To show the codes, Discord checks your password and sends a key to your email."), false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-codigos-corpo");
    if (!s.codigos_desafio) {
        const enter = campo(ctx, &j, i18n.tr("Senha atual", "Current password"), "##seg-codigos-senha", i18n.trZ("senha", "password"), &senha_buf, true, true);
        erro(ctx, &j, .codigos_pedir);
        fimCorpo(ctx, &j);
        const ok = buf0(&senha_buf).len > 0 and !indo(ctx, .codigos_pedir);
        const res = rodape(ctx, &j, if (indo(ctx, .codigos_pedir)) i18n.tr("Mandando…", "Sending…") else i18n.tr("Mandar a chave", "Send the key"), .primario, ok);
        if (res == 2) return popup.close(ctx);
        if ((res == 1 or enter) and ok) {
            const sn = segredoDe(&senha_buf) orelse return;
            std.crypto.secureZero(u8, &senha_buf);
            ctx.act(.{ .seguranca = .{ .codigos_pedir = sn } });
        }
        return;
    }
    texto(ctx, &j, i18n.tr("A chave chegou no seu e-mail (veja também o spam). Ela vale uma vez, por 30 minutos.", "The key went to your email (check spam too). It works once, for 30 minutes."), ctx.col(.text));
    const enter = campo(ctx, &j, i18n.tr("Chave do e-mail", "Key from the email"), "##seg-codigos-chave", i18n.trZ("chave", "key"), &codigo_buf, false, true);
    const chave = std.mem.trim(u8, buf0(&codigo_buf), " ");
    const vai = indo(ctx, .codigos_ver);
    if (botao(ctx, &j, 0x5EC09, if (confirmar_refazer) i18n.tr("Clique de novo: os códigos de antes deixam de valer", "Click again: the old codes stop working") else i18n.tr("Gerar códigos novos", "Generate new codes"), .perigo, chave.len > 0 and !vai)) {
        if (!confirmar_refazer) confirmar_refazer = true else pedirCodigos(ctx, chave, true);
    }
    erro(ctx, &j, .codigos_ver);
    fimCorpo(ctx, &j);
    const res = rodape(ctx, &j, if (vai) i18n.tr("Conferindo…", "Checking…") else i18n.tr("Mostrar os códigos", "Show the codes"), .primario, chave.len > 0 and !vai);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or enter) and chave.len > 0 and !vai) pedirCodigos(ctx, chave, false);
}

fn pedirCodigos(ctx: *d.Ctx, chave: []const u8, refazer: bool) void {
    const k = seg.Segredo.dupe(ca, chave) catch return;
    std.crypto.secureZero(u8, &codigo_buf);
    confirmar_refazer = false;
    ctx.act(.{ .seguranca = .{ .codigos_ver = .{ .chave = k, .regenerar = refazer } } });
}

fn sms(ctx: *d.Ctx, ligar: bool) void {
    const s = &ctx.st.seguranca;
    var pb: [64]u8 = undefined;
    var sb: [300]u8 = undefined;
    const fone = seg.mascararTelefone(&pb, s.phone.slice());
    const sub = if (ligar)
        i18n.fmt(&sb, "O código também pode chegar por SMS no {s}, além do app autenticador.", "The code can also arrive by SMS at {s}, besides the authenticator app.", .{fone})
    else
        i18n.fmt(&sb, "O código deixa de ir por SMS para o {s}. O app autenticador continua.", "Codes stop going by SMS to {s}. The authenticator app stays.", .{fone});
    var j = janela(ctx, "##seg-sms", 470, 330, if (ligar) i18n.tr("Ativar o código por SMS", "Enable SMS codes") else i18n.tr("Remover o código por SMS", "Remove SMS codes"), sub, false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-sms-corpo");
    if (ligar) texto(ctx, &j, i18n.tr("O SMS é menos seguro que o app: um chip clonado recebe o código.", "SMS is less safe than the app: a cloned SIM gets the code."), ctx.col(.faint));
    const enter = campo(ctx, &j, i18n.tr("Senha atual", "Current password"), "##seg-sms-senha", i18n.trZ("senha", "password"), &senha_buf, true, true);
    const op: seg.Op = if (ligar) .sms_ligar else .sms_desligar;
    erro(ctx, &j, op);
    fimCorpo(ctx, &j);
    const ok = buf0(&senha_buf).len > 0 and !indo(ctx, op);
    const res = rodape(ctx, &j, if (ligar) i18n.tr("Ativar", "Enable") else i18n.tr("Remover", "Remove"), if (ligar) .primario else .perigo, ok);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or enter) and ok) {
        const sn = segredoDe(&senha_buf) orelse return;
        std.crypto.secureZero(u8, &senha_buf);
        ctx.act(.{ .seguranca = if (ligar) .{ .sms_ligar = sn } else .{ .sms_desligar = sn } });
    }
}

// --- Desativar e excluir a conta ------------------------------------------------------------

fn remover(ctx: *d.Ctx, excluir: bool) void {
    const titulo = if (excluir) i18n.tr("Excluir a conta", "Delete account") else i18n.tr("Desativar a conta", "Disable account");
    const sub = if (excluir)
        i18n.tr("A conta, as mensagens diretas e o perfil vão embora. O Discord guarda a conta por alguns dias antes de apagar de vez: entrar de novo nesse prazo cancela. Quem é dono de servidor precisa passar ou apagar o servidor antes.", "Your account, DMs and profile go away. Discord keeps the account for a few days before deleting it for good: signing in again within that time cancels it. Server owners must transfer or delete their servers first.")
    else
        i18n.tr("A conta some para os outros até você entrar de novo, e nada é apagado. Quem é dono de servidor precisa passar o servidor antes.", "Your account disappears for others until you sign in again, and nothing is deleted. Server owners must transfer their servers first.");
    var j = janela(ctx, "##seg-remover", 500, 520, titulo, sub, true);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-remover-corpo");
    texto(ctx, &j, i18n.tr("Este computador sai da conta logo depois, e o token guardado aqui é apagado.", "This computer is logged out right after, and the token saved here is deleted."), ctx.col(.muted));
    const quem = ctx.store.me_username orelse "";
    var lb: [160]u8 = undefined;
    var enter = campo(ctx, &j, i18n.fmt(&lb, "Para confirmar, digite {s}", "To confirm, type {s}", .{quem}), "##seg-remover-nome", i18n.trZ("nome de usuário", "username"), &texto_buf, false, true);
    enter = campo(ctx, &j, i18n.tr("Senha atual", "Current password"), "##seg-remover-senha", i18n.trZ("senha", "password"), &senha_buf, true, false) or enter;
    const op: seg.Op = if (excluir) .excluir else .desativar;
    erro(ctx, &j, op);
    fimCorpo(ctx, &j);
    const digitado = std.mem.trim(u8, std.mem.trimStart(u8, std.mem.trim(u8, buf0(&texto_buf), " "), "@"), " ");
    const confere = quem.len > 0 and std.ascii.eqlIgnoreCase(digitado, quem);
    const ok = confere and buf0(&senha_buf).len > 0 and !indo(ctx, op);
    const res = rodape(ctx, &j, if (excluir) i18n.tr("Excluir a conta", "Delete account") else i18n.tr("Desativar a conta", "Disable account"), .perigo, ok);
    if (res == 2) return popup.close(ctx);
    if ((res == 1 or enter) and ok) {
        const sn = segredoDe(&senha_buf) orelse return;
        std.crypto.secureZero(u8, &senha_buf);
        ctx.act(.{ .seguranca = if (excluir) .{ .excluir = sn } else .{ .desativar = sn } });
    }
}

fn dados(ctx: *d.Ctx) void {
    const s = &ctx.st.seguranca;
    var j = janela(ctx, "##seg-dados", 480, 360, i18n.tr("Pedir todos os meus dados", "Request all of my data"), i18n.tr("O Discord junta as mensagens, os servidores, as compras e o resto da conta num arquivo e manda o link para o seu e-mail. Pode levar até 30 dias, e dá para pedir de novo depois de 30 dias.", "Discord gathers your messages, servers, purchases and the rest of the account into a file and emails you the link. It can take up to 30 days, and you can ask again after 30 days."), false);
    defer c.ImGui_End();
    corpo(ctx, &j, "##seg-dados-corpo");
    var b: [200]u8 = undefined;
    texto(ctx, &j, estadoDados(&b, s, ctx.now_ms), ctx.col(.muted));
    erro(ctx, &j, .dados_pedir);
    fimCorpo(ctx, &j);
    const ok = !indo(ctx, .dados_pedir);
    const res = rodape(ctx, &j, if (indo(ctx, .dados_pedir)) i18n.tr("Pedindo…", "Requesting…") else i18n.tr("Pedir os dados", "Request data"), .primario, ok);
    if (res == 2) return popup.close(ctx);
    if (res == 1 and ok) ctx.act(.{ .seguranca = .dados_pedir });
}

/// "Pedido em …, pronto em …" (ou nenhum pedido ainda).
pub fn estadoDados(buf: []u8, s: *const seg.State, now_ms: i64) []const u8 {
    const horario = @import("horario.zig");
    return switch (s.dados_carga) {
        .nada, .carregando => i18n.tr("Vendo se já houve um pedido…", "Checking for an earlier request…"),
        .falhou => i18n.tr("Não deu para ver o último pedido.", "Couldn't check the last request."),
        .ok => if (!s.dados.tem) i18n.tr("Você ainda não pediu os seus dados.", "You haven't requested your data yet.") else blk: {
            var rb: [64]u8 = undefined;
            const quando = horario.relative(&rb, @divTrunc(s.dados.criado_ms - now_ms, 1000));
            break :blk if (s.dados.pronto_ms != 0)
                i18n.fmt(buf, "Último pedido {s}: pronto, o link foi para o seu e-mail.", "Last request {s}: ready, the link went to your email.", .{quando})
            else
                i18n.fmt(buf, "Último pedido {s}: o Discord ainda está preparando.", "Last request {s}: Discord is still preparing it.", .{quando});
        },
    };
}
