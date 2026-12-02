//! Identidade HTTP do cliente web do Discord.
//!
//! O app se apresenta como o cliente web (Chrome no Windows) porque é o
//! formato que o gateway e a API usam para um cliente que não é bot. Manter
//! tudo num lugar só evita o clássico "atualizei o User-Agent num arquivo e
//! esqueci no outro": inconsistência entre UA, `X-Super-Properties` e
//! `Sec-CH-UA` é justamente o que denuncia um cliente que não é navegador. O mesmo
//! vale um nível abaixo: o aperto de mão TLS e o HTTP/2 seguem o mesmo Chrome
//! (src/platform/tls_chrome.c e tools/curl-chrome-h2.patch).
//!
//! Isto não é uma garantia contra banimento: cliente de terceiro viola os
//! Termos do Discord e a decisão final é sempre da conta. O objetivo aqui é
//! só não entregar de graça um fingerprint quebrado.
const std = @import("std");

/// Chrome 156 no Windows 10/11. É a mesma versão citada nas propriedades e
/// no `Sec-CH-UA`; mudar a maior aqui muda nos três lugares. É também a do aperto de
/// mão TLS (src/platform/tls_chrome.c, medido com tools/tls_check.sh): ao trocar,
/// medir de novo.
pub const browser_major = "156";
pub const user_agent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/" ++ browser_major ++ ".0.0.0 Safari/537.36";

/// O idioma que o "navegador" diz ter, igual em todo lugar: `system_locale`,
/// `X-Discord-Locale` e o `Accept-Language`.
pub const locale = "en-US";
pub const accept_language = "en-US,en;q=0.9";

/// `properties` do IDENTIFY e base do `X-Super-Properties` (que é este JSON
/// em base64), com o build do cliente web desta abertura (net/build_web.zig e
/// net/identidade.zig). O `browser_user_agent` sai da mesma constante do UA.
pub fn properties(buf: []u8, build: u32) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "{{\"os\":\"Windows\",\"browser\":\"Chrome\",\"device\":\"\",\"system_locale\":\"en-US\",\"has_client_mods\":false,\"browser_user_agent\":\"{s}\",\"browser_version\":\"{s}.0.0.0\",\"os_version\":\"10\",\"referrer\":\"\",\"referring_domain\":\"\",\"referrer_current\":\"\",\"referring_domain_current\":\"\",\"release_channel\":\"stable\",\"client_build_number\":{d},\"client_event_source\":null}}",
        .{ user_agent, browser_major, build },
    );
}

/// `Sec-CH-UA` do Chrome 156: a marca GREASE, a ordem e a versão dela mudam a cada
/// versão maior (medido no Chromium 156, que manda o mesmo, com o nome dele no lugar
/// de "Google Chrome").
pub const sec_ch_ua = std.fmt.comptimePrint(
    "\"Not:A-Brand\";v=\"8\", \"Chromium\";v=\"{s}\", \"Google Chrome\";v=\"{s}\"",
    .{ browser_major, browser_major },
);

test "identidade web: UA, propriedades e client hints contam a mesma versão" {
    var buf: [1024]u8 = undefined;
    const p = try properties(&buf, 684317);
    try std.testing.expect(std.mem.indexOf(u8, user_agent, browser_major) != null);
    try std.testing.expect(std.mem.indexOf(u8, p, user_agent) != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "\"client_build_number\":684317,") != null);
    try std.testing.expect(std.mem.indexOf(u8, sec_ch_ua, browser_major) != null);
}
