//! Antes de um link sair para o navegador: o texto de um link mascarado (`[texto](url)`)
//! pode mostrar um endereço e levar a outro, que é o golpe mais comum no Discord, e os
//! cartões de bots e de links levam para onde o bot quiser. Nesses casos o app pergunta
//! antes, com o endereço de verdade à vista (ui/link_confirm.zig), como o "Saindo do
//! Discord" do app oficial. O link sem máscara (o texto é o próprio endereço) abre como
//! sempre, e os domínios do próprio Discord nunca perguntam. "Confiar neste domínio" fica
//! nas configurações (`trusted_domains`: os domínios separados por espaço, o mais novo
//! primeiro). Sem dependências: testado no `zig build test`.
const std = @import("std");

/// O host de um endereço http(s), como o navegador vai entender: depois do `usuário@`
/// (`https://discord.com@golpe.io/` leva a golpe.io), sem a porta e antes do caminho
/// (a `\` conta como `/` no navegador). Vazio = não é http(s) ou não tem host.
pub fn host(url: []const u8) []const u8 {
    const rest = if (std.ascii.startsWithIgnoreCase(url, "https://"))
        url["https://".len..]
    else if (std.ascii.startsWithIgnoreCase(url, "http://"))
        url["http://".len..]
    else
        return "";
    const end = std.mem.indexOfAny(u8, rest, "/?#\\") orelse rest.len;
    var auth = rest[0..end];
    if (std.mem.lastIndexOfScalar(u8, auth, '@')) |at| auth = auth[at + 1 ..];
    // [::1]:8080: o colchete inteiro é o host.
    if (auth.len > 0 and auth[0] == '[') {
        const close = std.mem.indexOfScalar(u8, auth, ']') orelse return auth;
        return auth[0 .. close + 1];
    }
    if (std.mem.indexOfScalar(u8, auth, ':')) |colon| auth = auth[0..colon];
    // "exemplo.com." é o mesmo host.
    return std.mem.trimEnd(u8, auth, ".");
}

/// Os domínios do próprio Discord (e os subdomínios deles): nunca perguntam.
const discord = [_][]const u8{ "discord.com", "discordapp.com", "discord.gg", "discord.media", "discordapp.net", "discord.new", "discord.gift", "discord.dev", "discord.co", "discordstatus.com" };

/// `h` é `dominio` ou um subdomínio dele (sem diferenciar maiúsculas).
fn under(h: []const u8, dominio: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(h, dominio)) return true;
    return h.len > dominio.len and h[h.len - dominio.len - 1] == '.' and std.ascii.endsWithIgnoreCase(h, dominio);
}

pub fn doDiscord(h: []const u8) bool {
    for (discord) |dm| if (under(h, dm)) return true;
    return false;
}

/// Tira o que não muda o destino para comparar o texto com o endereço: espaços e `<>` nas
/// pontas, o `http://` ou `https://` e a barra do fim.
fn normal(s_in: []const u8) []const u8 {
    var s = std.mem.trim(u8, s_in, " \t\r\n");
    if (s.len >= 2 and s[0] == '<' and s[s.len - 1] == '>') s = s[1 .. s.len - 1];
    if (std.ascii.startsWithIgnoreCase(s, "https://")) s = s["https://".len..] else if (std.ascii.startsWithIgnoreCase(s, "http://")) s = s["http://".len..];
    return std.mem.trimEnd(u8, s, "/");
}

/// O texto que aparece leva a outro lugar que não o que ele mostra?
pub fn mascarado(texto: []const u8, alvo: []const u8) bool {
    return !std.ascii.eqlIgnoreCase(normal(texto), normal(alvo));
}

/// `h` está na lista de confiança (domínios separados por espaço; só o host exato, como
/// no app oficial).
pub fn confiavel(lista: []const u8, h: []const u8) bool {
    if (h.len == 0) return false;
    var it = std.mem.tokenizeScalar(u8, lista, ' ');
    while (it.next()) |d| if (std.ascii.eqlIgnoreCase(d, h)) return true;
    return false;
}

/// Perguntar antes de abrir `alvo`? `texto` é o que aparecia (igual a `alvo` num link
/// sem máscara); `de_cartao`: veio de um cartão (embed) de bot ou de link.
pub fn perguntar(texto: []const u8, alvo: []const u8, de_cartao: bool, lista: []const u8) bool {
    const h = host(alvo);
    if (h.len == 0) return false; // Nem é http(s): o app não abre mesmo.
    if (doDiscord(h) or confiavel(lista, h)) return false;
    return de_cartao or mascarado(texto, alvo);
}

