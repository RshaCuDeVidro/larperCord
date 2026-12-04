//! A mesa de sons do próprio Discord (docs.discord.food "Soundboard"): os sons padrão
//! (GET /soundboard-default-sounds) e os de cada servidor (op 31 e o SOUNDBOARD_SOUNDS,
//! GUILD_SOUNDBOARD_SOUND_*). Diferente da mesa de som do app (core/mesa_som.zig), que
//! toca para dentro do microfone: aqui um clique pede ao Discord
//! (POST /channels/{id}/send-soundboard-sound) e TODO mundo na call toca o som, cada um
//! no seu computador, quando chega o VOICE_CHANNEL_EFFECT_SEND com o `sound_id`.
//!
//! Regras (as do Discord): o som do próprio servidor e os padrão qualquer um com
//! USE_SOUNDBOARD usa; o de outro servidor só com Nitro e USE_EXTERNAL_SOUNDS. Quem manda
//! tem que estar na call e não pode estar mutado ou ensurdecido pelo servidor, nem na
//! plateia de um palco. Aqui: o som, quem pode tocar qual, a busca do seletor e o
//! corpo do pedido. Tudo puro e testado; a tela é ui/sons_discord.zig e quem toca é
//! net/sons_audio.zig.
const std = @import("std");
const types = @import("types.zig");
const VoiceFlags = @import("event.zig").VoiceFlags;
const Id = types.Id;

pub const bit = struct {
    pub const administrator: u64 = 1 << 3;
    pub const speak: u64 = 1 << 21;
    pub const use_soundboard: u64 = 1 << 42;
    pub const use_external_sounds: u64 = 1 << 45;
};

/// Um som. `guild` 0: um dos padrão do Discord. O nome (2 a 32 caracteres) e o emoji
/// ficam no lugar, sem alocar: a lista vem inteira de novo a cada atualização.
pub const Som = struct {
    id: Id,
    guild: Id = 0,
    nome_buf: [128]u8 = undefined,
    nome_len: u8 = 0,
    /// De 0 a 1 (o volume que quem subiu escolheu).
    volume: f32 = 1,
    emoji_id: Id = 0,
    emoji_buf: [32]u8 = undefined,
    emoji_len: u8 = 0,
    /// O servidor perdeu o nível de impulso que liberava este som.
    disponivel: bool = true,
    /// Quem subiu (0 = não veio).
    autor: Id = 0,

    pub fn nome(s: *const Som) []const u8 {
        return s.nome_buf[0..s.nome_len];
    }

    pub fn emoji(s: *const Som) []const u8 {
        return s.emoji_buf[0..s.emoji_len];
    }

    pub fn setNome(s: *Som, v: []const u8) void {
        const p = prefixo(v, s.nome_buf.len);
        @memcpy(s.nome_buf[0..p.len], p);
        s.nome_len = @intCast(p.len);
    }

    pub fn setEmoji(s: *Som, v: []const u8) void {
        const p = prefixo(v, s.emoji_buf.len);
        @memcpy(s.emoji_buf[0..p.len], p);
        s.emoji_len = @intCast(p.len);
    }
};

/// O começo de `s` que cabe em `max` bytes sem partir um caractere.
fn prefixo(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var i = max;
    while (i > 0 and (s[i] & 0xC0) == 0x80) i -= 1;
    return s[0..i];
}

/// Pode tocar este som agora, deste canal?
pub const Acesso = enum {
    pode,
    /// De outro servidor, sem Nitro: o Discord recusa.
    nitro,
    /// O servidor perdeu o recurso (nível de impulso).
    indisponivel,
    /// Sem USE_SOUNDBOARD no canal (ou USE_EXTERNAL_SOUNDS, para o de fora).
    sem_permissao,
};

fn tem(p: u64, b: u64) bool {
    return p & bit.administrator != 0 or p & b != 0;
}

/// `guild_canal`: o servidor da call; `premium`: a conta tem Nitro; `p`: as permissões no
/// canal da call.
pub fn acesso(s: *const Som, guild_canal: Id, premium: bool, p: u64) Acesso {
    if (!s.disponivel) return .indisponivel;
    if (!tem(p, bit.use_soundboard)) return .sem_permissao;
    if (s.guild == 0 or s.guild == guild_canal) return .pode;
    if (!premium) return .nitro;
    if (!tem(p, bit.use_external_sounds)) return .sem_permissao;
    return .pode;
}

