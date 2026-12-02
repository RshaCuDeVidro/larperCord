//! Configurações → Minha conta: o que vem depois do perfil. Trocar o nome de usuário, o
//! e-mail e a senha; a autenticação em duas etapas (app autenticador, códigos de backup,
//! SMS); pedir os dados; desativar e excluir a conta. Cada botão abre a janela dele
//! (ui/seguranca_dialogos.zig); quem fala com o Discord é net/seguranca_net.zig.
//!
//! Só com uma conta de verdade: a demonstração não tem senha nem 2FA para mostrar.
const std = @import("std");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const seg = @import("../core/seguranca.zig");
const dialogos = @import("seguranca_dialogos.zig");

/// Botões lado a lado enquanto couberem na largura da página; o que não cabe desce.
fn juntos(p: anytype, label: []const u8) void {
    if (p.button_end == 0) return;
    const w = d.width(p.font(.semibold), 14, label) + 32;
    if (p.button_end + 8 + w <= p.x + p.w) p.sameLine();
}

/// Começa uma fileira de botões.
fn fileira(p: anytype) void {
    p.button_end = 0;
}

fn mole(p: anytype, label: []const u8) bool {
    juntos(p, label);
    return p.buttonSoft(label);
}

fn forte(p: anytype, label: []const u8, danger: bool) bool {
    juntos(p, label);
    return p.button(label, danger);
}

pub fn section(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.seguranca;
    p.heading(i18n.tr("Senha e autenticação", "Password and Authentication"));
    if (ctx.store.demo) {
        p.note(i18n.tr("Na demonstração não há conta no Discord: senha, e-mail, autenticação em duas etapas, aparelhos e conexões aparecem com uma conta de verdade.", "The demo has no Discord account: password, email, two-factor authentication, devices and connections show up with a real account."));
        return;
    }
    fileira(p);
    if (mole(p, i18n.tr("Trocar nome de usuário…", "Change Username…"))) dialogos.abrir(ctx, .nome);
    if (mole(p, i18n.tr("Trocar e-mail…", "Change Email…"))) dialogos.abrir(ctx, .email);
    if (mole(p, i18n.tr("Trocar senha…", "Change Password…"))) dialogos.abrir(ctx, .senha);
    if (s.lida and !s.verificado and ctx.store.me_email != null) {
        p.note(i18n.tr("O e-mail da conta ainda não foi verificado.", "The account's email isn't verified yet."));
        fileira(p);
        if (mole(p, if (s.indo.contains(.verificar_reenviar)) i18n.tr("Mandando…", "Sending…") else i18n.tr("Mandar o e-mail de verificação de novo", "Resend Verification Email")) and !s.indo.contains(.verificar_reenviar))
            ctx.act(.{ .seguranca = .verificar_reenviar });
    }

    p.heading(i18n.tr("Autenticação em duas etapas", "Two-Factor Authentication"));
    if (s.mfa) {
        p.note(i18n.tr("Ativada: entrar e as ações sensíveis pedem o código do app autenticador.", "Enabled: signing in and sensitive actions ask for your authenticator app's code."));
        fileira(p);
        if (mole(p, i18n.tr("Ver códigos de backup…", "View Backup Codes…"))) dialogos.abrir(ctx, .codigos);
        if (forte(p, i18n.tr("Remover a 2FA…", "Remove 2FA…"), true)) dialogos.abrir(ctx, .totp_desativar);
        // O SMS é um jeito a mais, só com um telefone na conta.
        p.heading(i18n.tr("Código por SMS", "SMS Backup"));
        if (s.phone.len == 0) {
            p.note(i18n.tr("Precisa de um telefone na conta. Pôr um telefone não dá por aqui: use o app oficial ou o site.", "Needs a phone number on the account. Adding a phone isn't available here: use the official app or website."));
        } else {
            var pb: [64]u8 = undefined;
            var nb: [200]u8 = undefined;
            const fone = seg.mascararTelefone(&pb, s.phone.slice());
            if (s.sms) {
                p.note(i18n.fmt(&nb, "Ativado: o código também pode chegar por SMS no {s}.", "Enabled: codes can also arrive by SMS at {s}.", .{fone}));
                fileira(p);
                if (forte(p, i18n.tr("Remover o SMS…", "Remove SMS…"), true)) dialogos.abrir(ctx, .sms_desligar);
            } else {
                p.note(i18n.fmt(&nb, "Desativado. O telefone da conta: {s}.", "Disabled. The account's phone: {s}.", .{fone}));
                fileira(p);
                if (mole(p, i18n.tr("Ativar o SMS…", "Enable SMS…"))) dialogos.abrir(ctx, .sms_ligar);
            }
        }
    } else {
        p.note(i18n.tr("Desativada. Com ela, quem descobrir a sua senha ainda precisa do seu celular para entrar.", "Disabled. With it on, someone who learns your password still needs your phone to get in."));
        fileira(p);
        if (forte(p, i18n.tr("Ativar o app autenticador…", "Enable Authenticator App…"), false)) dialogos.abrir(ctx, .totp_ativar);
    }

    p.heading(i18n.tr("Seus dados", "Your Data"));
    if (s.dados_carga == .nada) ctx.act(.{ .seguranca = .dados_ver });
    var db: [200]u8 = undefined;
    p.note(dialogos.estadoDados(&db, s, ctx.now_ms));
    fileira(p);
    if (mole(p, i18n.tr("Pedir todos os meus dados…", "Request All of My Data…"))) dialogos.abrir(ctx, .dados);

    p.heading(i18n.tr("Remoção da conta", "Account Removal"));
    p.note(i18n.tr("Desativar esconde a conta até você entrar de novo; excluir apaga a conta de vez depois de alguns dias.", "Disabling hides the account until you sign in again; deleting erases it for good after a few days."));
    fileira(p);
    if (forte(p, i18n.tr("Desativar a conta…", "Disable Account…"), true)) dialogos.abrir(ctx, .desativar);
    if (forte(p, i18n.tr("Excluir a conta…", "Delete Account…"), true)) dialogos.abrir(ctx, .excluir);
    p.y += 8;
}
