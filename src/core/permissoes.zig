//! As permissões de alguém num servidor e num canal, passo a passo, do jeito que o
//! Discord calcula: as do @everyone, mais as de cada cargo da pessoa; dono e
//! Administrador têm tudo; no canal, a exceção do @everyone, depois as dos cargos
//! juntas (o que um nega e outro permite fica permitido), depois a da pessoa; e por fim
//! as regras implícitas (de castigo só se vê; sem Ver canal nada vale; sem Enviar
//! mensagens os anexos, links, menções a todos e TTS caem; num canal de voz sem Conectar
//! só sobra o Ver).
//!
//! Uma conta só: o Store pergunta as nossas por aqui a cada "posso?" (sem guardar os
//! passos), e a janela "Explicar permissões…" (ui/permissoes_ver.zig) pede as de
//! qualquer membro com os passos, para mostrar de onde veio cada sim e cada não. Puro e
//! testado no `zig build test`.
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;

pub const tudo: u64 = std.math.maxInt(u64);

pub const bit = struct {
    pub const administrator: u64 = 1 << 3;
    pub const view_channel: u64 = 1 << 10;
    pub const send_messages: u64 = 1 << 11;
    pub const send_tts_messages: u64 = 1 << 12;
    pub const embed_links: u64 = 1 << 14;
    pub const attach_files: u64 = 1 << 15;
    pub const read_message_history: u64 = 1 << 16;
    pub const mention_everyone: u64 = 1 << 17;
    pub const connect: u64 = 1 << 20;
};

/// O que cai junto quando falta Enviar mensagens (a regra implícita do Discord).
pub const bits_de_envio: u64 = bit.send_tts_messages | bit.embed_links | bit.attach_files | bit.mention_everyone;
/// O que fica para quem está de castigo.
pub const bits_de_castigo: u64 = bit.view_channel | bit.read_message_history;

/// Um cargo da pessoa e as permissões dele (null: um cargo que o app ainda não conhece,
/// que não soma nada mas ainda casa com a exceção de um canal).
pub const Cargo = struct { id: Id, perms: ?u64 };

pub const Entrada = struct {
    guild: Id,
    /// O dono do servidor (0 = não sabemos).
    dono: Id = 0,
    membro: Id,
    /// As permissões do @everyone; null = os cargos do servidor ainda não vieram.
    everyone: ?u64,
    /// Os cargos da pessoa, sem o @everyone.
    cargos: []const Cargo = &.{},
    /// De castigo agora (quem chama confere a hora).
    castigo: bool = false,
};

pub const Categoria = struct { id: Id, overwrites: []const types.Overwrite };

pub const Canal = struct {
    kind: types.ChannelKind,
    overwrites: []const types.Overwrite,
    /// A categoria do canal, para dizer se ele está sincronizado com ela.
    categoria: ?Categoria = null,
};

pub const Tipo = enum {
    /// Os cargos do servidor ainda não vieram: o app libera tudo (melhor não trancar à toa).
    desconhecido,
    everyone,
    cargo,
    dono,
    admin,
    /// Só informa: o canal segue a categoria (as exceções são as mesmas) ou não.
    categoria,
    ow_everyone,
    ow_cargos,
    ow_membro,
    castigo,
    sem_ver,
    sem_enviar,
    voz_sem_conectar,
};

pub const Passo = struct {
    tipo: Tipo,
    /// O cargo, a pessoa ou a categoria do passo.
    id: Id = 0,
    allow: u64 = 0,
    deny: u64 = 0,
    antes: u64,
    depois: u64,
    /// No passo da categoria: as exceções do canal são as dela.
    sincronizado: bool = false,
};

pub const max_passos = 48;

pub const Passos = struct {
    itens: [max_passos]Passo = undefined,
    n: usize = 0,

    fn add(ps: ?*Passos, p: Passo) void {
        const s = ps orelse return;
        if (s.n == max_passos) return;
        s.itens[s.n] = p;
        s.n += 1;
    }

    pub fn slice(ps: *const Passos) []const Passo {
        return ps.itens[0..ps.n];
    }
};

/// As permissões no servidor (sem as exceções de canal).
pub fn base(e: Entrada, passos: ?*Passos) u64 {
    if (e.dono != 0 and e.dono == e.membro) {
        Passos.add(passos, .{ .tipo = .dono, .id = e.membro, .antes = 0, .depois = tudo });
        return tudo;
    }
    var p: u64 = e.everyone orelse 0;
    Passos.add(passos, .{ .tipo = .everyone, .id = e.guild, .allow = p, .antes = 0, .depois = p });
    for (e.cargos) |cg| {
        const add = cg.perms orelse continue;
        const antes = p;
        p |= add;
        Passos.add(passos, .{ .tipo = .cargo, .id = cg.id, .allow = add, .antes = antes, .depois = p });
    }
    if (p & bit.administrator != 0) {
        Passos.add(passos, .{ .tipo = .admin, .antes = p, .depois = tudo });
        return tudo;
    }
    return p;
}