/// Por que nada sai agora, mesmo com o som liberado (o Discord recusa os três).
pub const Bloqueio = enum { nenhum, fora_da_call, mudo_servidor, surdo, plateia };

pub fn bloqueio(na_call: bool, f: VoiceFlags) Bloqueio {
    if (!na_call) return .fora_da_call;
    if (f.suppress) return .plateia;
    if (f.deaf or f.self_deaf) return .surdo;
    if (f.mute) return .mudo_servidor;
    return .nenhum;
}

/// A busca do seletor: pedaço do nome, sem diferença de maiúscula (ASCII) e ignorando os
/// espaços das pontas. Vazio acha tudo.
pub fn combina(nome: []const u8, consulta_in: []const u8) bool {
    const q = std.mem.trim(u8, consulta_in, " ");
    if (q.len == 0) return true;
    if (q.len > nome.len) return false;
    var i: usize = 0;
    while (i + q.len <= nome.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(nome[i..][0..q.len], q)) return true;
    }
    return false;
}

/// Em que seção do seletor o som aparece.
pub const Secao = enum(u2) { padrao, este_servidor, outros };

pub fn secao(s: *const Som, guild_canal: Id) Secao {
    if (s.guild == 0) return .padrao;
    return if (s.guild == guild_canal) .este_servidor else .outros;
}

/// Os sons de uma seção, na ordem da lista, que passam na busca. `out` recebe índices.
pub fn filtrar(lista: []const Som, guild_canal: Id, sec: Secao, consulta: []const u8, out: []u32) []u32 {
    var n: usize = 0;
    for (lista, 0..) |*s, i| {
        if (n == out.len) break;
        if (secao(s, guild_canal) != sec) continue;
        if (!combina(s.nome(), consulta)) continue;
        out[n] = @intCast(i);
        n += 1;
    }
    return out[0..n];
}

/// POST /channels/{id}/send-soundboard-sound. Os padrão vão sem `source_guild_id`.
pub fn corpoTocar(buf: []u8, s: *const Som) ?[]const u8 {
    if (s.guild == 0) return std.fmt.bufPrint(buf, "{{\"sound_id\":\"{d}\"}}", .{s.id}) catch null;
    return std.fmt.bufPrint(buf, "{{\"sound_id\":\"{d}\",\"source_guild_id\":\"{d}\"}}", .{ s.id, s.guild }) catch null;
}

/// O arquivo do som no CDN (MP3 ou Ogg; quem toca descobre pelo começo).
pub fn cdnUrl(buf: []u8, id: Id) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "https://cdn.discordapp.com/soundboard-sounds/{d}", .{id}, 0) catch null;
}

/// O ganho com que o som toca aqui: o volume do som vezes o da pessoa (0 a 100%).
pub fn ganho(volume_som: f32, pct: u8) f32 {
    const v = if (std.math.isFinite(volume_som)) std.math.clamp(volume_som, 0, 1) else 1;
    return v * @as(f32, @floatFromInt(@min(pct, 100))) / 100;
}

/// Toca? Desligado nas Configurações, volume 0 ou ensurdecido: não.
pub fn toca(ligado: bool, pct: u8, surdo: bool) bool {
    return ligado and pct > 0 and !surdo;
}

