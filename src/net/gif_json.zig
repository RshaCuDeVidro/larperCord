//! As listas de GIFs do Discord (sem rede, para dar para testar): GET /gifs/search e
//! /gifs/trending-gifs mandam a lista solta; /gifs/trending manda as categorias e a lista
//! em `gifs`. Cada GIF traz quatro endereços: `url` (a página, que vai na mensagem), `src`
//! (no formato pedido em `media_format`), `gif_src` (em GIF, ou o WebP no KLIPY) e
//! `preview` (a imagem parada).
//!
//! O Discord trocou o Tenor pelo KLIPY, e no KLIPY esses campos não seguem o Tenor: o
//! `src` dos em alta pode vir em MP4 mesmo pedindo WebP, e o `preview` é o GIF inteiro,
//! de vários MB. As imagens não abrem vídeo, e o seletor desenhava o `preview`: os
//! quadrados ficavam só com o nome. Aqui sai o que o quadrado consegue desenhar:
//!   - `src`: o que anima com o mouse em cima, sempre uma imagem quando existe uma
//!     (o `src` pedido; senão o `gif_src`, o WebP antes do GIF);
//!   - `preview`: a imagem parada do Tenor (PNG/JPG). O GIF inteiro do KLIPY sai quando há
//!     `src` em imagem: o quadrado mostra o primeiro quadro dele, bem menor.
const std = @import("std");
const j = @import("jsonx.zig");
const Value = std.json.Value;

/// A lista de GIFs do corpo: a solta (busca, trending-gifs) ou a de `gifs` (/gifs/trending).
pub fn items(v: Value) []const Value {
    return switch (v) {
        .array => j.array(v),
        .object => j.array(j.get(v, "gifs")),
        else => &.{},
    };
}

/// Os campos de um GIF da lista, apontando para o JSON (quem guarda copia). null: sem
/// página ou sem nada que dê para desenhar.
pub const Fields = struct {
    url: []const u8,
    src: []const u8,
    preview: []const u8,
    title: []const u8,
    /// O `gif_src` quando é imagem (o GIF ou WebP inteiro), para a legenda nos GIFs.
    full: []const u8,
    width: u16,
    height: u16,
};

pub fn fields(it: Value) ?Fields {
    const url = j.str(j.get(it, "url")) orelse return null;
    if (url.len == 0) return null;
    const src = nonEmpty(j.str(j.get(it, "src")));
    const gif_src = nonEmpty(j.str(j.get(it, "gif_src")));
    const preview = nonEmpty(j.str(j.get(it, "preview")));
    const t = tile(src, gif_src, preview) orelse return null;
    return .{
        .url = url,
        .src = t.src,
        .preview = t.preview,
        .title = j.str(j.get(it, "title")) orelse "",
        .full = if (gif_src) |g| (if (kind(g).image) g else "") else "",
        .width = @intCast(std.math.clamp(j.int(j.get(it, "width")) orelse 0, 0, 65535)),
        .height = @intCast(std.math.clamp(j.int(j.get(it, "height")) orelse 0, 0, 65535)),
    };
}

pub const Tile = struct { src: []const u8, preview: []const u8 };

/// O que o quadrado do seletor anima (`src`) e mostra parado (`preview`, "" = o primeiro
/// quadro do `src`). null: nenhum endereço.
pub fn tile(src: ?[]const u8, gif_src: ?[]const u8, preview: ?[]const u8) ?Tile {
    const moving = pick(src, gif_src) orelse src orelse gif_src orelse return if (preview) |p| .{ .src = p, .preview = p } else null;
    const still = preview orelse "";
    // O preview animado (o GIF inteiro do KLIPY) só fica quando não há imagem que anime.
    const heavy = still.len > 0 and animated(still) and !kind(moving).video;
    return .{ .src = moving, .preview = if (heavy) "" else still };
}

