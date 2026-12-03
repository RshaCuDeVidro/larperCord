//! Emojis e figurinhas que só o Nitro deixaria mandar, como imagem (Configurações →
//! Chat → "Emojis e figurinhas do Nitro como imagem", desligado de começo): o emoji vai
//! como um link do CDN do Discord, que vira a imagem na conversa; a figurinha vai como
//! uma imagem anexada (baixada e convertida fora da thread da interface e da rede, em
//! ui/figurinha_imagem.zig).
//!
//! Só o caso do Nitro: emoji de outro servidor, emoji animado, figurinha de outro
//! servidor (ou numa DM), e o emoji ou a figurinha de um servidor que perdeu o nível de
//! impulso que os liberava. O que o canal ou o servidor bloqueia nunca vira imagem: o
//! canal sem "Usar emojis externos" ou "Usar figurinhas externas", o emoji que o
//! servidor dele deixou só para alguns cargos, e o canal sem anexos (figurinha) ou sem
//! links com prévia (emoji, que sem prévia seria só um endereço). Reação continua
//! pedindo Nitro: não existe reação com link.
//!
//! Este arquivo é a parte pura: quem cai na opção e quem fica trancado (com o porquê),
//! o link do emoji, reconhecer a mensagem que é só um desses links, e os limites da
//! figurinha baixada e convertida. Testado no `zig build test`.
const std = @import("std");
const types = @import("types.zig");
const stickers = @import("stickers.zig");
const Id = types.Id;

/// USE_EXTERNAL_EMOJIS (Permissions).
pub const use_external_emojis: u64 = 1 << 18;
/// EMBED_LINKS e ATTACH_FILES (Permissions).
pub const embed_links: u64 = 1 << 14;
pub const attach_files: u64 = 1 << 15;

/// O que acontece com um emoji ou uma figurinha na conversa.
pub const Decisao = enum {
    /// Vai do jeito normal: o Discord aceita.
    nativo,
    /// Só falta o Nitro e a opção está ligada: o emoji vai como link, a figurinha como
    /// imagem anexada.
    como_imagem,
    /// Precisa de Nitro (a opção desligada, ou uma reação).
    precisa_nitro,
    /// O servidor perdeu o impulso que liberava (a opção desligada, ou uma reação).
    indisponivel,
    /// O canal não deixa emoji ou figurinha de outro servidor. Nunca vira imagem.
    bloqueado,
    /// Um emoji que o servidor dele deixou só para alguns cargos. Nunca vira imagem.
    so_cargos,
    /// Daria para ir como imagem, mas o canal não deixa links com prévia (emoji).
    sem_link,
    /// Daria para ir como imagem, mas o canal não deixa anexos (figurinha).
    sem_anexo,

    /// Dá para mandar (de um jeito ou do outro).
    pub fn usavel(d: Decisao) bool {
        return d == .nativo or d == .como_imagem;
    }
};

/// O que importa de um emoji personalizado e da conversa onde ele vai.
pub const EmojiCaso = struct {
    animated: bool = false,
    available: bool = true,
    /// O servidor dele deixou só para alguns cargos (`roles` não vazio).
    restricted: bool = false,
    /// O servidor do emoji.
    guild: Id,
    /// O servidor da conversa (0 = DM ou grupo).
    here: Id,
    premium: u8 = 0,
    /// As permissões no canal da conversa (numa DM não contam).
    perms: u64 = 0,
    /// Reagindo: reação não leva link.
    reacao: bool = false,
    /// "Emojis e figurinhas do Nitro como imagem" ligado.
    ligada: bool = false,
};

