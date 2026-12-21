//! Os históricos (de perfis, de calls e o "Visto por último") do lado do app: liga e desliga pelas
//! Configurações → Privacidade, diz de qual conta é (ui/historicos_dados.zig), anota cada
//! entrada e saída das calls (core/historico_calls.zig) com o nome e a foto que o Store
//! tem, e ao fechar o app grava tudo, com quem ainda estava numa call marcado. Os nomes
//! e fotos vêm da própria rede (net/historico_obs.zig); aqui não passa nada disso.
//!
//! Na demonstração, um pouco de história de mentira entra na memória (nunca no disco)
//! para mostrar as telas: nomes antigos da kaique e da ana, e duas calls de antes.
const std = @import("std");
const App = @import("app.zig").App;
const ev = @import("core/event.zig");
const types = @import("core/types.zig");
const hc = @import("core/historico_calls.zig");
const hp = @import("core/historico_perfis.zig");
const dados = @import("ui/historicos_dados.zig");
const obs = @import("net/historico_obs.zig");
const visto = @import("ui/visto.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// A cada volta do laço: as Configurações valem, e o que juntou vai para o disco no
/// intervalo. Parado, duas comparações.
pub fn sync(app: *App) void {
    const s = &app.st.settings;
    const now = nowMs();
    const calls_antes = dados.ligadoCalls();
    dados.aplicar(s.profile_history, s.call_history, now);
    // Ligado agora: quem já está em call entra como "já estava".
    if (!calls_antes and dados.ligadoCalls() and app.store.ready) sincronizarDoStore(app, now);
    dados.tick(now);
    visto.sync(&app.store, s.last_seen, now);
}

/// A conta é conhecida (o retrato do disco ao abrir, ou o READY). Trocando de conta, quem
/// estava numa call na de antes fecha agora.
pub fn conta(app: *App, id: Id) void {
    const demo = app.store.demo;
    const now = nowMs();
    const alvo: Id = if (demo) 0 else id;
    dados.aplicar(app.st.settings.profile_history, app.st.settings.call_history, now);
    // A mesma (o READY depois de abrir pelo retrato do disco): nada muda.
    if (dados.contaAtual()) |cur| if (cur == alvo) return;
    fecharTodas(app, now, hc.aberta_ao_sair);
    dados.setAccount(alvo, demo, now);
    // Quem já está em call (o READY pode ter passado antes de a conta ser conhecida).
    sincronizarDoStore(app, now);
    if (demo) semear(app, now);
}

/// Quem está em cada canal de voz segundo o Store, como uma lista inteira (a conta ficou
/// conhecida depois do READY, ou o histórico acabou de ser ligado).
fn sincronizarDoStore(app: *App, now_ms: i64) void {
    if (!dados.ligadoCalls()) return;
    var cobertos: std.ArrayList(Id) = .empty;
    defer cobertos.deinit(alloc);
    var pres: std.ArrayList(hc.Presente) = .empty;
    defer pres.deinit(alloc);
    for (app.store.guilds.items) |g| {
        cobertos.append(alloc, g.id) catch {};
        for (app.store.channelsOf(g.id)) |ch| if (app.store.channel(ch)) |cs| if (cs.info.kind == .voice) {
            for (cs.voice_members.items) |u| pres.append(alloc, .{ .channel = ch, .user = u, .guild = g.id }) catch {};
        };
    }
    var f: std.ArrayList(hc.Fechada) = .empty;
    defer f.deinit(alloc);
    dados.abertas.sincronizar(alloc, cobertos.items, pres.items, @divTrunc(now_ms, 1000), &f) catch {};
    for (f.items) |x| anotar(app, x);
}

/// A sessão acabou (troca de conta, saída para o login): quem estava numa call fecha agora,
/// tudo vai para a pasta da conta que sai, e nada mais é anotado até a próxima conta.
pub fn sair(app: *App) void {
    if (dados.contaAtual() == null) return;
    visto.sair(&app.store, nowMs());
    fecharTodas(app, nowMs(), hc.aberta_ao_sair);
    dados.detach();
}

/// Antes do Store (que solta a lista de quem está em call do READY e do GUILD_CREATE).
pub fn antes(app: *App, e: ev.Event) void {
    // Quem foi de online para offline (o Store ainda tem o status de antes).
    visto.antes(&app.store, e, &nowMs);
    if (!dados.ligadoCalls()) return;
    const now = @divTrunc(nowMs(), 1000);
    var f: std.ArrayList(hc.Fechada) = .empty;
    defer f.deinit(alloc);
    switch (e) {
        .voice_state => |v| {
            const ch = v.channel orelse 0;
            const guild = if (v.guild != 0) v.guild else if (ch != 0) app.store.guildOfChannel(ch) else 0;
            // Call de DM ou de grupo: fora (o histórico é dos canais de voz dos servidores).
            if (ch != 0 and guild == 0) return;
            dados.abertas.mudou(alloc, v.user, v.channel, guild, now, &f) catch {};
        },
        // O retrato do disco não é o agora: só o READY de verdade.
        .ready => |r| if (!r.cached) {
            var cobertos: std.ArrayList(Id) = .empty;
            defer cobertos.deinit(alloc);
            for (r.guilds) |g| cobertos.append(alloc, g.id) catch {};
            var canais: std.AutoHashMapUnmanaged(Id, Id) = .empty;
            defer canais.deinit(alloc);
            for (r.channels) |ch| if (ch.kind == .voice) canais.put(alloc, ch.id, ch.guild) catch {};
            var pres: std.ArrayList(hc.Presente) = .empty;
            defer pres.deinit(alloc);
            for (r.voice) |p| pres.append(alloc, .{ .channel = p[0], .user = p[1], .guild = canais.get(p[0]) orelse app.store.guildOfChannel(p[0]) }) catch {};
            dados.abertas.sincronizar(alloc, cobertos.items, pres.items, now, &f) catch {};
        },
        .guild_create => |gc| {
            var pres: std.ArrayList(hc.Presente) = .empty;
            defer pres.deinit(alloc);
            for (gc.voice) |p| pres.append(alloc, .{ .channel = p[0], .user = p[1], .guild = gc.guild.id }) catch {};
            dados.abertas.sincronizar(alloc, &.{gc.guild.id}, pres.items, now, &f) catch {};
        },
        .guild_delete => |gid| dados.abertas.fecharServidor(alloc, gid, now, &f) catch {},
        else => return,
    }
    for (f.items) |x| anotar(app, x);
}

/// Uma sessão que fechou: com o nome e a foto que a pessoa tem agora (no servidor dela).
fn anotar(app: *App, x: hc.Fechada) void {
    const g = x.aberta.guild;
    const nome = app.store.nameIn(g, x.user) orelse if (app.store.user(x.user)) |u| u.name else "";
    const face_av = if (app.store.face(g, x.user)) |fc| fc.avatar else null;
    const av = face_av orelse if (app.store.user(x.user)) |u| u.avatar orelse "" else "";
    dados.anotarCall(&.{ .channel = x.aberta.channel, .guild = g, .user = x.user, .entrou_s = x.aberta.desde_s, .saiu_s = x.saiu_s, .flags = x.flags, .nome = nome, .avatar = av });
}

fn fecharTodas(app: *App, now_ms: i64, extra: u8) void {
    if (dados.abertas.count() == 0) return;
    var f: std.ArrayList(hc.Fechada) = .empty;
    defer f.deinit(alloc);
    dados.abertas.fecharTudo(alloc, @divTrunc(now_ms, 1000), extra, &f) catch {};
    for (f.items) |x| anotar(app, x);
}

/// O app vai fechar (a rede já parou; o Store ainda está de pé): quem estava numa call
/// fecha com a hora da saída, marcado, e tudo vai para o disco. `keep` false (apagando
/// todos os dados): nada é gravado.
pub fn encerrar(app: *App, keep: bool) void {
    const now = nowMs();
    if (keep and dados.ligadoCalls()) fecharTodas(app, now, hc.aberta_ao_sair);
    // Antes de a thread parar: quem ainda estava online foi visto até agora.
    visto.encerrar(&app.store, keep, now);
    dados.encerrar(keep, now);
}

// --- A demonstração ---------------------------------------------------------------------

/// Um pouco de passado para as telas da demonstração (só na memória).
fn semear(app: *App, now_ms: i64) void {
    const gw = @import("net/fake_gateway.zig");
    const agora = @divTrunc(now_ms, 1000);
    const dia: i64 = 86400;
    if (dados.ligadoPerfis()) {
        const contas = [_]hp.Registro{
            .{ .tipo = .conta, .quando_s = agora - 62 * dia, .user = 1003, .a = "kaio", .b = "kaio.dev", .avatar = "demo:av:3313" },
            .{ .tipo = .conta, .quando_s = agora - 31 * dia, .user = 1003, .a = "kaiozin", .b = "kaio.dev", .avatar = "demo:av:3313" },
            .{ .tipo = .conta, .quando_s = agora - 9 * dia, .user = 1003, .a = "kaio🎧", .b = "kaique", .avatar = "demo:av:3314" },
            .{ .tipo = .conta, .quando_s = agora - 2 * dia, .user = 1003, .a = "kaique", .b = "kaique", .avatar = "" },
            .{ .tipo = .conta, .quando_s = agora - 40 * dia, .user = 1001, .a = "ana", .b = "ana_", .avatar = "demo:av:1101" },
            .{ .tipo = .conta, .quando_s = agora - 6 * dia, .user = 1001, .a = "ana.exe", .b = "ana.exe", .avatar = "demo:av:1001" },
            .{ .tipo = .membro, .quando_s = agora - 20 * dia, .user = 1001, .guild = gw.guildId(0), .a = "Aninha 🌸", .avatar = "" },
            .{ .tipo = .membro, .quando_s = agora - 5 * dia, .user = 1001, .guild = gw.guildId(0), .a = "Aninha", .avatar = "" },
        };
        for (&contas) |*r| obs.ver(r);
    }
    if (dados.ligadoCalls()) {
        const call = gw.channelId(0, 13);
        const g = gw.guildId(0);
        // Ontem à noite e hoje cedo.
        const ontem = agora - dia;
        const S = struct { user: Id, de: i64, ate: i64, flags: u8 = 0 };
        const sessoes = [_]S{
            .{ .user = 1001, .de = ontem - 3 * 3600, .ate = ontem - 50 * 60 },
            .{ .user = 1005, .de = ontem - 3 * 3600 + 120, .ate = ontem - 50 * 60 },
            .{ .user = 1003, .de = ontem - 2 * 3600, .ate = ontem - 3600 },
            .{ .user = app.store.me, .de = ontem - 2 * 3600 - 600, .ate = ontem - 90 * 60 },
            .{ .user = 1002, .de = agora - 5 * 3600, .ate = agora - 4 * 3600 - 15 * 60, .flags = hc.ja_estava },
            .{ .user = 1001, .de = agora - 5 * 3600 + 300, .ate = agora - 4 * 3600 - 20 * 60 },
        };
        for (sessoes) |s| anotar(app, .{ .user = s.user, .aberta = .{ .channel = call, .guild = g, .desde_s = s.de, .flags = s.flags }, .saiu_s = s.ate, .flags = s.flags });
    }
    // Já na memória da demonstração (a tela lê de lá).
    dados.gravar();
}