/// Os sons que nós mesmos tocamos. O POST responde 204 e o Discord manda o
/// VOICE_CHANNEL_EFFECT_SEND para quem está na call, nós junto; quem toca aqui é o que
/// chegar primeiro, e o outro não toca de novo. Assim o som toca para nós mesmo que o
/// eco não venha (ou venha antes da resposta). Os de outra pessoa não passam por aqui.
pub const Proprios = struct {
    pub const Origem = enum(u1) { resposta, eco };
    const Item = struct { som: Id = 0, channel: Id = 0, at_ms: i64 = 0, origem: Origem = .resposta };
    const max = 8;
    /// Depois disso, a outra metade não vem mais (ou é outro clique).
    pub const janela_ms: i64 = 6000;

    itens: [max]Item = @splat(.{}),

    /// Chegou a resposta ou o eco do som `id_som` no canal `channel`. true: toca agora.
    pub fn chegou(p: *Proprios, id_som: Id, channel: Id, origem: Origem, now_ms: i64) bool {
        if (id_som == 0) return false;
        // A outra metade de um clique de antes (o mais velho primeiro): não toca de novo.
        var achou: ?usize = null;
        for (p.itens, 0..) |it, i| {
            if (it.som != id_som or it.channel != channel or it.origem == origem) continue;
            if (now_ms - it.at_ms > janela_ms or now_ms < it.at_ms) continue;
            if (achou == null or it.at_ms < p.itens[achou.?].at_ms) achou = i;
        }
        if (achou) |i| {
            p.itens[i] = .{};
            return false;
        }
        // Um clique novo: guarda, no lugar vazio ou no mais velho.
        var lugar: usize = 0;
        for (p.itens, 0..) |it, i| {
            if (it.som == 0 or now_ms - it.at_ms > janela_ms) {
                lugar = i;
                break;
            }
            if (it.at_ms < p.itens[lugar].at_ms) lugar = i;
        }
        p.itens[lugar] = .{ .som = id_som, .channel = channel, .at_ms = now_ms, .origem = origem };
        return true;
    }
};

/// Os sons do Discord duram até 5,2 s; com folga, por um arquivo estranho.
pub const max_ms: u32 = 10_000;
/// E pesam até 512 KiB.
pub const max_bytes: usize = 1 << 20;

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

fn som(id: Id, guild: Id, nome: []const u8) Som {
    var s: Som = .{ .id = id, .guild = guild };
    s.setNome(nome);
    return s;
}

test "sons do discord: quem pode tocar qual som" {
    const p = bit.use_soundboard;
    const padrao = som(1, 0, "quack");
    const daqui = som(10, 500, "buzina");
    const de_fora = som(20, 600, "risada");
    try t.expectEqual(Acesso.pode, acesso(&padrao, 500, false, p));
    try t.expectEqual(Acesso.pode, acesso(&daqui, 500, false, p));
    try t.expectEqual(Acesso.nitro, acesso(&de_fora, 500, false, p));
    try t.expectEqual(Acesso.sem_permissao, acesso(&de_fora, 500, true, p));
    try t.expectEqual(Acesso.pode, acesso(&de_fora, 500, true, p | bit.use_external_sounds));
    try t.expectEqual(Acesso.sem_permissao, acesso(&padrao, 500, true, 0));
    try t.expectEqual(Acesso.pode, acesso(&de_fora, 500, true, bit.administrator));
    var sem = daqui;
    sem.disponivel = false;
    try t.expectEqual(Acesso.indisponivel, acesso(&sem, 500, true, p));
}

test "sons do discord: mudo, surdo e plateia não mandam" {
    try t.expectEqual(Bloqueio.fora_da_call, bloqueio(false, .{}));
    try t.expectEqual(Bloqueio.nenhum, bloqueio(true, .{}));
    // Mudo por conta própria pode (o som não sai do microfone).
    try t.expectEqual(Bloqueio.nenhum, bloqueio(true, .{ .self_mute = true }));
    try t.expectEqual(Bloqueio.mudo_servidor, bloqueio(true, .{ .mute = true }));
    try t.expectEqual(Bloqueio.surdo, bloqueio(true, .{ .self_deaf = true }));
    try t.expectEqual(Bloqueio.surdo, bloqueio(true, .{ .deaf = true }));
    try t.expectEqual(Bloqueio.plateia, bloqueio(true, .{ .suppress = true, .hand = true }));
}

test "sons do discord: as seções e a busca do seletor" {
    const lista = [_]Som{ som(1, 0, "quack"), som(2, 0, "airhorn"), som(10, 500, "Buzina"), som(11, 500, "ba dum tss"), som(20, 600, "buzina gigante"), som(21, 700, "palmas") };
    var out: [8]u32 = undefined;
    try t.expectEqualSlices(u32, &.{ 0, 1 }, filtrar(&lista, 500, .padrao, "", &out));
    try t.expectEqualSlices(u32, &.{ 2, 3 }, filtrar(&lista, 500, .este_servidor, " ", &out));
    try t.expectEqualSlices(u32, &.{ 4, 5 }, filtrar(&lista, 500, .outros, "", &out));
    try t.expectEqualSlices(u32, &.{2}, filtrar(&lista, 500, .este_servidor, "buz", &out));
    try t.expectEqualSlices(u32, &.{4}, filtrar(&lista, 500, .outros, "BUZINA", &out));
    try t.expectEqualSlices(u32, &.{}, filtrar(&lista, 500, .padrao, "buzina", &out));
    // Outro servidor na call: a ordem das seções muda junto.
    try t.expectEqualSlices(u32, &.{5}, filtrar(&lista, 700, .este_servidor, "", &out));
    var um: [1]u32 = undefined;
    try t.expectEqual(@as(usize, 1), filtrar(&lista, 500, .outros, "", &um).len);
    try t.expect(combina("ba dum tss", "DUM"));
    try t.expect(!combina("ab", "abc"));
}