/// A regra do Discord para emoji (Store.emojiUse é esta mesma, com a opção desligada):
/// sem Nitro, só os parados do próprio servidor, e nada numa DM; o que o servidor
/// perdeu pelo impulso não vale nem com Nitro.
pub fn emoji(k: EmojiCaso) Decisao {
    if (k.available and (k.premium != 0 or (!k.animated and k.here != 0 and k.guild == k.here))) return .nativo;
    if (!k.ligada or k.reacao) return if (k.available) .precisa_nitro else .indisponivel;
    if (k.restricted) return .so_cargos;
    if (k.here != 0) {
        if (k.guild != k.here and k.perms & use_external_emojis == 0) return .bloqueado;
        if (k.perms & embed_links == 0) return .sem_link;
    }
    return .como_imagem;
}

/// O mesmo para uma figurinha, na conversa do servidor `here` (0 = DM ou grupo), com a
/// assinatura (`premium`) e as permissões do canal.
pub fn figurinha(st: *const stickers.Sticker, here: Id, premium: u8, perms: u64, ligada: bool) Decisao {
    switch (stickers.canSend(st, here, premium, perms)) {
        .ok => return .nativo,
        // Com Nitro, num canal que não deixa figurinha de fora.
        .no_permission => return .bloqueado,
        .needs_nitro, .unavailable => {},
    }
    if (!ligada) return if (st.available) .precisa_nitro else .indisponivel;
    // Lottie é animação vetorial: não há imagem para anexar (e só os pacotes do próprio
    // Discord, que todo mundo pode mandar, usam).
    if (!imagemDeFigurinha(st.format)) return if (st.available) .precisa_nitro else .indisponivel;
    if (here != 0) {
        const de_fora = st.guild != 0 and st.guild != here;
        if (de_fora and perms & stickers.use_external_stickers == 0) return .bloqueado;
        if (perms & attach_files == 0) return .sem_anexo;
    }
    return .como_imagem;
}

fn imagemDeFigurinha(format: u8) bool {
    return format == stickers.format_png or format == stickers.format_apng or format == stickers.format_gif;
}

// --- O link do emoji ----------------------------------------------------------------

const emoji_prefix = "https://cdn.discordapp.com/emojis/";
const emoji_query = "?size=48&quality=lossless";

/// O endereço público do emoji no CDN do Discord, no tamanho em que o Discord mostra
/// um emoji grande (48 px): WebP sem perda o parado, GIF o animado (o GIF anima em todo
/// cliente). Mandado na mensagem, o Discord faz a prévia com a imagem.
pub fn emojiLink(buf: []u8, id: Id, animated: bool) ?[]const u8 {
    if (id == 0) return null;
    return std.fmt.bufPrint(buf, emoji_prefix ++ "{d}.{s}" ++ emoji_query, .{ id, if (animated) "gif" else "webp" }) catch null;
}

pub const LinkEmoji = struct { id: Id, animated: bool };

/// Só os endereços que `emojiLink` faz, e nada mais (nem um parâmetro a mais, nem zero
/// na frente do ID, nem outro domínio).
pub fn fromLink(link: []const u8) ?LinkEmoji {
    if (link.len > 160 or !std.mem.startsWith(u8, link, emoji_prefix)) return null;
    const rest = link[emoji_prefix.len..];
    const dot = std.mem.indexOfScalar(u8, rest, '.') orelse return null;
    const id = std.fmt.parseInt(Id, rest[0..dot], 10) catch return null;
    const tail = rest[dot..];
    const found: LinkEmoji = if (std.mem.eql(u8, tail, ".gif" ++ emoji_query))
        .{ .id = id, .animated = true }
    else if (std.mem.eql(u8, tail, ".webp" ++ emoji_query))
        .{ .id = id, .animated = false }
    else
        return null;
    // Ida e volta: `012.webp` ou `+12.webp` não passam.
    var b: [200]u8 = undefined;
    const back = emojiLink(&b, found.id, found.animated) orelse return null;
    return if (std.mem.eql(u8, back, link)) found else null;
}

