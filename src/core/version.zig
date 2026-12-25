//! A versão do app e o que dá para decidir sem rede sobre uma atualização:
//! comparar versões, achar a última no endereço do github.com e o endereço de cada
//! arquivo dela, ler o SHA256SUMS e conferir a assinatura dele (e a versão escrita
//! dentro dele, desde a 0.8.1).
const std = @import("std");

pub const number = "0.8.5";

/// Chave pública das versões publicadas. A privada não está no repositório:
/// uma atualização que não foi assinada com ela não é instalada.
pub const release_key_hex = "44f1bace054778757bc3f1eceb750bbfa9491b98f9c049063df080f971c3b229";

/// Onde as versões são publicadas. A atualização só pede endereços do github.com, sem a API
/// (api.github.com): sem login, ela aceita 60 pedidos por hora por IP, e atrás de um IP
/// dividido por muita gente (CGNAT, faculdade, VPN) a verificação dava 403.
pub const repo_url = "https://github.com/RshaCuDeVidro/larperCord";
/// Responde com um redirecionamento para a página da última versão
/// (`.../releases/tag/v0.8.4`): a tag sai do Location, sem abrir a página.
pub const latest_url = repo_url ++ "/releases/latest";

/// A tag mais longa que a atualização aceita (e guarda: net/updater.zig `Status`).
pub const max_tag = 32;

/// Para onde o `releases/latest` mandou.
pub const Destino = union(enum) {
    /// A tag da última versão publicada.
    tag: []const u8,
    /// O repositório mudou de nome ou de dono (o GitHub manda com um 301 para o
    /// `releases/latest` do endereço novo): o mesmo pedido, lá.
    outro: []const u8,
    /// Nenhuma versão publicada (o GitHub manda para a lista de releases) ou um endereço que
    /// não é o de uma versão.
    nenhum,
};

/// Lê o Location da resposta do `releases/latest`. Só um endereço https do github.com, com
/// cada pedaço sem nada para codificar: a tag vira parte do endereço dos arquivos.
pub fn destino(location: []const u8) Destino {
    const host = "https://github.com/";
    if (!std.mem.startsWith(u8, location, host)) return .nenhum;
    const fim = std.mem.indexOfAny(u8, location, "?#") orelse location.len;
    var partes = std.mem.splitScalar(u8, location[host.len..fim], '/');
    const dono = partes.next() orelse return .nenhum;
    const repo = partes.next() orelse return .nenhum;
    if (!nomeSeguro(dono, 100) or !nomeSeguro(repo, 100)) return .nenhum;
    if (!std.mem.eql(u8, partes.next() orelse return .nenhum, "releases")) return .nenhum;
    const tipo = partes.next() orelse return .nenhum;
    if (std.mem.eql(u8, tipo, "latest")) {
        return if (partes.next() == null) .{ .outro = location[0..fim] } else .nenhum;
    }
    if (!std.mem.eql(u8, tipo, "tag")) return .nenhum;
    const tag = partes.next() orelse return .nenhum;
    if (partes.next() != null or !nomeSeguro(tag, max_tag)) return .nenhum;
    return .{ .tag = tag };
}

/// Um pedaço de endereço que vai como está: letras, números, `.`, `_` e `-`, começando com
/// letra ou número (nada de `.` nem `..`).
fn nomeSeguro(s: []const u8, max: usize) bool {
    if (s.len == 0 or s.len > max or !std.ascii.isAlphanumeric(s[0])) return false;
    for (s) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '_' or ch == '-')) return false;
    return true;
}

/// O endereço do arquivo `asset` da versão `tag`, o mesmo que a API dava em
/// `browser_download_url` (o GitHub redireciona para onde o arquivo está guardado).
/// null: tag vazia ou com algo que não vai num endereço.
pub fn assetUrl(buf: []u8, tag: []const u8, asset: []const u8) ?[:0]const u8 {
    if (!nomeSeguro(tag, max_tag) or !nomeSeguro(asset, 128)) return null;
    return std.fmt.bufPrintSentinel(buf, repo_url ++ "/releases/download/{s}/{s}", .{ tag, asset }, 0) catch null;
}

const Triple = struct { major: u32, minor: u32, patch: u32 };

