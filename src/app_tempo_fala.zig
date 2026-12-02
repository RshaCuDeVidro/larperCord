//! Tempo de fala na call (core/tempo_fala.zig, ui/tempo_fala.zig) do lado do app: os
//! avisos do anel verde contam, quem sai da call fecha a fala dele, a conexão de voz que
//! cai fecha as falas abertas (a call continua), e sair da call (por qualquer caminho:
//! o botão, a call que caiu, ser tirado dela, trocar de canal) vira o resumo. Tudo só
//! na memória, nada vai para lugar nenhum. Sem relógio: anda com os eventos da voz.
const std = @import("std");
const App = @import("app.zig").App;
const core = @import("core/tempo_fala.zig");
const ev = @import("core/event.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = @import("core/types.zig").Id;

pub fn onEvent(app: *App, e: ev.Event) void {
    if (!app.st.settings.talk_time) return;
    const t = &app.st.tempo_fala;
    if (!t.ativa()) return;
    switch (e) {
        .voice_speaking => |v| t.falando(v.user, v.speaking, nowMs()),
        // Alguém saiu da nossa call (ou foi para outra): a fala dele fecha agora.
        .voice_state => |v| if (v.user != app.store.me and (v.channel orelse 0) != t.canal) t.saiu(v.user, nowMs()),
        // Reconectando a voz: o que estava aberto fecha aqui; a call continua.
        .voice_status => |v| if (v.status != .connected and (v.channel == 0 or v.channel == t.canal)) t.pausar(nowMs()),
        else => {},
    }
}

/// A cada volta do laço: a call em que estamos é a contada? Saímos (ou trocamos): o
/// resumo da que acabou; entramos: começa do zero. Parado, custa uma comparação.
pub fn sync(app: *App) void {
    const st = &app.st;
    const t = &st.tempo_fala;
    if (!st.settings.talk_time) {
        // Desligado no meio: nada fica contado nem aparece.
        if (t.canal != 0) t.* = .{};
        st.tempo_fala_resumo = false;
        return;
    }
    const want: Id = st.voice orelse 0;
    if (t.ativa() and t.canal == want) return;
    if (!t.ativa() and want == 0) return;
    const now = nowMs();
    if (t.ativa()) {
        t.terminar(now);
        if (t.valeResumo(now)) {
            st.tempo_fala_ultimo = t.*;
            st.tempo_fala_resumo = true;
        }
    }
    if (want != 0) t.comecar(want, now);
}