pub const Resultado = struct {
    /// Depois das exceções do canal e da regra do canal de voz: o que o Store responde
    /// (quem pergunta "dá para ver?" e "dá para mandar?" confere esses bits à parte).
    canal: u64,
    /// Com todas as regras implícitas: o que o Discord deixa de fato.
    final: u64,
};

/// As permissões num canal. Thread não passa por aqui: vale o canal pai.
pub fn noCanal(e: Entrada, ch: Canal, passos: ?*Passos) Resultado {
    if (e.everyone == null) {
        Passos.add(passos, .{ .tipo = .desconhecido, .antes = 0, .depois = tudo });
        return .{ .canal = tudo, .final = tudo };
    }
    var p = base(e, passos);
    if (p == tudo) return .{ .canal = tudo, .final = tudo };
    if (ch.categoria) |cat| Passos.add(passos, .{ .tipo = .categoria, .id = cat.id, .antes = p, .depois = p, .sincronizado = sincronizado(ch.overwrites, cat.overwrites) });
    // @everyone primeiro.
    for (ch.overwrites) |o| if (!o.member and o.id == e.guild) {
        const antes = p;
        p = (p & ~o.deny) | o.allow;
        Passos.add(passos, .{ .tipo = .ow_everyone, .id = o.id, .allow = o.allow, .deny = o.deny, .antes = antes, .depois = p });
    };
    // Os cargos da pessoa, juntos: o que algum permite vence o que outro nega.
    var allow: u64 = 0;
    var deny: u64 = 0;
    var algum = false;
    for (ch.overwrites) |o| {
        if (o.member or o.id == e.guild) continue;
        for (e.cargos) |cg| if (cg.id == o.id) {
            allow |= o.allow;
            deny |= o.deny;
            algum = true;
            break;
        };
    }
    if (algum) {
        const antes = p;
        p = (p & ~deny) | allow;
        Passos.add(passos, .{ .tipo = .ow_cargos, .allow = allow, .deny = deny, .antes = antes, .depois = p });
    }
    // A pessoa por último.
    for (ch.overwrites) |o| if (o.member and o.id == e.membro) {
        const antes = p;
        p = (p & ~o.deny) | o.allow;
        Passos.add(passos, .{ .tipo = .ow_membro, .id = o.id, .allow = o.allow, .deny = o.deny, .antes = antes, .depois = p });
    };
    const canal = implicitVoice(ch.kind, p);
    // As regras implícitas, na ordem do Discord.
    var f = p;
    if (e.castigo) f = regra(passos, .castigo, f, f & bits_de_castigo);
    if (f & bit.view_channel == 0) f = regra(passos, .sem_ver, f, 0);
    if (ch.kind != .voice and f & bit.send_messages == 0) f = regra(passos, .sem_enviar, f, f & ~bits_de_envio);
    f = regra(passos, .voz_sem_conectar, f, implicitVoice(ch.kind, f));
    return .{ .canal = canal, .final = f };
}

/// Uma regra implícita: só vira passo quando muda alguma coisa.
fn regra(passos: ?*Passos, tipo: Tipo, antes: u64, depois: u64) u64 {
    if (antes != depois) Passos.add(passos, .{ .tipo = tipo, .antes = antes, .depois = depois });
    return depois;
}

/// Num canal de voz ou de palco, sem Conectar o resto também não vale: o chat dele não
/// abre, não lê nem manda. Só o Ver canal fica, para o canal aparecer trancado na lista.
pub fn implicitVoice(kind: types.ChannelKind, p: u64) u64 {
    if (kind == .voice and p & bit.connect == 0) return p & bit.view_channel;
    return p;
}

/// O canal tem as mesmas exceções da categoria (em qualquer ordem): está sincronizado.
pub fn sincronizado(a: []const types.Overwrite, b: []const types.Overwrite) bool {
    if (a.len != b.len) return false;
    for (a) |x| {
        const igual = for (b) |y| {
            if (x.id == y.id and x.member == y.member and x.allow == y.allow and x.deny == y.deny) break true;
        } else false;
        if (!igual) return false;
    }
    return true;
}

