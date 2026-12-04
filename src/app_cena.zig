//! Cenas de prints dos popups (LARPER_SCENE=popup:…): um roteiro curto de passos até o
//! popup, com cliques de verdade nas marcas do QA, para o popup abrir onde abre para quem
//! clica (encostado no botão). Só nos builds com o robô (debug ou -Dqa=true) e só com
//! --shot ou --stats; o print espera o roteiro acabar.
//!
//!     LARPER_SCENE="popup:voz+clique:voice-soundboard" larpercord --demo --shot mesa.png
//!
//! Os passos vão separados por `+`:
//!   srv:<id>         abre o servidor
//!   canal:<id>       abre o canal
//!   voz[:<n>]        entra na call de demonstração (o canal n do primeiro servidor; sem
//!                    o n, a "Call da madrugada") e espera ela conectar
//!   clique:<marca>   clica no meio da marca e tira o mouse de cima
//!   direito:<marca>  o mesmo, com o botão direito
//!   paira:<marca>    deixa o mouse em cima da marca
//!   espera:<n>       espera n quadros
//!   mesa             põe uns sons de mentira na mesa de som (nome, duração e atalho; o
//!                    arquivo é o MP3 da demonstração, em qa-out/mesa) para o painel dela
//! Numa marca, `@N` vira o ID da N-ésima mensagem a partir do fim da conversa aberta
//! (`direito:msg:@3`).
//! Uma marca que não aparece em uns segundos é pulada (o print sai assim mesmo).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const qa = @import("ui/qa.zig");
const gw = @import("net/fake_gateway.zig");
const types = @import("core/types.zig");

/// O roteiro ainda não acabou: o print espera.
pub var ocupada = false;
var passo: usize = 0;
var fase: u8 = 0;
var quadros: u32 = 0;

/// Um quadro do roteiro (antes do quadro do ImGui: os eventos de mouse valem para ele).
pub fn rodar(app: *App, roteiro: []const u8, settled: bool) void {
    if (!qa.compiled) return;
    qa.enable();
    var it = std.mem.splitScalar(u8, roteiro, '+');
    var i: usize = 0;
    const atual = while (it.next()) |p| : (i += 1) {
        if (i == passo) break p;
    } else {
        ocupada = false;
        return;
    };
    ocupada = true;
    quadros += 1;
    if (executa(app, atual, settled)) {
        passo += 1;
        fase = 0;
        quadros = 0;
    }
}

fn id(s: []const u8) types.Id {
    return std.fmt.parseInt(types.Id, s, 10) catch 0;
}

/// true: o passo acabou.
fn executa(app: *App, p: []const u8, settled: bool) bool {
    const sep = std.mem.indexOfScalar(u8, p, ':');
    const nome = p[0 .. sep orelse p.len];
    const arg = if (sep) |k| p[k + 1 ..] else "";
    const eql = std.mem.eql;
    if (eql(u8, nome, "srv") or eql(u8, nome, "canal")) {
        if (fase == 0) {
            if (eql(u8, nome, "srv")) app.handle(.{ .select_guild = id(arg) }) else app.openChannel(id(arg), false);
            fase = 1;
        }
        return (settled and quadros > 10) or quadros > 400;
    }
    if (eql(u8, nome, "voz")) {
        const n = std.fmt.parseInt(usize, arg, 10) catch 13;
        const ch = gw.channelId(0, n);
        if (fase == 0) {
            if (app.st.voice != ch) app.handle(.{ .toggle_voice = ch });
            fase = 1;
        }
        // A "Call da madrugada" tem gente; as outras podem estar vazias (só nós).
        const pronta = app.st.voice == ch and app.st.voice_status == .connected and
            (if (app.store.channel(ch)) |cs| cs.voice_members.items.len > @intFromBool(n == 13) else false);
        return (pronta and quadros > 20) or quadros > 900;
    }
    if (eql(u8, nome, "espera")) return quadros >= (std.fmt.parseInt(u32, arg, 10) catch 10);
    if (eql(u8, nome, "mesa")) {
        if (fase == 0) mesaDeMentira();
        fase = 1;
        return quadros > 2;
    }
    const botao: ?c_int = if (eql(u8, nome, "clique")) 0 else if (eql(u8, nome, "direito")) 1 else if (eql(u8, nome, "paira")) null else return true;
    switch (fase) {
        0 => {
            var mb: [64]u8 = undefined;
            const r = qa.find(marca(app, &mb, arg)) orelse return quadros > 400;
            c.ImGuiIO_AddMousePosEvent(app.io, r.x + r.w / 2, r.y + r.h / 2);
            fase = 1;
        },
        1 => {
            const b = botao orelse return quadros > 12;
            c.ImGuiIO_AddMouseButtonEvent(app.io, b, true);
            fase = 2;
        },
        2 => {
            c.ImGuiIO_AddMouseButtonEvent(app.io, botao.?, false);
            fase = 3;
        },
        3 => {
            // Fora da janela: nem dica nem destaque de hover no print.
            c.ImGuiIO_AddMousePosEvent(app.io, -std.math.floatMax(f32), -std.math.floatMax(f32));
            fase = 4;
        },
        else => return quadros > 12,
    }
    return false;
}