/// A lista com `h` na frente (em minúsculas, sem repetir); os mais velhos saem do fim até
/// caber em `buf`. Um host que nem sozinho cabe não entra.
pub fn comConfiavel(buf: []u8, lista: []const u8, h: []const u8) []const u8 {
    if (h.len == 0 or h.len > buf.len) return trimTo(buf, lista);
    var n: usize = 0;
    for (h) |ch| {
        buf[n] = std.ascii.toLower(ch);
        n += 1;
    }
    var it = std.mem.tokenizeScalar(u8, lista, ' ');
    while (it.next()) |d| {
        if (std.ascii.eqlIgnoreCase(d, h)) continue;
        if (n + 1 + d.len > buf.len) break;
        buf[n] = ' ';
        @memcpy(buf[n + 1 ..][0..d.len], d);
        n += 1 + d.len;
    }
    return buf[0..n];
}

fn trimTo(buf: []u8, lista: []const u8) []const u8 {
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, lista, ' ');
    while (it.next()) |d| {
        const sep: usize = if (n > 0) 1 else 0;
        if (n + sep + d.len > buf.len) break;
        if (sep == 1) buf[n] = ' ';
        @memcpy(buf[n + sep ..][0..d.len], d);
        n += sep + d.len;
    }
    return buf[0..n];
}

const t = std.testing;

test "link seguro: o host que o navegador vai abrir" {
    try t.expectEqualStrings("exemplo.com", host("https://exemplo.com/a?b#c"));
    try t.expectEqualStrings("EXEMPLO.com", host("HTTP://EXEMPLO.com"));
    try t.expectEqualStrings("golpe.io", host("https://discord.com@golpe.io/login"));
    try t.expectEqualStrings("golpe.io", host("https://user:senha@golpe.io:8443/"));
    try t.expectEqualStrings("golpe.io", host("https://golpe.io\\@discord.com"));
    try t.expectEqualStrings("exemplo.com", host("https://exemplo.com./x"));
    try t.expectEqualStrings("[::1]", host("http://[::1]:8080/x"));
    try t.expectEqualStrings("", host("javascript:alert(1)"));
    try t.expectEqualStrings("", host("file:///etc/passwd"));
}

test "link seguro: os domínios do Discord nunca perguntam" {
    try t.expect(doDiscord("discord.com"));
    try t.expect(doDiscord("ptb.discord.com"));
    try t.expect(doDiscord("cdn.discordapp.com"));
    try t.expect(doDiscord("media.discordapp.net"));
    try t.expect(doDiscord("DISCORD.GG"));
    try t.expect(!doDiscord("discord.com.golpe.io"));
    try t.expect(!doDiscord("discordgift.com"));
    try t.expect(!doDiscord("notdiscord.com"));
    try t.expect(!doDiscord("discord-nitro.gift"));
}

test "link seguro: máscara, cartão, Discord e confiança" {
    // Sem máscara: abre como sempre.
    try t.expect(!perguntar("https://exemplo.com/x", "https://exemplo.com/x", false, ""));
    try t.expect(!perguntar("<https://exemplo.com/>", "https://exemplo.com", false, ""));
    // O texto mostra o mesmo endereço sem o https://: não engana.
    try t.expect(!perguntar("exemplo.com/x", "https://exemplo.com/x", false, ""));
    // Mostra um, leva a outro.
    try t.expect(perguntar("discord.com/nitro", "https://golpe.io/nitro", false, ""));
    try t.expect(perguntar("clique aqui", "https://golpe.io", false, ""));
    try t.expect(perguntar("https://discord.com@golpe.io", "https://discord.com@golpe.io", true, ""));
    // De um cartão: pergunta mesmo sem máscara.
    try t.expect(perguntar("https://exemplo.com", "https://exemplo.com", true, ""));
    // O Discord e os domínios de confiança não perguntam.
    try t.expect(!perguntar("presente", "https://discord.gift/abc", false, ""));
    try t.expect(!perguntar("veja", "https://github.com/x", true, "exemplo.com github.com"));
    try t.expect(perguntar("veja", "https://gist.github.com/x", true, "github.com"));
    // Nem é http(s): o app não abre, não tem o que perguntar.
    try t.expect(!perguntar("oi", "javascript:alert(1)", false, ""));
}

test "link seguro: a lista de confiança, o mais novo primeiro e sem repetir" {
    var buf: [32]u8 = undefined;
    try t.expectEqualStrings("a.com", comConfiavel(&buf, "", "A.com"));
    try t.expectEqualStrings("b.com a.com", comConfiavel(&buf, "a.com", "b.com"));
    try t.expectEqualStrings("a.com b.com", comConfiavel(&buf, "b.com a.com", "a.com"));
    // Cheia: o mais velho sai.
    try t.expectEqualStrings("novo.com 1234567890.com", comConfiavel(&buf, "1234567890.com velho.com", "novo.com"));
    try t.expect(confiavel("a.com b.com", "B.COM"));
    try t.expect(!confiavel("a.com b.com", "c.com"));
    try t.expect(!confiavel("", ""));
}