/// `[nome](endereço)`, o que a caixa manda no lugar de `:nome:`: o nome perde os
/// caracteres de controle e os de markdown vão escapados.
pub fn emojiMarkdown(out: []u8, id: Id, animated: bool, name: []const u8) ?[]const u8 {
    var ub: [200]u8 = undefined;
    const link = emojiLink(&ub, id, animated) orelse return null;
    if (out.len < 4) return null;
    var n: usize = 0;
    out[n] = '[';
    n += 1;
    var label: usize = 0;
    var it = (std.unicode.Utf8View.init(name) catch std.unicode.Utf8View.initUnchecked("")).iterator();
    while (it.nextCodepointSlice()) |cp| {
        if (label >= 100) break;
        if (cp.len == 1 and (cp[0] < 0x20 or cp[0] == 0x7f)) continue;
        const esc = cp.len == 1 and std.mem.indexOfScalar(u8, "\\[]()*_~`|<>", cp[0]) != null;
        if (n + cp.len + @intFromBool(esc) + 4 + link.len > out.len) return null;
        if (esc) {
            out[n] = '\\';
            n += 1;
        }
        @memcpy(out[n..][0..cp.len], cp);
        n += cp.len;
        label += 1;
    }
    if (label == 0) {
        const fallback = "emoji";
        if (n + fallback.len + 4 + link.len > out.len) return null;
        @memcpy(out[n..][0..fallback.len], fallback);
        n += fallback.len;
    }
    const tail = std.fmt.bufPrint(out[n..], "]({s})", .{link}) catch return null;
    return out[0 .. n + tail.len];
}

/// A mensagem é um desses links e mais nada (espaço em volta pode)? Devolve o endereço
/// (um pedaço de `text`): mandado sozinho, o Discord mostra só a imagem, sem o nome do
/// link em cima. Com texto junto, outro link ou dois emojis, null (vai como está).
pub fn soUmLink(text: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, text, " \t\r\n");
    if (t.len < 4 or t[0] != '[') return null;
    var escaped = false;
    const close = for (t[1..], 1..) |ch, i| {
        if (i > 400 or ch < 0x20) return null;
        if (!escaped and ch == '[') return null;
        if (!escaped and ch == ']') break i;
        escaped = !escaped and ch == '\\';
    } else return null;
    if (close == 1) return null;
    const after = t[close + 1 ..];
    if (after.len < 2 or after[0] != '(' or after[after.len - 1] != ')') return null;
    const link = after[1 .. after.len - 1];
    _ = fromLink(link) orelse return null;
    return link;
}

// --- A figurinha como imagem ------------------------------------------------------------

/// A figurinha baixada: as do Discord têm até 512 KB; passou de 2 MB, não é figurinha.
pub const max_baixada: usize = 2 * 1024 * 1024;
/// O lado da figurinha anexada: o tamanho em que o Discord mostra uma figurinha.
pub const lado_figurinha: u32 = 160;
/// Quadros de um APNG que viram WebP animado; passou disso, vai o PNG como está.
pub const max_quadros: usize = 300;
/// O WebP animado pronto: o anexo sem Nitro vai até 10 MB; passou de 8 MB, vai o PNG.
pub const max_webp: usize = 8 * 1024 * 1024;

/// Mais um pedaço do download cabe? `total`: o tamanho que o servidor disse (-1 = não disse).
pub fn cabeBaixada(tem: usize, chega: usize, total: i64) bool {
    return tem + chega <= max_baixada and total <= @as(i64, @intCast(max_baixada));
}

/// O WebP animado vale no lugar do APNG? (2 quadros ou mais, até os limites.)
pub fn usaWebp(len: usize, quadros: usize) bool {
    return quadros >= 2 and quadros <= max_quadros and len > 0 and len <= max_webp;
}

/// `w`×`h` reduzido para caber em `lado`×`lado`, sem mudar a proporção (nunca aumenta).
pub fn caber(w: u32, h: u32, lado: u32) [2]u32 {
    if (w == 0 or h == 0 or lado == 0) return .{ 0, 0 };
    if (w <= lado and h <= lado) return .{ w, h };
    if (w >= h) return .{ lado, @max(1, @as(u32, @intCast(@as(u64, h) * lado / w))) };
    return .{ @max(1, @as(u32, @intCast(@as(u64, w) * lado / h))), lado };
}