fn parse(tag_in: []const u8) ?Triple {
    const tag = if (tag_in.len > 0 and tag_in[0] == 'v') tag_in[1..] else tag_in;
    var it = std.mem.splitScalar(u8, tag, '.');
    const a = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    const b = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    const p = it.next() orelse "0";
    const c = std.fmt.parseInt(u32, p, 10) catch return null;
    if (it.next() != null) return null;
    return .{ .major = a, .minor = b, .patch = c };
}

/// Dá para ler como versão ("0.8.1", "v0.8")?
pub fn valid(tag: []const u8) bool {
    return parse(tag) != null;
}

/// `tag` é mais nova que `current`? Versão que não dá para ler nunca é.
pub fn newer(tag: []const u8, current: []const u8) bool {
    const t = parse(tag) orelse return false;
    const n = parse(current) orelse return false;
    if (t.major != n.major) return t.major > n.major;
    if (t.minor != n.minor) return t.minor > n.minor;
    return t.patch > n.patch;
}

/// As duas são a mesma versão ("v0.8.1" e "0.8.1", "0.9" e "0.9.0")?
pub fn same(a: []const u8, b: []const u8) bool {
    const x = parse(a) orelse return false;
    const y = parse(b) orelse return false;
    return x.major == y.major and x.minor == y.minor and x.patch == y.patch;
}

/// A primeira linha do SHA256SUMS desde a 0.8.1 (tools/release.sh): `# larperCord 0.8.1`.
/// Fica dentro do que a assinatura cobre, e as versões de antes (0.6.7 a 0.8.0) pulam a
/// linha ao procurar um hash (`sumFor` só aceita uma linha que começa com 64 dígitos), como
/// o `sha256sum -c`, que pula linhas que começam com #.
pub const signed_prefix = "# larperCord ";

/// A versão escrita no SHA256SUMS (null = a linha não está lá).
pub fn signedVersion(sums: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeAny(u8, sums, "\r\n");
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, signed_prefix)) return std.mem.trim(u8, line[signed_prefix.len..], " \t");
    }
    return null;
}

pub const Signed = enum { ok, missing, mismatch, not_newer };

/// Antes de baixar qualquer arquivo de uma atualização (com a assinatura já conferida): a
/// versão assinada tem que ser a da release que o GitHub diz (`tag`) e mais nova que esta.
/// Uma release velha, assinada de verdade, republicada com outra tag (ou como a última)
/// não volta o app para trás.
pub fn checkSigned(sums: []const u8, tag: []const u8, current: []const u8) Signed {
    const v = signedVersion(sums) orelse return .missing;
    if (!same(v, tag)) return .mismatch;
    if (!newer(v, current)) return .not_newer;
    return .ok;
}

/// O hash de `name` num arquivo no formato do `sha256sum`.
pub fn sumFor(sums: []const u8, name: []const u8) ?[32]u8 {
    var lines = std.mem.tokenizeAny(u8, sums, "\r\n");
    while (lines.next()) |line| {
        var parts = std.mem.tokenizeAny(u8, line, " *");
        const hex = parts.next() orelse continue;
        const file = parts.next() orelse continue;
        if (!std.mem.eql(u8, file, name) or hex.len != 64) continue;
        var out: [32]u8 = undefined;
        _ = std.fmt.hexToBytes(&out, hex) catch return null;
        return out;
    }
    return null;
}

/// `sig_hex`: a assinatura Ed25519 de `sums`, em hexadecimal.
pub fn signatureOk(sums: []const u8, sig_hex: []const u8, key_hex: []const u8) bool {
    const Ed = std.crypto.sign.Ed25519;
    var key: [Ed.PublicKey.encoded_length]u8 = undefined;
    var sig: [Ed.Signature.encoded_length]u8 = undefined;
    _ = std.fmt.hexToBytes(&key, std.mem.trim(u8, key_hex, " \r\n")) catch return false;
    _ = std.fmt.hexToBytes(&sig, std.mem.trim(u8, sig_hex, " \r\n")) catch return false;
    const pk = Ed.PublicKey.fromBytes(key) catch return false;
    Ed.Signature.fromBytes(sig).verify(sums, pk) catch return false;
    return true;
}

