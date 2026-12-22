//! A prévia de um link de mensagem do Discord (`discord.com/channels/G/C/M`, também
//! canary., ptb. e discordapp.com): embaixo da mensagem que tem o link, um cartão com quem
//! escreveu, o começo do texto, os anexos e o canal (ui/link_mensagem.zig desenha). A
//! mensagem vem do Store quando o app já tem; senão é pedida ao Discord só quando o cartão
//! aparece na tela, no máximo `Ritmo.max` por segundo, uma vez por sessão.
//!
//! Aqui fica o que não depende da tela: qual link vira cartão, o ritmo dos pedidos, qual
//! mensagem da resposta é a do link e quando um pedido que falhou pode sair de novo
//! (testados no `zig build test`). A rede é net/extras_net.zig (`GET
//! /channels/{id}/messages?around={id}&limit=1`, o caminho do cliente oficial para uma
//! mensagem só).
const std = @import("std");
const types = @import("types.zig");
const links = @import("links.zig");
const j = @import("../net/jsonx.zig");
const Id = types.Id;
const Value = std.json.Value;

/// Até quantos cartões por mensagem (os outros links ficam só no texto).
pub const max_cartoes = 3;

/// O link de uma mensagem que vira cartão: com a mensagem (o link só do canal não vira),
/// de um servidor ou de `@me` (guild 0), e o de uma thread aponta para a própria thread.
pub fn alvo(url: []const u8) ?links.MessageLink {
    const l = links.parseMessage(url) orelse return null;
    if (l.message == 0) return null;
    return l;
}

/// Quantos pedidos saem por janela de tempo: o resto espera a vez (o cartão fica em
/// "carregando" e pede de novo no próximo quadro).
pub const Ritmo = struct {
    pub const max = 3;
    pub const janela_ms: i64 = 1000;
    /// Quando saiu cada um dos últimos `max` pedidos (0 = nenhum), em volta.
    saidas: [max]i64 = @splat(0),
    prox: usize = 0,

    /// Pode sair um agora? Se pode, já conta.
    pub fn tenta(r: *Ritmo, now_ms: i64) bool {
        const velho = r.saidas[r.prox];
        if (velho != 0 and now_ms - velho < janela_ms) return false;
        r.saidas[r.prox] = now_ms;
        r.prox = (r.prox + 1) % max;
        return true;
    }

    /// Quando o próximo pode sair (para acordar a tela nessa hora).
    pub fn livre(r: *const Ritmo, now_ms: i64) i64 {
        const velho = r.saidas[r.prox];
        if (velho == 0) return now_ms;
        return @max(now_ms, velho + janela_ms);
    }
};

/// Como ficou o pedido de uma mensagem.
pub const Estado = enum {
    /// Pedido (ou esperando a vez de pedir).
    carregando,
    ok,
    /// O Discord disse que não existe ou que não dá para ver (404, 403, outra mensagem no
    /// lugar): fica assim a sessão inteira.
    indisponivel,
    /// Sem resposta (rede, 5xx): aparece como indisponível, e pode ser pedido de novo
    /// depois de `repetir_ms`.
    falhou,
};

pub const repetir_ms: i64 = 60_000;

/// Um pedido que falhou volta a sair quando o cartão aparece de novo, passado um tempo.
pub fn deveRepetir(e: Estado, desde_ms: i64, now_ms: i64) bool {
    return e == .falhou and now_ms - desde_ms >= repetir_ms;
}

/// Na resposta do `around=` (uma lista), a mensagem do link: só a que tem o mesmo ID. Uma
/// apagada não vem, e no lugar dela vem a vizinha: aí é null (indisponível).
pub fn escolher(v: Value, id: Id) ?Value {
    for (j.array(v)) |m| if (j.id(j.get(m, "id")) == id) return m;
    return null;
}

/// A mensagem que a rede montou (tudo no `gpa`), quando o cartão não precisa mais dela.
pub fn freeMensagem(gpa: std.mem.Allocator, m: types.Message) void {
    gpa.free(m.content);
    gpa.free(m.raw);
    types.freeUso(gpa, m.uso);
    if (m.mention_roles.len > 0) gpa.free(m.mention_roles);
    types.freeAttachments(gpa, m.attachments);
    types.freeEmbeds(gpa, m.embeds);
}