pub const Tipo = enum {
    png,
    gif,
    webp,

    pub fn ext(t: Tipo) []const u8 {
        return @tagName(t);
    }
};

/// Pelos primeiros bytes: uma página de erro (ou qualquer outra coisa) não vai.
pub fn tipo(b: []const u8) ?Tipo {
    if (std.mem.startsWith(u8, b, "\x89PNG\r\n\x1a\n")) return .png;
    if (std.mem.startsWith(u8, b, "GIF87a") or std.mem.startsWith(u8, b, "GIF89a")) return .gif;
    if (b.len >= 12 and std.mem.eql(u8, b[0..4], "RIFF") and std.mem.eql(u8, b[8..12], "WEBP")) return .webp;
    return null;
}

/// Largura e altura de um PNG (IHDR) ou de um GIF (tela lógica), para a cópia pendente.
pub fn tamanho(b: []const u8) ?[2]u32 {
    const t = tipo(b) orelse return null;
    switch (t) {
        .png => {
            if (b.len < 24 or !std.mem.eql(u8, b[12..16], "IHDR")) return null;
            return .{ std.mem.readInt(u32, b[16..20], .big), std.mem.readInt(u32, b[20..24], .big) };
        },
        .gif => {
            if (b.len < 10) return null;
            return .{ std.mem.readInt(u16, b[6..8], .little), std.mem.readInt(u16, b[8..10], .little) };
        },
        .webp => return null,
    }
}

/// O nome do anexo no Discord: neutro, sem o nome do app.
pub fn nomeArquivo(buf: []u8, sticker: Id, ext: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "sticker-{d}.{s}", .{ sticker, ext }) catch null;
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;
const tudo: u64 = std.math.maxInt(u64);

test "artwork: que emoji cai na opção e qual fica trancado" {
    const sem_externos = tudo & ~use_external_emojis;
    const sem_previa = tudo & ~embed_links;
    // Do próprio servidor, parado: normal, com ou sem a opção.
    try tt.expectEqual(Decisao.nativo, emoji(.{ .guild = 10, .here = 10 }));
    try tt.expectEqual(Decisao.nativo, emoji(.{ .guild = 10, .here = 10, .ligada = true, .perms = 0 }));
    // Com Nitro (Classic, Basic ou o completo): tudo normal, menos o indisponível.
    try tt.expectEqual(Decisao.nativo, emoji(.{ .guild = 10, .here = 20, .animated = true, .premium = 2 }));
    try tt.expectEqual(Decisao.nativo, emoji(.{ .guild = 10, .here = 0, .premium = 3 }));
    // O caso do Nitro, opção desligada: trancado como antes.
    try tt.expectEqual(Decisao.precisa_nitro, emoji(.{ .guild = 10, .here = 10, .animated = true, .perms = tudo }));
    try tt.expectEqual(Decisao.precisa_nitro, emoji(.{ .guild = 10, .here = 20, .perms = tudo }));
    try tt.expectEqual(Decisao.precisa_nitro, emoji(.{ .guild = 10, .here = 0 }));
    try tt.expectEqual(Decisao.indisponivel, emoji(.{ .guild = 10, .here = 10, .available = false, .perms = tudo }));
    // Ligada: animado do próprio servidor, de outro servidor, numa DM e o que perdeu o
    // impulso (também com Nitro) vão como imagem.
    try tt.expectEqual(Decisao.como_imagem, emoji(.{ .guild = 10, .here = 10, .animated = true, .perms = tudo, .ligada = true }));
    try tt.expectEqual(Decisao.como_imagem, emoji(.{ .guild = 10, .here = 20, .perms = tudo, .ligada = true }));
    try tt.expectEqual(Decisao.como_imagem, emoji(.{ .guild = 10, .here = 0, .animated = true, .ligada = true }));
    try tt.expectEqual(Decisao.como_imagem, emoji(.{ .guild = 10, .here = 10, .available = false, .perms = tudo, .ligada = true }));
    try tt.expectEqual(Decisao.como_imagem, emoji(.{ .guild = 10, .here = 20, .available = false, .premium = 2, .perms = tudo, .ligada = true }));
    // O animado do próprio servidor não é "de fora": não precisa de Usar emojis externos.
    try tt.expectEqual(Decisao.como_imagem, emoji(.{ .guild = 10, .here = 10, .animated = true, .perms = sem_externos, .ligada = true }));
    // Bloqueios: nunca viram imagem.
    try tt.expectEqual(Decisao.bloqueado, emoji(.{ .guild = 10, .here = 20, .perms = sem_externos, .ligada = true }));
    try tt.expectEqual(Decisao.bloqueado, emoji(.{ .guild = 10, .here = 20, .available = false, .perms = sem_externos, .ligada = true }));
    try tt.expectEqual(Decisao.so_cargos, emoji(.{ .guild = 10, .here = 20, .restricted = true, .perms = tudo, .ligada = true }));
    try tt.expectEqual(Decisao.so_cargos, emoji(.{ .guild = 10, .here = 0, .restricted = true, .ligada = true }));
    try tt.expectEqual(Decisao.sem_link, emoji(.{ .guild = 10, .here = 20, .perms = sem_previa, .ligada = true }));
    // Numa DM as permissões não contam.
    try tt.expectEqual(Decisao.como_imagem, emoji(.{ .guild = 10, .here = 0, .perms = 0, .ligada = true }));
    // Reação: nada de link.
    try tt.expectEqual(Decisao.precisa_nitro, emoji(.{ .guild = 10, .here = 20, .perms = tudo, .ligada = true, .reacao = true }));
    try tt.expectEqual(Decisao.indisponivel, emoji(.{ .guild = 10, .here = 10, .available = false, .perms = tudo, .ligada = true, .reacao = true }));
    try tt.expect(Decisao.como_imagem.usavel() and Decisao.nativo.usavel() and !Decisao.bloqueado.usavel() and !Decisao.sem_link.usavel());
}