test "comparar versões" {
    const t = std.testing;
    try t.expect(newer("v0.5.1", "0.5.0"));
    try t.expect(newer("0.6", "0.5.9"));
    try t.expect(newer("v1.0.0", "0.99.99"));
    try t.expect(!newer("v0.5.0", "0.5.0"));
    try t.expect(!newer("v0.4.9", "0.5.0"));
    try t.expect(!newer("nightly", "0.5.0"));
    try t.expect(!newer("v0.5.0-rc1", "0.4.0"));
    try t.expect(!newer("v1.2.3.4", "0.1.0"));
}

test "SHA256SUMS" {
    const t = std.testing;
    const sums = "abababababababababababababababababababababababababababababababab  larpercord-linux-x86_64\r\n" ++ "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd *SDL3.dll\n";
    try t.expectEqual(@as(u8, 0xab), sumFor(sums, "larpercord-linux-x86_64").?[0]);
    try t.expectEqual(@as(u8, 0xcd), sumFor(sums, "SDL3.dll").?[31]);
    try t.expect(sumFor(sums, "outro") == null);
    try t.expect(sumFor("curto  a\n", "a") == null);
}

test "versão assinada no SHA256SUMS: a da tag e mais nova que esta" {
    const t = std.testing;
    const h = "abababababababababababababababababababababababababababababababab";
    const sums = "# larperCord 0.8.2\n" ++ h ++ "  larpercord-linux-x86_64\n";
    try t.expectEqualStrings("0.8.2", signedVersion(sums).?);
    try t.expectEqual(Signed.ok, checkSigned(sums, "v0.8.2", "0.8.1"));
    // Outra tag por cima de um SHA256SUMS assinado de outra versão.
    try t.expectEqual(Signed.mismatch, checkSigned(sums, "v0.9.0", "0.8.1"));
    // A mesma versão, ou uma mais velha que a que está rodando.
    try t.expectEqual(Signed.not_newer, checkSigned(sums, "v0.8.2", "0.8.2"));
    try t.expectEqual(Signed.not_newer, checkSigned(sums, "v0.8.2", "0.9.0"));
    // Um SHA256SUMS de antes da 0.8.1 (sem a linha): não instala.
    try t.expectEqual(Signed.missing, checkSigned(h ++ "  larpercord-linux-x86_64\n", "v0.8.2", "0.8.1"));
    try t.expect(same("v0.9", "0.9.0") and !same("0.9.1", "0.9.0") and !same("lixo", "lixo"));
    // A linha nova não atrapalha quem procura um hash (o `sumFor` das versões de antes é este).
    try t.expectEqual(@as(u8, 0xab), sumFor(sums, "larpercord-linux-x86_64").?[0]);
    try t.expect(sumFor(sums, "larperCord") == null);
    try t.expect(sumFor(sums, "0.8.2") == null);
}

test "assinatura: só a chave certa e o texto certo" {
    const t = std.testing;
    const Ed = std.crypto.sign.Ed25519;
    const kp = try Ed.KeyPair.generateDeterministic(@splat(7));
    const msg = "abc  larpercord\n";
    const sig = try kp.sign(msg, null);
    var sb: [128]u8 = undefined;
    var kb: [64]u8 = undefined;
    const sig_hex = std.fmt.bufPrint(&sb, "{x}", .{&sig.toBytes()}) catch unreachable;
    const key_hex = std.fmt.bufPrint(&kb, "{x}", .{&kp.public_key.toBytes()}) catch unreachable;
    try t.expect(signatureOk(msg, sig_hex, key_hex));
    try t.expect(!signatureOk("abd  larpercord\n", sig_hex, key_hex));
    const other = try Ed.KeyPair.generateDeterministic(@splat(9));
    var ob: [64]u8 = undefined;
    const other_hex = std.fmt.bufPrint(&ob, "{x}", .{&other.public_key.toBytes()}) catch unreachable;
    try t.expect(!signatureOk(msg, sig_hex, other_hex));
    try t.expect(!signatureOk(msg, "zz", key_hex));
}