/// Quantos anexos de verdade a mensagem tem (as imagens de links não contam).
pub fn anexos(m: *const types.Message) usize {
    var n: usize = 0;
    for (m.attachments) |a| if (!a.embed) {
        n += 1;
    };
    return n;
}

/// A miniatura do cartão: a primeira imagem anexada que pode aparecer (nem spoiler nem
/// conteúdo sensível; vídeo mostra o quadro que o proxy dá). null = só a contagem.
pub fn miniatura(m: *const types.Message) ?*const types.Attachment {
    for (m.attachments) |*a| {
        if (a.embed or a.spoiler or a.sensitive or a.voice or a.audio) continue;
        if (a.width == 0 or a.height == 0) continue;
        return a;
    }
    return null;
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

fn expectAlvo(url: []const u8, guild: Id, channel: Id, message: Id) !void {
    const l = alvo(url) orelse {
        std.debug.print("deveria virar cartão: {s}\n", .{url});
        return error.SemAlvo;
    };
    try t.expectEqual(guild, l.guild);
    try t.expectEqual(channel, l.channel);
    try t.expectEqual(message, l.message);
}

test "link de mensagem: todos os hosts e formas viram cartão" {
    try expectAlvo("https://discord.com/channels/123/456/789", 123, 456, 789);
    try expectAlvo("https://canary.discord.com/channels/123/456/789", 123, 456, 789);
    try expectAlvo("https://ptb.discord.com/channels/123/456/789", 123, 456, 789);
    try expectAlvo("https://www.discord.com/channels/1/2/3", 1, 2, 3);
    try expectAlvo("https://discordapp.com/channels/1/2/3", 1, 2, 3);
    try expectAlvo("https://canary.discordapp.com/channels/1/2/3", 1, 2, 3);
    try expectAlvo("https://ptb.discordapp.com/channels/1/2/3", 1, 2, 3);
    try expectAlvo("http://discord.com/channels/1/2/3", 1, 2, 3);
    try expectAlvo("HTTPS://Discord.COM/channels/1/2/3", 1, 2, 3);
    // A barra do fim, a query e a âncora não mudam nada.
    try expectAlvo("https://discord.com/channels/1/2/3/", 1, 2, 3);
    try expectAlvo("https://discord.com/channels/1/2/3?utm=x", 1, 2, 3);
    try expectAlvo("https://discord.com/channels/1/2/3#fim", 1, 2, 3);
    // IDs do tamanho de verdade.
    try expectAlvo("https://discord.com/channels/1180311553291436032/1180311553794744340/1184000017346515014", 1180311553291436032, 1180311553794744340, 1184000017346515014);
}

test "link de mensagem: @me (DM e grupo) e thread" {
    try expectAlvo("https://discord.com/channels/@me/55/66", 0, 55, 66);
    try expectAlvo("https://canary.discord.com/channels/@me/55/66", 0, 55, 66);
    // A thread: o cartão é da mensagem dentro dela.
    try expectAlvo("https://discord.com/channels/1/2/threads/3/4", 1, 3, 4);
}

test "link de mensagem: lixo e links sem mensagem não viram cartão" {
    for ([_][]const u8{
        // Só o canal, só o servidor, só @me.
        "https://discord.com/channels/1/2",
        "https://discord.com/channels/1/2/",
        "https://discord.com/channels/1",
        "https://discord.com/channels/@me",
        "https://discord.com/channels/@me/55",
        "https://discord.com/channels/1/2/threads/3",
        // Partes a mais, IDs que não são números, zero, grande demais.
        "https://discord.com/channels/1/2/3/4",
        "https://discord.com/channels/1/2/abc",
        "https://discord.com/channels/x/2/3",
        "https://discord.com/channels/1/2/0",
        "https://discord.com/channels/1/2/-3",
        "https://discord.com/channels/1/2/99999999999999999999999",
        "https://discord.com/channels/@you/2/3",
        "https://discord.com/channels/@me/2/threads/3/4",
        // Outro host, host de mentira, sem esquema.
        "https://discord.com.evil.io/channels/1/2/3",
        "https://evil.io/discord.com/channels/1/2/3",
        "https://notdiscord.com/channels/1/2/3",
        "https://discord.gg/channels/1/2/3",
        "discord.com/channels/1/2/3",
        "ftp://discord.com/channels/1/2/3",
        "discord://-/channels/1/2/3",
        // Outras páginas do Discord.
        "https://discord.com/invite/abc",
        "https://discord.com/users/1",
        "https://discord.com/store",
        "",
        "https://",
    }) |url| {
        if (alvo(url) != null) {
            std.debug.print("não deveria virar cartão: {s}\n", .{url});
            return error.Aceitou;
        }
    }
}

test "ritmo dos pedidos: no máximo 3 por segundo, e quando o próximo pode sair" {
    var r: Ritmo = .{};
    try t.expectEqual(@as(i64, 1000), r.livre(1000));
    try t.expect(r.tenta(1000));
    try t.expect(r.tenta(1100));
    try t.expect(r.tenta(1200));
    // O quarto espera o primeiro fazer um segundo.
    try t.expect(!r.tenta(1300));
    try t.expectEqual(@as(i64, 2000), r.livre(1300));
    try t.expect(!r.tenta(1999));
    try t.expect(r.tenta(2000));
    // Agora o mais velho é o de 1100.
    try t.expectEqual(@as(i64, 2100), r.livre(2000));
    try t.expect(!r.tenta(2050));
    try t.expect(r.tenta(2100));
    try t.expect(r.tenta(2200));
    try t.expect(!r.tenta(2201));
}

test "pedido que falhou sai de novo só depois de um minuto; indisponível, nunca" {
    try t.expect(!deveRepetir(.falhou, 1000, 1000 + repetir_ms - 1));
    try t.expect(deveRepetir(.falhou, 1000, 1000 + repetir_ms));
    try t.expect(!deveRepetir(.indisponivel, 0, 10 * repetir_ms));
    try t.expect(!deveRepetir(.ok, 0, 10 * repetir_ms));
    try t.expect(!deveRepetir(.carregando, 0, 10 * repetir_ms));
}

test "resposta do around: só a mensagem com o mesmo ID" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const achou = try std.json.parseFromSliceLeaky(Value, a, "[{\"id\":\"9\",\"content\":\"depois\"},{\"id\":\"8\",\"content\":\"essa\"},{\"id\":\"7\"}]", .{});
    const m = escolher(achou, 8) orelse return error.NaoAchou;
    try t.expectEqualStrings("essa", j.str(j.get(m, "content")).?);
    // Apagada: o Discord manda a vizinha.
    const vizinha = try std.json.parseFromSliceLeaky(Value, a, "[{\"id\":\"9\",\"content\":\"outra\"}]", .{});
    try t.expect(escolher(vizinha, 8) == null);
    const vazia = try std.json.parseFromSliceLeaky(Value, a, "[]", .{});
    try t.expect(escolher(vazia, 8) == null);
    // Um erro no lugar da lista.
    const erro = try std.json.parseFromSliceLeaky(Value, a, "{\"message\":\"Unknown Channel\",\"code\":10003}", .{});
    try t.expect(escolher(erro, 8) == null);
}

test "anexos e miniatura do cartão: spoiler, sensível e imagem de link ficam de fora" {
    const atts = [_]types.Attachment{
        .{ .url = "https://x/link.png", .filename = "link.png", .width = 10, .height = 10, .embed = true },
        .{ .url = "https://x/s.png", .filename = "SPOILER_s.png", .width = 10, .height = 10, .spoiler = true },
        .{ .url = "https://x/a.txt", .filename = "a.txt" },
        .{ .url = "https://x/b.png", .filename = "b.png", .width = 20, .height = 30 },
    };
    const m: types.Message = .{ .id = 1, .channel = 2, .author = 3, .timestamp = 0, .content = "", .attachments = &atts };
    try t.expectEqual(@as(usize, 3), anexos(&m));
    try t.expectEqualStrings("b.png", miniatura(&m).?.filename);
    const so_texto: types.Message = .{ .id = 1, .channel = 2, .author = 3, .timestamp = 0, .content = "", .attachments = atts[0..3] };
    try t.expect(miniatura(&so_texto) == null);
}