test "artwork: que figurinha cai na opção e qual fica trancada" {
    const mine: stickers.Sticker = .{ .id = 1, .name = "a", .guild = 10 };
    const apng: stickers.Sticker = .{ .id = 2, .name = "b", .guild = 10, .format = stickers.format_apng };
    const gone: stickers.Sticker = .{ .id = 3, .name = "c", .guild = 10, .available = false };
    const std_pack: stickers.Sticker = .{ .id = 4, .name = "d" };
    const lottie: stickers.Sticker = .{ .id = 5, .name = "e", .guild = 10, .format = stickers.format_lottie };
    const sem_externas = tudo & ~stickers.use_external_stickers;
    const sem_anexos = tudo & ~attach_files;
    // Normal: a do próprio servidor, as padrão, e com Nitro e a permissão.
    try tt.expectEqual(Decisao.nativo, figurinha(&mine, 10, 0, 0, true));
    try tt.expectEqual(Decisao.nativo, figurinha(&std_pack, 20, 0, 0, true));
    try tt.expectEqual(Decisao.nativo, figurinha(&mine, 20, 2, tudo, true));
    // Desligada: como antes.
    try tt.expectEqual(Decisao.precisa_nitro, figurinha(&mine, 20, 0, tudo, false));
    try tt.expectEqual(Decisao.precisa_nitro, figurinha(&mine, 0, 0, 0, false));
    try tt.expectEqual(Decisao.indisponivel, figurinha(&gone, 10, 0, tudo, false));
    // Ligada: de outro servidor, numa DM, a que perdeu o impulso (também com Nitro).
    try tt.expectEqual(Decisao.como_imagem, figurinha(&mine, 20, 0, tudo, true));
    try tt.expectEqual(Decisao.como_imagem, figurinha(&apng, 20, 1, tudo, true));
    try tt.expectEqual(Decisao.como_imagem, figurinha(&mine, 0, 0, 0, true));
    try tt.expectEqual(Decisao.como_imagem, figurinha(&gone, 10, 0, sem_externas, true));
    try tt.expectEqual(Decisao.como_imagem, figurinha(&gone, 10, 2, tudo, true));
    // O canal sem Usar figurinhas externas: bloqueada, com ou sem Nitro, ligada ou não.
    try tt.expectEqual(Decisao.bloqueado, figurinha(&mine, 20, 0, sem_externas, true));
    try tt.expectEqual(Decisao.bloqueado, figurinha(&mine, 20, 2, sem_externas, true));
    try tt.expectEqual(Decisao.bloqueado, figurinha(&mine, 20, 2, sem_externas, false));
    try tt.expectEqual(Decisao.bloqueado, figurinha(&gone, 20, 0, sem_externas, true));
    // Sem anexos no canal: não dá para ir como imagem.
    try tt.expectEqual(Decisao.sem_anexo, figurinha(&mine, 20, 0, sem_anexos, true));
    try tt.expectEqual(Decisao.sem_anexo, figurinha(&gone, 10, 0, sem_anexos, true));
    // Lottie não tem imagem para anexar.
    try tt.expectEqual(Decisao.precisa_nitro, figurinha(&lottie, 20, 0, tudo, true));
}