/// O passo que decidiu o valor final do bit `b`: o último que o mudou. null = nenhum
/// passo deu a permissão (nenhum cargo tem, nenhuma exceção permite).
pub fn decisivo(passos: []const Passo, b: u64) ?usize {
    var last: ?usize = null;
    for (passos, 0..) |p, i| {
        if ((p.antes ^ p.depois) & b != 0) last = i;
    }
    return last;
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;
const sv = @import("servidor.zig").bit;

/// Um servidor de mentira: @everyone vê e manda; "Moderação" (cargo 20) gerencia
/// mensagens; "Silenciados" (cargo 30) não tem nada; "Admin" (cargo 40) é administrador.
const guild: Id = 1;
const everyone_perms: u64 = sv.view_channel | sv.send_messages | sv.read_message_history | sv.add_reactions | sv.embed_links | sv.attach_files | sv.connect | sv.speak;
const mod_cargo: Cargo = .{ .id = 20, .perms = sv.manage_messages | sv.kick_members };
const sil_cargo: Cargo = .{ .id = 30, .perms = 0 };
const adm_cargo: Cargo = .{ .id = 40, .perms = sv.administrator };

fn pessoa(cargos: []const Cargo) Entrada {
    return .{ .guild = guild, .dono = 9, .membro = 5, .everyone = everyone_perms, .cargos = cargos };
}

test "permissões: base do @everyone mais os cargos, com os passos" {
    var ps: Passos = .{};
    const p = base(pessoa(&.{ mod_cargo, sil_cargo }), &ps);
    try tt.expectEqual(everyone_perms | sv.manage_messages | sv.kick_members, p);
    try tt.expectEqual(@as(usize, 3), ps.n);
    try tt.expectEqual(Tipo.everyone, ps.itens[0].tipo);
    try tt.expectEqual(Tipo.cargo, ps.itens[1].tipo);
    try tt.expectEqual(@as(Id, 20), ps.itens[1].id);
    // Quem decidiu: Ver veio do @everyone, Gerenciar mensagens do cargo de moderação.
    try tt.expectEqual(@as(?usize, 0), decisivo(ps.slice(), sv.view_channel));
    try tt.expectEqual(@as(?usize, 1), decisivo(ps.slice(), sv.manage_messages));
    // Ninguém dá Banir.
    try tt.expectEqual(@as(?usize, null), decisivo(ps.slice(), sv.ban_members));
    // Cargo desconhecido não soma.
    try tt.expectEqual(everyone_perms, base(pessoa(&.{.{ .id = 77, .perms = null }}), null));
}

test "permissões: dono e Administrador têm tudo, mesmo com o canal negando" {
    const nega: [1]types.Overwrite = .{.{ .id = guild, .deny = sv.view_channel }};
    const ch: Canal = .{ .kind = .text, .overwrites = &nega };
    var ps: Passos = .{};
    var dono = pessoa(&.{});
    dono.membro = 9;
    const r = noCanal(dono, ch, &ps);
    try tt.expectEqual(tudo, r.final);
    try tt.expectEqual(Tipo.dono, ps.itens[0].tipo);
    try tt.expectEqual(@as(usize, 1), ps.n);
    ps.n = 0;
    const ra = noCanal(pessoa(&.{ sil_cargo, adm_cargo }), ch, &ps);
    try tt.expectEqual(tudo, ra.canal);
    try tt.expectEqual(Tipo.admin, ps.itens[ps.n - 1].tipo);
    try tt.expectEqual(@as(?usize, ps.n - 1), decisivo(ps.slice(), sv.ban_members));
}

test "permissões: exceções do canal na ordem, cargos juntos e a pessoa por último" {
    // #staff: @everyone não vê; Moderação vê; Silenciados não manda; a pessoa 5 não reage.
    const ow = [_]types.Overwrite{
        .{ .id = 5, .member = true, .deny = sv.add_reactions },
        .{ .id = 30, .deny = sv.send_messages | sv.view_channel },
        .{ .id = 20, .allow = sv.view_channel },
        .{ .id = guild, .deny = sv.view_channel },
    };
    const ch: Canal = .{ .kind = .text, .overwrites = &ow };
    var ps: Passos = .{};
    const r = noCanal(pessoa(&.{ mod_cargo, sil_cargo }), ch, &ps);
    // Ver: o @everyone negou, o cargo de moderação permitiu (e vence o "nega" do outro cargo).
    try tt.expect(r.final & sv.view_channel != 0);
    // Enviar: negado pelos cargos (ninguém permite de volta).
    try tt.expect(r.final & sv.send_messages == 0);
    // Reagir: negado pela exceção da pessoa.
    try tt.expect(r.final & sv.add_reactions == 0);
    const tipos = [_]Tipo{ .everyone, .cargo, .cargo, .ow_everyone, .ow_cargos, .ow_membro, .sem_enviar };
    try tt.expectEqual(tipos.len, ps.n);
    for (tipos, ps.slice()) |t, p| try tt.expectEqual(t, p.tipo);
    try tt.expectEqual(Tipo.ow_cargos, ps.itens[decisivo(ps.slice(), sv.view_channel).?].tipo);
    try tt.expectEqual(Tipo.ow_cargos, ps.itens[decisivo(ps.slice(), sv.send_messages).?].tipo);
    try tt.expectEqual(Tipo.ow_membro, ps.itens[decisivo(ps.slice(), sv.add_reactions).?].tipo);
    // Sem enviar, os anexos e links caem pela regra implícita (o Store não aplica essa).
    try tt.expect(r.final & sv.attach_files == 0 and r.canal & sv.attach_files != 0);
    try tt.expectEqual(Tipo.sem_enviar, ps.itens[decisivo(ps.slice(), sv.attach_files).?].tipo);
    // Sem o cargo de moderação, a pessoa não vê: e aí nada vale.
    ps.n = 0;
    const r2 = noCanal(pessoa(&.{sil_cargo}), ch, &ps);
    try tt.expectEqual(@as(u64, 0), r2.final);
    try tt.expectEqual(Tipo.sem_ver, ps.itens[ps.n - 1].tipo);
    try tt.expectEqual(Tipo.ow_everyone, ps.itens[decisivo(ps.slice(), sv.view_channel).?].tipo);
}

test "permissões: categoria sincronizada, voz sem conectar e castigo" {
    const cat_ow = [_]types.Overwrite{ .{ .id = guild, .deny = sv.connect }, .{ .id = 20, .allow = sv.connect } };
    const ch_ow = [_]types.Overwrite{ .{ .id = 20, .allow = sv.connect }, .{ .id = guild, .deny = sv.connect } };
    const voz: Canal = .{ .kind = .voice, .overwrites = &ch_ow, .categoria = .{ .id = 3, .overwrites = &cat_ow } };
    var ps: Passos = .{};
    const r = noCanal(pessoa(&.{}), voz, &ps);
    try tt.expect(ps.itens[1].tipo == .categoria and ps.itens[1].sincronizado);
    // Sem Conectar num canal de voz: só o Ver sobra (o Store também aplica esta).
    try tt.expectEqual(sv.view_channel, r.canal);
    try tt.expectEqual(sv.view_channel, r.final);
    try tt.expectEqual(Tipo.voz_sem_conectar, ps.itens[decisivo(ps.slice(), sv.speak).?].tipo);
    try tt.expectEqual(Tipo.ow_everyone, ps.itens[decisivo(ps.slice(), sv.connect).?].tipo);
    // Com o cargo, conecta e fala.
    const rm = noCanal(pessoa(&.{mod_cargo}), voz, null);
    try tt.expect(rm.final & sv.speak != 0 and rm.final & sv.connect != 0);
    // Exceção diferente da categoria: não sincronizado.
    const solto: Canal = .{ .kind = .voice, .overwrites = cat_ow[0..1], .categoria = .{ .id = 3, .overwrites = &cat_ow } };
    ps.n = 0;
    _ = noCanal(pessoa(&.{}), solto, &ps);
    try tt.expect(!ps.itens[1].sincronizado);
    // De castigo: só ver e ler o histórico.
    var c = pessoa(&.{mod_cargo});
    c.castigo = true;
    ps.n = 0;
    const rc = noCanal(c, .{ .kind = .text, .overwrites = &.{} }, &ps);
    try tt.expectEqual(bits_de_castigo, rc.final);
    try tt.expectEqual(Tipo.castigo, ps.itens[decisivo(ps.slice(), sv.send_messages).?].tipo);
    // Castigo não pega o Administrador.
    c.cargos = &.{adm_cargo};
    try tt.expectEqual(tudo, noCanal(c, .{ .kind = .text, .overwrites = &.{} }, null).final);
}

test "permissões: sem os cargos do servidor, libera tudo" {
    var e = pessoa(&.{mod_cargo});
    e.everyone = null;
    var ps: Passos = .{};
    const r = noCanal(e, .{ .kind = .text, .overwrites = &.{} }, &ps);
    try tt.expectEqual(tudo, r.canal);
    try tt.expectEqual(Tipo.desconhecido, ps.itens[0].tipo);
    // No servidor, sem o @everyone conta só o que os cargos dão.
    try tt.expectEqual(sv.manage_messages | sv.kick_members, base(e, null));
}