/// Os sons do print da mesa de som. Nos prints as configurações nem são lidas, então nada
/// disso vai para o settings.kdl de ninguém; o arquivo fica em qa-out/mesa.
fn mesaDeMentira() void {
    const mesa_ui = @import("ui/mesa_som.zig");
    const comb = @import("core/combinacao.zig");
    const sons = [_]struct { nome: []const u8, ms: u32, key: ?[]const u8 }{
        .{ .nome = "Mentalista", .ms = 3100, .key = "Ctrl+1" },
        .{ .nome = "Vine boom", .ms = 1200, .key = "Ctrl+2" },
        .{ .nome = "Faaah", .ms = 1800, .key = null },
        .{ .nome = "A risada do Kiko", .ms = 6400, .key = "Alt+K" },
        .{ .nome = "Hello moto", .ms = 2300, .key = null },
        .{ .nome = "Ba dum tss", .ms = 1500, .key = "F8" },
        .{ .nome = "Pegue o gato", .ms = 4000, .key = null },
    };
    mesa_ui.cfg = .{};
    for (sons) |x| {
        const i = mesa_ui.cfg.add(x.nome, "demonstracao.mp3") orelse break;
        mesa_ui.cfg.sounds[i].ms = x.ms;
        if (x.key) |k| mesa_ui.cfg.sounds[i].key = comb.Combinacao.parse(k);
    }
    mesa_ui.cfg.dirty = false;
    var pb: [600]u8 = undefined;
    const mesa_audio = @import("net/mesa_audio.zig");
    const path = mesa_audio.soundPath(&pb, "demonstracao.mp3") orelse return;
    _ = @import("platform/fsutil.zig").ensureDir("qa-out/mesa");
    const mp3 = @import("core/audio_pcm.zig").demo_mp3;
    _ = c.SDL_SaveFile(path.ptr, mp3.ptr, mp3.len);
}

/// A marca com o `@N` trocado pelo ID da mensagem.
fn marca(app: *App, buf: []u8, arg: []const u8) []const u8 {
    const at = std.mem.indexOfScalar(u8, arg, '@') orelse return arg;
    const n = std.fmt.parseInt(usize, arg[at + 1 ..], 10) catch return arg;
    const ch = app.st.activeChannel() orelse return arg;
    const cs = app.store.channel(ch) orelse return arg;
    const items = cs.messages.items;
    if (n == 0 or n > items.len) return arg;
    return std.fmt.bufPrint(buf, "{s}{d}", .{ arg[0..at], items[items.len - n].msg.id }) catch arg;
}