test "artwork: o link do emoji" {
    var b: [200]u8 = undefined;
    try tt.expectEqualStrings("https://cdn.discordapp.com/emojis/1234567890123456789.webp?size=48&quality=lossless", emojiLink(&b, 1234567890123456789, false).?);
    try tt.expectEqualStrings("https://cdn.discordapp.com/emojis/12.gif?size=48&quality=lossless", emojiLink(&b, 12, true).?);
    try tt.expect(emojiLink(&b, 0, false) == null);
    // Só o que `emojiLink` faz volta como emoji.
    try tt.expect(fromLink("https://cdn.discordapp.com/emojis/9.gif?size=48&quality=lossless").?.animated);
    try tt.expectEqual(@as(Id, 9), fromLink("https://cdn.discordapp.com/emojis/9.webp?size=48&quality=lossless").?.id);
    for ([_][]const u8{
        "https://cdn.discordapp.com/emojis/9.webp?size=48&quality=lossless&x=1",
        "https://cdn.discordapp.com/emojis/09.webp?size=48&quality=lossless",
        "https://cdn.discordapp.com/emojis/+9.webp?size=48&quality=lossless",
        "https://cdn.discordapp.com/emojis/9.png?size=48&quality=lossless",
        "http://cdn.discordapp.com/emojis/9.webp?size=48&quality=lossless",
        "https://cdn.discordapp.com.example/emojis/9.webp?size=48&quality=lossless",
        "https://example.com/emojis/9.webp?size=48&quality=lossless",
        "https://cdn.discordapp.com/emojis/.webp?size=48&quality=lossless",
    }) |bad| try tt.expect(fromLink(bad) == null);
    // O nome do link: markdown escapado, sem controle, e um nome no lugar do vazio.
    var m: [256]u8 = undefined;
    try tt.expectEqualStrings("[wave\\_hi](https://cdn.discordapp.com/emojis/10.webp?size=48&quality=lossless)", emojiMarkdown(&m, 10, false, "wave_hi").?);
    try tt.expectEqualStrings("[emoji](https://cdn.discordapp.com/emojis/10.gif?size=48&quality=lossless)", emojiMarkdown(&m, 10, true, "\n\t").?);
    try tt.expectEqualStrings("[a\\]b](https://cdn.discordapp.com/emojis/10.webp?size=48&quality=lossless)", emojiMarkdown(&m, 10, false, "a]b").?);
    var small: [40]u8 = undefined;
    try tt.expect(emojiMarkdown(&small, 10, false, "abc") == null);
    // O maior: nome de 32 letras todas escapadas e um ID de 20 dígitos cabe no token da caixa (192).
    var big: [192]u8 = undefined;
    try tt.expect(emojiMarkdown(&big, std.math.maxInt(Id), true, "________________________________") != null);
}

