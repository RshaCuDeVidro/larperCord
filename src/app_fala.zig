//! Texto em voz alta do lado do app: decide quais mensagens que chegam são lidas (as
//! opções do Discord, core/fala.zig), monta o que se fala ("ana disse: …", sem Markdown,
//! com os nomes no lugar das menções) e manda para o motor (platform/fala.zig). Também o
//! "Ler em voz alta" do menu da mensagem e o parar ao ensurdecer.
const std = @import("std");
const App = @import("app.zig").App;
const types = @import("core/types.zig");
const fala_core = @import("core/fala.zig");
const fala = @import("platform/fala.zig");
const i18n = @import("ui/i18n.zig");
const Store = @import("core/store.zig").Store;
const Id = types.Id;
const nowMs = @import("net/fake_gateway.zig").nowMs;

/// A voz das Configurações, com o idioma da interface para a automática.
pub fn vozAtual(app: *const App) fala.Voz {
    const s = &app.st.settings;
    const code: []const u8 = i18n.current();
    const lang = code[0 .. std.mem.indexOfAny(u8, code, "-_") orelse code.len];
    return fala.Voz.init(s.tts_voice.slice(), lang, s.tts_rate, s.tts_volume);
}

const Nomes = struct {
    store: *const Store,
    guild: Id,

    fn usuario(p: *const anyopaque, id: Id) ?[]const u8 {
        const n: *const Nomes = @ptrCast(@alignCast(p));
        return n.store.nameIn(n.guild, id);
    }
    fn canal(p: *const anyopaque, id: Id) ?[]const u8 {
        const n: *const Nomes = @ptrCast(@alignCast(p));
        const cs = n.store.channel(id) orelse return null;
        return cs.info.name;
    }
    fn cargo(p: *const anyopaque, id: Id) ?[]const u8 {
        const n: *const Nomes = @ptrCast(@alignCast(p));
        const r = n.store.roles.get(id) orelse return null;
        return r.name;
    }
};

/// Fala a mensagem de `author` em `channel` ("ana disse: …"); `prefixo` falso lê só o texto.
pub fn ler(app: *App, channel: Id, author: Id, content: []const u8, prefixo: bool) bool {
    const guild = app.store.guildOfChannel(channel);
    const nomes: Nomes = .{ .store = &app.store, .guild = guild };
    var tb: [fala_core.max_texto + 64]u8 = undefined;
    const texto = fala_core.limpar(&tb, content, .{ .ctx = &nomes, .usuario = Nomes.usuario, .canal = Nomes.canal, .cargo = Nomes.cargo }, .{
        .link = i18n.tr("link", "link"),
        .codigo = i18n.tr("código", "code"),
        .spoiler = i18n.tr("spoiler", "spoiler"),
    });
    if (texto.len == 0) return false;
    var ob: [fala_core.max_texto + 160]u8 = undefined;
    const who = app.store.nameIn(guild, author) orelse "";
    const dito = if (prefixo and who.len > 0) i18n.fmt(&ob, "{s} disse: {s}", "{s} said: {s}", .{ who, texto }) else texto;
    fala.falar(dito, vozAtual(app));
    return true;
}

/// Uma mensagem chegou ao vivo (App.afterEvent): lida se ela veio com `tts` e as opções
/// deixam.
pub fn chegou(app: *App, m: *const types.Message) void {
    const s = &app.st.settings;
    if (!s.tts or !m.tts) return;
    // O texto da que ficou no Store (o eco da nossa troca a pendente, e o do evento sai).
    const f = app.store.findNear(m.channel, m.id) orelse return;
    const blocked = if (app.store.relationships.get(m.author)) |r| r == .blocked else false;
    const ok = fala_core.deveLer(.{
        .ligado = s.tts,
        .quando = @enumFromInt(@min(s.tts_receive, 2)),
        .proprias = s.tts_own,
        .tts = m.tts,
        .nossa = m.author == app.store.me,
        .no_canal_aberto = (app.st.activeChannel() orelse 0) == m.channel,
        .surdo = app.st.deafened,
        .escondida = blocked or app.st.filtros.isIgnored(m.author),
    });
    if (ok) _ = ler(app, m.channel, m.author, f.m.msg.content, true);
}

/// "Ler em voz alta" no menu da mensagem.
pub fn lerMensagem(app: *App, id: Id) void {
    const f = app.store.findAny(id) orelse return;
    if (fala.estado() == .sem_motor) return semMotor(app);
    if (!ler(app, f.cs.info.id, f.m.msg.author, f.m.msg.content, true))
        app.st.showToast(nowMs(), false, "essa mensagem não tem texto para ler", "this message has no text to read", .{});
}

pub fn semMotor(app: *App) void {
    if (@import("builtin").os.tag == .windows)
        app.st.showToast(nowMs(), true, "o Windows não tem a voz do SAPI aqui", "Windows has no SAPI voice here", .{})
    else
        app.st.showToast(nowMs(), true, "nenhum motor de voz: instale o espeak-ng (ou o speech-dispatcher)", "no speech engine: install espeak-ng (or speech-dispatcher)", .{});
}

/// Ensurdeceu (ou desligou a leitura): para o que está falando.
pub fn parar() void {
    fala.parar();
}
