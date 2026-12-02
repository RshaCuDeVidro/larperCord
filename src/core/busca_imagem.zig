//! "Procurar a imagem na web", no visualizador de imagens (ui/attachments.zig): abre o
//! navegador na busca reversa do site escolhido em Configurações → Recursos, com o
//! endereço da imagem. Só o endereço vai, e só no clique: o app não manda a imagem a
//! ninguém nem pergunta nada a esses sites sozinho.
const std = @import("std");

pub const Engine = enum(u8) { google_lens, bing, yandex, tineye };

pub const names = [_][]const u8{ "Google Lens", "Bing", "Yandex", "TinEye" };

pub fn engineOf(v: u8) Engine {
    return if (v < names.len) @enumFromInt(v) else .google_lens;
}

/// O endereço da busca de `image_url` em `engine` (null: não cabe em `buf`, ou a
/// imagem não é um endereço da web).
pub fn url(buf: []u8, engine: Engine, image_url: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, image_url, "https://") and !std.mem.startsWith(u8, image_url, "http://")) return null;
    const prefix = switch (engine) {
        .google_lens => "https://lens.google.com/uploadbyurl?url=",
        .bing => "https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:",
        .yandex => "https://yandex.com/images/search?rpt=imageview&url=",
        .tineye => "https://tineye.com/search?url=",
    };
    if (prefix.len > buf.len) return null;
    @memcpy(buf[0..prefix.len], prefix);
    var n = prefix.len;
    const hex = "0123456789ABCDEF";
    for (image_url) |ch| {
        const plain = std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~';
        const need: usize = if (plain) 1 else 3;
        if (n + need > buf.len) return null;
        if (plain) {
            buf[n] = ch;
        } else {
            buf[n] = '%';
            buf[n + 1] = hex[ch >> 4];
            buf[n + 2] = hex[ch & 15];
        }
        n += need;
    }
    return buf[0..n];
}

const tt = std.testing;

test "recursos: busca de imagem manda só o endereço, codificado, para o site escolhido" {
    var buf: [512]u8 = undefined;
    const img = "https://cdn.discordapp.com/attachments/1/2/foto 1.png?ex=ab&is=cd&hm=ef";
    const g = url(&buf, .google_lens, img).?;
    try tt.expectEqualStrings("https://lens.google.com/uploadbyurl?url=https%3A%2F%2Fcdn.discordapp.com%2Fattachments%2F1%2F2%2Ffoto%201.png%3Fex%3Dab%26is%3Dcd%26hm%3Def", g);
    try tt.expect(std.mem.startsWith(u8, url(&buf, .bing, img).?, "https://www.bing.com/images/search?"));
    try tt.expect(std.mem.startsWith(u8, url(&buf, .yandex, img).?, "https://yandex.com/images/search?rpt=imageview&url=https%3A"));
    try tt.expect(std.mem.startsWith(u8, url(&buf, .tineye, img).?, "https://tineye.com/search?url=https%3A"));
    // Arquivo do computador e a demonstração não têm endereço na web.
    try tt.expectEqual(@as(?[]const u8, null), url(&buf, .bing, "file:///home/x.png"));
    try tt.expectEqual(@as(?[]const u8, null), url(&buf, .bing, "demo:img"));
    var small: [20]u8 = undefined;
    try tt.expectEqual(@as(?[]const u8, null), url(&small, .tineye, img));
    try tt.expectEqual(Engine.tineye, engineOf(3));
    try tt.expectEqual(Engine.google_lens, engineOf(200));
}