test "sem a API: a tag no Location do releases/latest" {
    const t = std.testing;
    // O que o github.com responde (302) desde sempre, aqui com a 0.8.3.
    const d = destino("https://github.com/RshaCuDeVidro/larperCord/releases/tag/v0.8.3");
    try t.expectEqualStrings("v0.8.3", d.tag);
    // Uma release de antes desta (sem nada novo nela) é só uma versão que não é mais nova.
    try t.expect(!newer(d.tag, "0.8.4"));
    try t.expect(newer(destino("https://github.com/RshaCuDeVidro/larperCord/releases/tag/v0.8.5").tag, "0.8.4"));
    // O GitHub repete o dono e o repositório como foram pedidos (maiúsculas ou não).
    try t.expectEqualStrings("v0.8.3", destino("https://github.com/rshacudevidro/larpercord/releases/tag/v0.8.3").tag);
    try t.expectEqualStrings("v0.9.0", destino("https://github.com/RshaCuDeVidro/larperCord/releases/tag/v0.9.0?x=1#y").tag);
    // Repositório com outro nome: o mesmo pedido no endereço novo.
    const o = destino("https://github.com/outro-dono/larperCord/releases/latest");
    try t.expectEqualStrings("https://github.com/outro-dono/larperCord/releases/latest", o.outro);
    // Nenhuma versão publicada: o GitHub manda para a lista.
    try t.expect(destino("https://github.com/RshaCuDeVidro/larperCord/releases") == .nenhum);
    const ruins = [_][]const u8{
        "",
        "/RshaCuDeVidro/larperCord/releases/tag/v0.8.3",
        "http://github.com/RshaCuDeVidro/larperCord/releases/tag/v0.8.3",
        "https://github.com.example/RshaCuDeVidro/larperCord/releases/tag/v0.8.3",
        "https://example.com/RshaCuDeVidro/larperCord/releases/tag/v0.8.3",
        "https://github.com/login?return_to=%2FRshaCuDeVidro%2FlarperCord%2Freleases%2Flatest",
        "https://github.com/RshaCuDeVidro/larperCord/releases/tag/",
        "https://github.com/RshaCuDeVidro/larperCord/releases/tag/v0.8.3/",
        "https://github.com/RshaCuDeVidro/larperCord/releases/tag/v0.8.3/../x",
        "https://github.com/RshaCuDeVidro/larperCord/releases/tag/..",
        "https://github.com/RshaCuDeVidro/larperCord/releases/tag/v1%2F2",
        "https://github.com/RshaCuDeVidro/larperCord/releases/latest/x",
        "https://github.com/RshaCuDeVidro/larperCord/tags/v0.8.3",
        "https://github.com/../larperCord/releases/tag/v0.8.3",
        "https://github.com/RshaCuDeVidro/larperCord/releases/tag/v0.8.4-aaaaaaaaaaaaaaaaaaaaaaaaax",
    };
    for (ruins) |r| try t.expect(destino(r) == .nenhum);
    // Uma tag do tamanho máximo passa; uma a mais (acima), não.
    try t.expectEqual(@as(usize, max_tag), destino("https://github.com/a/b/releases/tag/v0.8.4-aaaaaaaaaaaaaaaaaaaaaaaaa").tag.len);
}

test "sem a API: o endereço de cada arquivo da versão" {
    const t = std.testing;
    const at = @import("atualizacao.zig");
    var b: [256]u8 = undefined;
    // O mesmo que a API dava em browser_download_url para a 0.8.3.
    try t.expectEqualStrings("https://github.com/RshaCuDeVidro/larperCord/releases/download/v0.8.3/SHA256SUMS", assetUrl(&b, "v0.8.3", "SHA256SUMS").?);
    try t.expectEqualStrings("https://github.com/RshaCuDeVidro/larperCord/releases/download/v0.8.3/larpercord-windows-x86_64.exe", assetUrl(&b, "v0.8.3", "larpercord-windows-x86_64.exe").?);
    // Todo arquivo que a atualização baixa, em qualquer sistema, tem um endereço.
    for ([_][]const at.File{ at.files_linux, at.files_windows, at.files_windows_single }) |lista| {
        for (lista) |f| try t.expect(assetUrl(&b, "v0.8.4", f.asset) != null);
    }
    try t.expect(assetUrl(&b, "v0.8.4", "SHA256SUMS.sig") != null);
    // Sem verificação antes (nenhuma tag), nada é baixado.
    try t.expect(assetUrl(&b, "", "SHA256SUMS") == null);
    try t.expect(assetUrl(&b, "v0.8/../x", "SHA256SUMS") == null);
    try t.expect(assetUrl(&b, "v0.8.4", "../SHA256SUMS") == null);
    try t.expect(assetUrl(&b, "v0.8.4", "a b") == null);
    var curto: [40]u8 = undefined;
    try t.expect(assetUrl(&curto, "v0.8.4", "SHA256SUMS") == null);
}