/// A imagem que anima: o `src` pedido se for imagem; senão o `gif_src` (WebP ou GIF).
fn pick(src: ?[]const u8, gif_src: ?[]const u8) ?[]const u8 {
    if (src) |s| if (kind(s).image) return s;
    if (gif_src) |g| if (kind(g).image) return g;
    return null;
}

fn nonEmpty(s: ?[]const u8) ?[]const u8 {
    const v = s orelse return null;
    return if (v.len == 0) null else v;
}

const Kind = struct { image: bool = false, video: bool = false };

/// Pela extensão do caminho (sem a query). Sem extensão conhecida: nem um nem outro.
fn kind(url: []const u8) Kind {
    const path = url[0 .. std.mem.indexOfAny(u8, url, "?#") orelse url.len];
    const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse return .{};
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| if (slash > dot) return .{};
    const ext = path[dot + 1 ..];
    for ([_][]const u8{ "gif", "webp", "png", "jpg", "jpeg", "avif" }) |e| if (std.ascii.eqlIgnoreCase(ext, e)) return .{ .image = true };
    for ([_][]const u8{ "mp4", "webm", "mov" }) |e| if (std.ascii.eqlIgnoreCase(ext, e)) return .{ .video = true };
    return .{};
}

fn animated(url: []const u8) bool {
    const path = url[0 .. std.mem.indexOfAny(u8, url, "?#") orelse url.len];
    return std.ascii.endsWithIgnoreCase(path, ".gif") or std.ascii.endsWithIgnoreCase(path, ".webp");
}

// --- Testes -------------------------------------------------------------------------

const T = struct {
    fn parse(arena: std.mem.Allocator, body: []const u8) ![]const Value {
        const v = try std.json.parseFromSliceLeaky(Value, arena, body, .{});
        return items(v);
    }
};

test "gif em alta do klipy: o src em mp4 e o preview gigante viram o webp do gif_src" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // GET /gifs/trending-gifs?media_format=tinywebp, como chega hoje (KLIPY).
    const body =
        \\[{"id":"7710154922113486","title":"Happy Dance","url":"https://klipy.com/gifs/happy-dance-2",
        \\"src":"https://static.klipy.com/ii/935d7ab9d8c6202580a668421940ec81/14/af/MCCBoQlZ.mp4",
        \\"gif_src":"https://static.klipy.com/ii/935d7ab9d8c6202580a668421940ec81/14/af/eUbp2uNc.webp",
        \\"preview":"https://static.klipy.com/ii/935d7ab9d8c6202580a668421940ec81/14/af/um0L4dFH.gif",
        \\"width":498,"height":280},
        \\{"id":42,"url":"https://klipy.com/gifs/wave","src":"https://static.klipy.com/ii/a/b/c/x.mp4",
        \\"gif_src":"https://static.klipy.com/ii/a/b/c/y.gif","width":320,"height":240}]
    ;
    const list = try T.parse(arena.allocator(), body);
    try std.testing.expectEqual(2, list.len);
    const a = fields(list[0]).?;
    try std.testing.expectEqualStrings("https://klipy.com/gifs/happy-dance-2", a.url);
    try std.testing.expectEqualStrings("https://static.klipy.com/ii/935d7ab9d8c6202580a668421940ec81/14/af/eUbp2uNc.webp", a.src);
    // O GIF inteiro não é baixado para o quadrado: o primeiro quadro do WebP basta.
    try std.testing.expectEqualStrings("", a.preview);
    try std.testing.expectEqualStrings("Happy Dance", a.title);
    try std.testing.expectEqual(498, a.width);
    try std.testing.expectEqual(280, a.height);
    // A legenda baixa o WebP inteiro.
    try std.testing.expectEqualStrings("https://static.klipy.com/ii/935d7ab9d8c6202580a668421940ec81/14/af/eUbp2uNc.webp", a.full);
    // Sem preview e com o gif_src em GIF: anima pelo GIF.
    const b = fields(list[1]).?;
    try std.testing.expectEqualStrings("https://static.klipy.com/ii/a/b/c/y.gif", b.src);
    try std.testing.expectEqualStrings("", b.preview);
    try std.testing.expectEqualStrings("", b.title);
}