test "sons do discord: corpo do pedido, CDN e ganho" {
    var b: [96]u8 = undefined;
    const padrao = som(3, 0, "cricket");
    const daqui = som(1234, 99, "x");
    try t.expectEqualStrings("{\"sound_id\":\"3\"}", corpoTocar(&b, &padrao).?);
    try t.expectEqualStrings("{\"sound_id\":\"1234\",\"source_guild_id\":\"99\"}", corpoTocar(&b, &daqui).?);
    try t.expectEqualStrings("https://cdn.discordapp.com/soundboard-sounds/1234", cdnUrl(&b, 1234).?);
    try t.expectApproxEqAbs(@as(f32, 0.5), ganho(1, 50), 0.0001);
    try t.expectApproxEqAbs(@as(f32, 0.25), ganho(0.5, 50), 0.0001);
    try t.expectApproxEqAbs(@as(f32, 1), ganho(3, 200), 0.0001);
    try t.expectApproxEqAbs(@as(f32, 1), ganho(std.math.nan(f32), 100), 0.0001);
    try t.expect(toca(true, 1, false));
    try t.expect(!toca(true, 0, false));
    try t.expect(!toca(false, 100, false));
    try t.expect(!toca(true, 100, true));
}

test "sons do discord: nome longo não parte um caractere" {
    var s: Som = .{ .id = 1 };
    var long: [140]u8 = undefined;
    var i: usize = 0;
    while (i + 2 <= long.len) : (i += 2) @memcpy(long[i..][0..2], "ç");
    s.setNome(&long);
    try t.expect(s.nome().len <= 128);
    try t.expect(std.unicode.utf8ValidateSlice(s.nome()));
    s.setEmoji("🔥");
    try t.expectEqualStrings("🔥", s.emoji());
}

test "sons do discord: o nosso som toca uma vez, venha o eco antes ou depois da resposta" {
    var p: Proprios = .{};
    // Resposta e depois o eco: toca na resposta.
    try t.expect(p.chegou(1, 50, .resposta, 1000));
    try t.expect(!p.chegou(1, 50, .eco, 1200));
    // O eco antes da resposta: toca no eco.
    try t.expect(p.chegou(2, 50, .eco, 2000));
    try t.expect(!p.chegou(2, 50, .resposta, 2050));
    // Sem eco nenhum (o Discord não mandou): cada clique toca na resposta.
    try t.expect(p.chegou(3, 50, .resposta, 3000));
    try t.expect(p.chegou(3, 50, .resposta, 3500));
    // Dois cliques seguidos e os dois ecos depois: um para cada.
    try t.expect(!p.chegou(3, 50, .eco, 3600));
    try t.expect(!p.chegou(3, 50, .eco, 3700));
    try t.expect(p.chegou(3, 50, .eco, 3800));
    // Outro canal ou outro som não é a outra metade.
    try t.expect(p.chegou(4, 50, .resposta, 4000));
    try t.expect(p.chegou(4, 60, .eco, 4100));
    try t.expect(p.chegou(5, 50, .eco, 4200));
    // Passou da janela: é outro clique.
    try t.expect(p.chegou(6, 50, .resposta, 5000));
    try t.expect(p.chegou(6, 50, .eco, 5000 + Proprios.janela_ms + 1));
    // Sem som, nada.
    try t.expect(!p.chegou(0, 50, .eco, 9000));
    // Muitos cliques sem eco não estouram: o mais velho dá lugar.
    for (0..20) |i| try t.expect(p.chegou(100 + i, 50, .resposta, 10_000 + @as(i64, @intCast(i))));
    try t.expect(!p.chegou(119, 50, .eco, 10_100));
}