test "artwork: só um link de emoji vai como o endereço sozinho" {
    var m: [256]u8 = undefined;
    const one = emojiMarkdown(&m, 10, false, "wave_hi").?;
    try tt.expectEqualStrings("https://cdn.discordapp.com/emojis/10.webp?size=48&quality=lossless", soUmLink(one).?);
    var spaced: [300]u8 = undefined;
    try tt.expect(soUmLink(std.fmt.bufPrint(&spaced, "  {s}\n", .{one}) catch unreachable) != null);
    var two: [600]u8 = undefined;
    try tt.expect(soUmLink(std.fmt.bufPrint(&two, "{s} {s}", .{ one, one }) catch unreachable) == null);
    try tt.expect(soUmLink(std.fmt.bufPrint(&two, "oi {s}", .{one}) catch unreachable) == null);
    try tt.expect(soUmLink(std.fmt.bufPrint(&two, "{s} oi", .{one}) catch unreachable) == null);
    try tt.expect(soUmLink("[a](https://example.com/x.webp)") == null);
    try tt.expect(soUmLink("[](https://cdn.discordapp.com/emojis/10.webp?size=48&quality=lossless)") == null);
    try tt.expect(soUmLink("[a](https://cdn.discordapp.com/emojis/10.webp?size=48&quality=lossless") == null);
    try tt.expect(soUmLink("https://cdn.discordapp.com/emojis/10.webp?size=48&quality=lossless") == null);
    try tt.expect(soUmLink("   ") == null);
}

test "artwork: limites da figurinha baixada e convertida" {
    try tt.expect(cabeBaixada(0, max_baixada, -1));
    try tt.expect(!cabeBaixada(1, max_baixada, -1));
    try tt.expect(!cabeBaixada(0, 10, max_baixada + 1));
    try tt.expect(cabeBaixada(100, 10, max_baixada));
    try tt.expect(usaWebp(1000, 2));
    try tt.expect(!usaWebp(1000, 1));
    try tt.expect(!usaWebp(1000, max_quadros + 1));
    try tt.expect(usaWebp(max_webp, max_quadros));
    try tt.expect(!usaWebp(max_webp + 1, 10));
    try tt.expect(!usaWebp(0, 10));
    // Cabe em 160 sem mudar a proporção, e o pequeno fica como está.
    try tt.expectEqual([2]u32{ 160, 160 }, caber(320, 320, lado_figurinha));
    try tt.expectEqual([2]u32{ 160, 80 }, caber(320, 160, lado_figurinha));
    try tt.expectEqual([2]u32{ 1, 160 }, caber(1, 4000, lado_figurinha));
    try tt.expectEqual([2]u32{ 100, 50 }, caber(100, 50, lado_figurinha));
    try tt.expectEqual([2]u32{ 0, 0 }, caber(0, 50, lado_figurinha));
}

test "artwork: o tipo, o tamanho e o nome do anexo" {
    const png = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\xa0\x00\x00\x00\x50";
    try tt.expectEqual(Tipo.png, tipo(png).?);
    try tt.expectEqual([2]u32{ 160, 80 }, tamanho(png).?);
    const gif = "GIF89a\xa0\x00\x78\x00";
    try tt.expectEqual(Tipo.gif, tipo(gif).?);
    try tt.expectEqual([2]u32{ 160, 120 }, tamanho(gif).?);
    try tt.expectEqual(Tipo.webp, tipo("RIFF\x10\x00\x00\x00WEBPVP8L").?);
    try tt.expect(tipo("<!DOCTYPE html>") == null);
    try tt.expect(tamanho("\x89PNG\r\n\x1a\n") == null);
    var b: [48]u8 = undefined;
    try tt.expectEqualStrings("sticker-20.webp", nomeArquivo(&b, 20, Tipo.webp.ext()).?);
}