test "gif da busca: o webp pedido anima e a prévia parada do tenor fica" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // GET /gifs/search?media_format=tinywebp, no formato do Tenor: nada muda.
    const body =
        \\[{"id":"16750982996130936929","title":"Peace Out","url":"https://tenor.com/view/peace-out-gif-16750982996130936929",
        \\"src":"https://media.tenor.com/6HdySNL-OGEAAAA1/peace-out.webp",
        \\"gif_src":"https://media.tenor.com/6HdySNL-OGEAAAAC/peace-out.gif",
        \\"preview":"https://media.tenor.com/6HdySNL-OGEAAAAD/peace-out.png","width":498,"height":373},
        \\{"id":"t","url":"https://klipy.com/gifs/t","src":"https://static.klipy.com/s/t-tiny.webp?x=1",
        \\"gif_src":"https://static.klipy.com/s/t.webp","preview":"https://static.klipy.com/s/t.gif","width":320,"height":240}]
    ;
    const list = try T.parse(arena.allocator(), body);
    const a = fields(list[0]).?;
    try std.testing.expectEqualStrings("https://media.tenor.com/6HdySNL-OGEAAAA1/peace-out.webp", a.src);
    try std.testing.expectEqualStrings("https://media.tenor.com/6HdySNL-OGEAAAAD/peace-out.png", a.preview);
    // O GIF inteiro do Tenor, para a legenda.
    try std.testing.expectEqualStrings("https://media.tenor.com/6HdySNL-OGEAAAAC/peace-out.gif", a.full);
    // KLIPY com o formato pedido: o WebP pequeno, e o GIF inteiro fica de fora.
    const b = fields(list[1]).?;
    try std.testing.expectEqualStrings("https://static.klipy.com/s/t-tiny.webp?x=1", b.src);
    try std.testing.expectEqualStrings("", b.preview);
}

test "gif: a lista de /gifs/trending vem em gifs, e o que não dá para desenhar sai" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const body =
        \\{"categories":[{"name":"happy","src":"https://static.klipy.com/c/happy.mp4"}],
        \\"gifs":[{"id":"s","url":"https://klipy.com/gifs/s","src":"https://static.klipy.com/s/s.mp4","gif_src":"https://static.klipy.com/s/s.webp","width":320,"height":240}]}
    ;
    const list = try T.parse(arena.allocator(), body);
    try std.testing.expectEqual(1, list.len);
    try std.testing.expectEqualStrings("https://static.klipy.com/s/s.webp", fields(list[0]).?.src);
    try std.testing.expectEqual(0, (try T.parse(arena.allocator(), "{}")).len);
    try std.testing.expectEqual(0, (try T.parse(arena.allocator(), "\"x\"")).len);
    // Sem página ou sem endereço nenhum: fora.
    const bad = try T.parse(arena.allocator(),
        \\[{"url":"","src":"https://static.klipy.com/a.webp"},{"url":"https://klipy.com/gifs/b"},
        \\{"url":"https://klipy.com/gifs/c","src":"","gif_src":"","preview":""}]
    );
    for (bad) |it| try std.testing.expect(fields(it) == null);
    // Só vídeo: fica o vídeo (o quadrado mostra o nome, como antes), e só a prévia: ela.
    const t1 = tile("https://static.klipy.com/a.mp4", null, null).?;
    try std.testing.expectEqualStrings("https://static.klipy.com/a.mp4", t1.src);
    const t2 = tile("https://static.klipy.com/a.mp4", null, "https://static.klipy.com/a.gif").?;
    try std.testing.expectEqualStrings("https://static.klipy.com/a.gif", t2.preview);
    const t3 = tile(null, null, "https://static.klipy.com/p.png").?;
    try std.testing.expectEqualStrings("https://static.klipy.com/p.png", t3.src);
    try std.testing.expect(tile(null, null, null) == null);
}
