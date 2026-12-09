//! A segurança e a privacidade da conta, do lado do app (core/seguranca.zig): leva os
//! cliques para a rede (um pedido de cada tipo por vez), guarda o que volta e abre a
//! janela da autenticação quando o Discord pede. O token novo de uma troca de senha vai
//! para onde o de antes estava guardado (app_accounts.zig `tokenNovo`).
const std = @import("std");
const App = @import("app.zig").App;
const seg = @import("core/seguranca.zig");
const app_accounts = @import("app_accounts.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

const ca = std.heap.c_allocator;
const Dialogo = @import("ui/state.zig").SegurancaDialogo;

/// A janela de cada pedido (null = o pedido é de uma página, não de uma janela).
fn dialogoDe(op: seg.Op) ?Dialogo {
    return switch (op) {
        .senha => .senha,
        .nome => .nome,
        .email, .email_codigo, .email_verificar => .email,
        .totp_ativar => .totp_ativar,
        .totp_desativar => .totp_desativar,
        .codigos_pedir, .codigos_ver => .codigos,
        .sms_ligar => .sms_ligar,
        .sms_desligar => .sms_desligar,
        .desativar => .desativar,
        .excluir => .excluir,
        .dados_pedir => .dados,
        else => null,
    };
}

fn aberta(app: *App, k: Dialogo) bool {
    return app.st.popup == .seguranca and app.st.popup.seguranca.kind == k;
}

/// Abre (de novo) a janela de um passo que chegou depois da autenticação.
fn abrir(app: *App, k: Dialogo) void {
    if (!aberta(app, k)) app.st.popup = .{ .seguranca = .{ .kind = k } };
}

pub fn handle(app: *App, cmd: seg.Cmd) void {
    const st = &app.st;
    const s = &st.seguranca;
    // A demonstração não tem conta no Discord (as telas nem aparecem lá).
    if (app.store.demo or app.net != .real) {
        cmd.deinit(ca);
        return st.showToast(nowMs(), true, "isto só funciona com uma conta de verdade", "this only works with a real account", .{});
    }
    const op = cmd.op();
    switch (cmd) {
        .mfa => |m| {
            if (m.id != s.mfa_id) return cmd.deinit(ca);
            if (m.dado == null) s.fecharMfa() else {
                s.indo.insert(.mfa);
                s.mfa_erro = .{};
            }
        },
        .mfa_sms => |id| if (id != s.mfa_id) return cmd.deinit(ca),
        // A mudança aparece já; a resposta (ou o erro) traz o que vale.
        .privacidade => |m| aplicar(s, m),
        else => {
            if (s.indo.contains(op)) return cmd.deinit(ca);
            s.indo.insert(op);
            s.limparErro(op);
            switch (op) {
                .sessoes => s.sessoes_carga = .carregando,
                .apps => s.apps_carga = .carregando,
                .conexoes => s.conexoes_carga = .carregando,
                .dados_ver => s.dados_carga = .carregando,
                else => {},
            }
        },
    }
    app.cmd(.{ .seguranca = cmd });
}

/// A mudança na cópia da tela, antes de o Discord confirmar.
fn aplicar(s: *seg.State, m: seg.Mudanca) void {
    const p = &s.priv;
    switch (m) {
        .spam => |v| p.spam = v,
        .explicito_amigos => |v| p.explicito_amigos = v,
        .explicito_outros => |v| p.explicito_outros = v,
        .explicito_servidores => |v| p.explicito_servidores = v,
        .dms_servidores => |v| p.dms_servidores = v,
        .pedidos => |v| p.pedidos = v,
        .amizade => |v| p.amizade = v,
        .atividade => |v| p.atividade = v,
        .previas_tela => |v| p.previas_tela = v,
        .servidor_dms => |sd| {
            var l: std.ArrayList(@import("core/types.zig").Id) = .empty;
            for (p.restritos) |g| if (g != sd.guild) l.append(ca, g) catch return;
            if (!sd.permitir) l.append(ca, sd.guild) catch return;
            const novo = l.toOwnedSlice(ca) catch return;
            if (p.restritos.len > 0) ca.free(p.restritos);
            p.restritos = novo;
        },
    }
}

fn toastFeito(app: *App, op: seg.Op) void {
    const st = &app.st;
    const now = nowMs();
    switch (op) {
        .senha => st.showToast(now, false, "senha trocada: esta sessão já usa a nova", "password changed: this session already uses the new one", .{}),
        .nome => st.showToast(now, false, "nome de usuário trocado", "username changed", .{}),
        .email => st.showToast(now, false, "e-mail trocado: confirme pelo link que o Discord mandou para o novo endereço", "email changed: confirm it from the link Discord sent to the new address", .{}),
        .verificar_reenviar => st.showToast(now, false, "o Discord mandou o e-mail de verificação de novo", "Discord sent the verification email again", .{}),
        .totp_ativar => st.showToast(now, false, "autenticação em duas etapas ativada", "two-factor authentication enabled", .{}),
        .totp_desativar => st.showToast(now, false, "autenticação em duas etapas removida", "two-factor authentication removed", .{}),
        .sms_ligar => st.showToast(now, false, "código por SMS ativado", "SMS codes enabled", .{}),
        .sms_desligar => st.showToast(now, false, "código por SMS removido", "SMS codes removed", .{}),
        .sair_sessoes => st.showToast(now, false, "aparelho desconectado da conta", "device logged out of the account", .{}),
        .desautorizar => st.showToast(now, false, "app desautorizado", "app deauthorized", .{}),
        .conexao_remover => st.showToast(now, false, "conexão removida", "connection removed", .{}),
        .conexao_autorizar => st.showToast(now, false, "a página do serviço abriu no navegador: termine lá e depois atualize a lista", "the service's page opened in your browser: finish there, then refresh the list", .{}),
        .dados_pedir => st.showToast(now, false, "pedido feito: o Discord manda o link para o seu e-mail quando os dados estiverem prontos", "request sent: Discord emails you a link when your data is ready", .{}),
        .desativar => st.showToast(now, false, "conta desativada", "account disabled", .{}),
        .excluir => st.showToast(now, false, "conta marcada para exclusão", "account scheduled for deletion", .{}),
        else => {},
    }
}

pub fn onEvent(app: *App, e: seg.Event) void {
    const st = &app.st;
    const s = &st.seguranca;
    switch (e) {
        .info => |i| {
            defer if (i.phone) |x| ca.free(x);
            s.lida = true;
            if (i.mfa) |v| s.mfa = v;
            if (i.sms) |v| s.sms = v;
            if (i.tem_contato) {
                s.phone.set(i.phone orelse "");
                s.verificado = i.verificado;
            }
            // O e-mail e o nome novos (trocados aqui ou em outro aparelho) passam ao Store.
            if (i.email) |x| {
                if (app.store.me_email) |old| ca.free(old);
                app.store.me_email = x;
            }
            if (i.username) |x| {
                if (app.store.me_username) |old| ca.free(old);
                app.store.me_username = x;
            }
        },
        .sessao_atual => |h| s.sessao_atual = h,
        .privacidade => |p| s.setPrivacidade(p),
        .mfa => |m| {
            s.mfa_id = m.id;
            s.mfa_metodos = m.metodos;
            s.mfa_op = m.op;
            s.mfa_erro = .{};
            s.mfa_sms_para = .{};
            s.indo.remove(.mfa);
            st.popup = .{ .seguranca = .{ .kind = .mfa } };
        },
        .mfa_errado => |m| {
            defer if (m.why.len > 0) ca.free(m.why);
            if (m.id != s.mfa_id) return;
            s.indo.remove(.mfa);
            s.mfa_erro.set(if (m.why.len > 0) m.why else "?");
            // A janela já tinha fechado: o pedido que esperava é largado.
            if (!aberta(app, .mfa)) handle(app, .{ .mfa = .{ .id = m.id, .tipo = .totp, .dado = null } });
        },
        .mfa_sms => |m| if (m.id == s.mfa_id) {
            s.mfa_sms_para = m.para;
        },
        .feito => |f| {
            defer if (f.why.len > 0) ca.free(f.why);
            s.indo.remove(f.op);
            // O pedido que esperava a autenticação acabou: a janela dela fecha.
            if (s.mfa_id != 0 and (f.op == s.mfa_op or f.op == .mfa)) {
                s.fecharMfa();
                s.indo.remove(.mfa);
                if (st.popup == .seguranca and st.popup.seguranca.kind == .mfa) st.popup = .none;
            }
            if (!f.ok) {
                s.setErro(f.op, if (f.why.len > 0) f.why else "");
                // A janela do pedido fechou (a da autenticação ficou no lugar dela): o
                // motivo vai num aviso.
                if (dialogoDe(f.op)) |k| if (!aberta(app, k)) {
                    if (f.why.len > 0) st.showToast(nowMs(), true, "{s}", "{s}", .{f.why}) else st.showToast(nowMs(), true, "o Discord recusou", "Discord refused", .{});
                };
                switch (f.op) {
                    .sessoes => s.sessoes_carga = .falhou,
                    .apps => s.apps_carga = .falhou,
                    .conexoes => s.conexoes_carga = .falhou,
                    .dados_ver => s.dados_carga = .falhou,
                    // Fora de uma janela, o motivo vai num aviso.
                    .sair_sessoes, .desautorizar, .conexao_mudar, .conexao_remover, .conexao_autorizar, .privacidade, .verificar_reenviar => if (f.why.len > 0)
                        st.showToast(nowMs(), true, "{s}", "{s}", .{f.why})
                    else
                        st.showToast(nowMs(), true, "o Discord recusou", "Discord refused", .{}),
                    else => {},
                }
                return;
            }
            s.limparErro(f.op);
            toastFeito(app, f.op);
            switch (f.op) {
                .email_codigo => s.email_codigo_enviado = true,
                .email => {
                    s.email_codigo_enviado = false;
                    s.setEmailToken(null);
                },
                .totp_desativar => s.mfa = false,
                .totp_ativar => s.mfa = true,
                .sms_ligar => s.sms = true,
                .sms_desligar => s.sms = false,
                .sair_sessoes => handle(app, .sessoes),
                .desautorizar => handle(app, .apps),
                .conexao_mudar, .conexao_remover => handle(app, .conexoes),
                .dados_pedir => s.dados_carga = .ok,
                // O token de antes deixou de valer: esta conta sai deste computador.
                .desativar, .excluir => {
                    st.popup = .none;
                    app_accounts.handle(app, .logout);
                    return;
                },
                else => {},
            }
            // Deu certo: a janela de um passo só fecha.
            if (st.popup == .seguranca) switch (st.popup.seguranca.kind) {
                .senha => if (f.op == .senha) {
                    st.popup = .none;
                },
                .nome => if (f.op == .nome) {
                    st.popup = .none;
                },
                .email => if (f.op == .email) {
                    st.popup = .none;
                },
                .totp_desativar => if (f.op == .totp_desativar) {
                    st.popup = .none;
                },
                .sms_ligar, .sms_desligar => if (f.op == .sms_ligar or f.op == .sms_desligar) {
                    st.popup = .none;
                },
                .dados => if (f.op == .dados_pedir) {
                    st.popup = .none;
                },
                else => {},
            };
        },
        .token => |tk| {
            defer tk.free(ca);
            app_accounts.tokenNovo(app, tk.slice());
        },
        .email_token => |tk| {
            s.setEmailToken(tk);
            abrir(app, .email);
        },
        .codigos_desafio => {
            abrir(app, .codigos);
            s.codigos_desafio = true;
        },
        .codigos => |l| {
            // Ligando a 2FA, a própria janela mostra; senão, a dos códigos.
            if (!aberta(app, .totp_ativar)) abrir(app, .codigos);
            s.setCodigos(l);
        },
        .sessoes => |l| s.setSessoes(l),
        .apps => |l| s.setApps(l),
        .conexoes => |l| s.setConexoes(l),
        .conexao_url => |u| {
            defer ca.free(u);
            @import("ui/attachments.zig").openUrl(u);
        },
        .dados => |dd| if (dd) |x| {
            s.dados = x;
            s.dados_carga = .ok;
        } else {
            s.dados_carga = .falhou;
        },
    }
}
