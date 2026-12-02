//! Configurações → Dispositivos: os aparelhos conectados na conta (GET /auth/sessions),
//! com o sistema, o app, a cidade e quando foi usado por último. Este app aparece
//! marcado (o `auth_session_id_hash` do READY). "Sair" desconecta um; "Sair de todos os
//! outros" desconecta todos menos este, com um segundo clique para confirmar.
const std = @import("std");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const seg = @import("../core/seguranca.zig");
const servidor_ui = @import("servidor.zig");
const horario = @import("horario.zig");

const ca = std.heap.c_allocator;

/// "Sair de todos os outros": o primeiro clique só pede a confirmação.
var confirmar_todos = false;

fn sair(ctx: *d.Ctx, hashes: []const seg.Hash) void {
    if (hashes.len == 0) return;
    const l = ca.dupe(seg.Hash, hashes[0..@min(hashes.len, 64)]) catch return;
    ctx.act(.{ .seguranca = .{ .sair_sessoes = l } });
}

pub fn page(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.seguranca;
    p.title(i18n.tr("Dispositivos", "Devices"));
    p.note(i18n.tr("Os aparelhos com a sua conta aberta agora. Desconecte os que você não reconhece e, se algum for estranho, troque a senha também.", "The devices signed in to your account right now. Log out the ones you don't recognize and, if one looks odd, change your password too."));
    if (ctx.store.demo) return p.note(i18n.tr("Na demonstração não há conta no Discord: os aparelhos aparecem com uma conta de verdade.", "The demo has no Discord account: devices show up with a real account."));
    if (s.sessoes_carga == .nada) ctx.act(.{ .seguranca = .sessoes });
    const carregando = s.indo.contains(.sessoes);
    if (p.buttonSoft(if (carregando) i18n.tr("Atualizando…", "Refreshing…") else i18n.tr("Atualizar", "Refresh")) and !carregando) ctx.act(.{ .seguranca = .sessoes });
    switch (s.sessoes_carga) {
        .nada, .carregando => return p.note(i18n.tr("Carregando os aparelhos…", "Loading devices…")),
        .falhou => {
            var b: [300]u8 = undefined;
            return p.note(if (s.erroDe(.sessoes)) |why| i18n.fmt(&b, "Não deu para ver os aparelhos: {s}", "Couldn't load the devices: {s}", .{why}) else i18n.tr("Não deu para ver os aparelhos.", "Couldn't load the devices."));
        },
        .ok => {},
    }
    const atual = s.sessao_atual.slice();
    var outros: usize = 0;
    const saindo = s.indo.contains(.sair_sessoes);
    for (s.sessoes) |*ss| {
        const este = atual.len > 0 and ss.hash.eql(atual);
        if (!este) outros += 1;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 64 };
        d.rect(p.dl, r, ctx.col(.rail).alpha(0.6), ctx.th.radius + 2);
        var nb: [160]u8 = undefined;
        const os = ss.os.slice();
        const pl = ss.plataforma.slice();
        const nome = if (os.len > 0 and pl.len > 0) std.fmt.bufPrint(&nb, "{s} · {s}", .{ os, pl }) catch os else if (os.len > 0) os else if (pl.len > 0) pl else i18n.tr("Aparelho desconhecido", "Unknown device");
        const lbl = i18n.tr("Sair", "Log Out");
        const bw = d.width(p.font(.semibold), 14, lbl) + 28;
        const tw = r.w - 32 - (if (este) @as(f32, 0) else bw + 12);
        _ = d.textClipped(p.dl, p.font(.semibold), 15, r.x + 16, r.y + 12, ctx.col(.text), nome, tw);
        p.markText(.{ .x = r.x + 16, .y = r.y + 12, .w = @min(d.width(p.font(.semibold), 15, nome), tw), .h = 16 });
        var lb: [200]u8 = undefined;
        var rb: [64]u8 = undefined;
        const quando = if (ss.ultimo_ms != 0) horario.relative(&rb, @divTrunc(ss.ultimo_ms - ctx.now_ms, 1000)) else "";
        const local = ss.local.slice();
        const linha2 = if (este)
            (if (local.len > 0) i18n.fmt(&lb, "Este aparelho · {s}", "This device · {s}", .{local}) else i18n.tr("Este aparelho", "This device"))
        else if (local.len > 0 and quando.len > 0)
            std.fmt.bufPrint(&lb, "{s} · {s}", .{ local, quando }) catch local
        else if (local.len > 0) local else quando;
        _ = d.textClipped(p.dl, p.font(.regular), 13, r.x + 16, r.y + 36, if (este) ctx.col(.accent) else ctx.col(.muted), linha2, tw);
        p.markText(.{ .x = r.x + 16, .y = r.y + 36, .w = @min(d.width(p.font(.regular), 13, linha2), tw), .h = 14 });
        if (!este) {
            const br: d.Rect = .{ .x = r.right() - 16 - bw, .y = r.y + 15, .w = bw, .h = 34 };
            if (servidor_ui.botaoEm(ctx, p.dl, p.id(), br, lbl, .suave, !saindo)) sair(ctx, &.{ss.hash});
        }
        p.y += r.h + 8;
    }
    if (s.sessoes.len == 0) p.note(i18n.tr("Nenhum aparelho na lista.", "No devices in the list."));
    // Sem saber qual é este (o READY não disse), "todos os outros" levaria este junto.
    if (outros == 0 or atual.len == 0) {
        confirmar_todos = false;
        return;
    }
    p.y += 8;
    const lbl = if (confirmar_todos) i18n.tr("Clique de novo para desconectar todos os outros", "Click again to log out all the others") else i18n.tr("Sair de todos os outros aparelhos", "Log Out All Known Devices");
    if (p.button(lbl, true) and !saindo) {
        if (!confirmar_todos) {
            confirmar_todos = true;
        } else {
            confirmar_todos = false;
            var l: std.ArrayList(seg.Hash) = .empty;
            defer l.deinit(ca);
            for (s.sessoes) |ss| if (!(atual.len > 0 and ss.hash.eql(atual))) l.append(ca, ss.hash) catch return;
            sair(ctx, l.items);
        }
    }
    p.y += 8;
}
