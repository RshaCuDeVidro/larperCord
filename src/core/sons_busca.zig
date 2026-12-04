//! Buscar sons para a mesa de som nos sites de botões de som: o MyInstants (HTML feito no
//! servidor, lido por âncoras de texto, sem parser de HTML) e o SoundButtonsWorld (a API
//! JSON que o próprio site usa). Aqui só o que não depende de rede nem de SDL (testado em
//! `zig build test`):
//!
//!   - o endereço de cada pedido: o site, o que se quer (os do momento, uma busca ou uma
//!     categoria), a região e o idioma do MyInstants e a página;
//!   - a leitura da resposta, com "não achou nada" (404 no MyInstants, `searchFound: false`
//!     no SoundButtonsWorld) separado de "o site está fora" e de "o site mudou";
//!   - os endereços que podem ser seguidos (só HTTPS e só os dois sites);
//!   - um cache pequeno, na memória, das páginas já vistas;
//!   - o som baixado: os limites da mesa (10 MB e 60 s), o nome da cópia na pasta da mesa
//!     e a entrada na lista, com o nome que o site dá.
//!
//! A rede entra por `rede.get(gpa, url, max, out)`, que devolve o status: no app é o curl
//! (net/sons_busca_net.zig), na demonstração e nos testes um falso com respostas guardadas
//! (sons_busca_amostras/). Quem desenha é ui/sons_busca_ui.zig.
const std = @import("std");
const mesa = @import("mesa_som.zig");

pub const Fonte = enum(u8) { myinstants, soundbuttonsworld };
pub const Tipo = enum(u8) { alta, busca, categoria };

pub const mi_base = "https://www.myinstants.com";
pub const sbw_base = "https://soundbuttonsworld.com";
pub const sbw_por_pagina = 40;
pub const sbw_categorias_url = sbw_base ++ "/api/categories/getall";
/// Teto de uma página de resultados (a do MyInstants tem uns 100 KB).
pub const max_pagina: usize = 4 << 20;
/// Teto da lista de categorias do SoundButtonsWorld (tem uns 2 KB).
pub const max_categorias: usize = 256 << 10;
/// O texto da busca ou o nome da categoria, em bytes.
pub const texto_max = 64;
pub const url_max = 600;
/// O nome que o site dá a um som (a mesa corta em `mesa.name_max` ao pôr na lista).
pub const nome_max = 160;

/// As regiões do MyInstants ("bombando em…"): o código do país, como vai no endereço.
pub const regioes = [_]*const [2]u8{ "us", "br", "pt", "mx", "ar", "es", "gb", "fr", "de", "it", "jp", "in" };

/// As categorias do MyInstants, como vão no endereço (as mesmas em todos os idiomas).
pub const categorias_mi = [_][]const u8{ "memes", "reactions", "games", "movies", "music", "tiktok trends", "viral", "sound effects", "anime & manga", "television", "pranks", "sports", "politics", "whatsapp audios" };

/// Os idiomas em que o MyInstants tem páginas (o resto vê a inglesa).
const idiomas_mi = [_]*const [2]u8{ "de", "en", "es", "fr", "hi", "it", "ja", "ko", "nl", "pt", "ru" };

/// O idioma das páginas do MyInstants para o idioma da interface ("pt", "ja", "pt-BR"…).
pub fn idiomaSite(ui_code: []const u8) *const [2]u8 {
    if (ui_code.len >= 2) for (idiomas_mi) |l| if (std.ascii.eqlIgnoreCase(ui_code[0..2], l)) return l;
    return "en";
}

/// A região de começo (o índice em `regioes`): Brasil com a interface em português ou o
/// sistema no Brasil, senão Estados Unidos.
pub fn regiaoPadrao(ui_code: []const u8, sys_country: []const u8) usize {
    const pt = ui_code.len >= 2 and std.ascii.eqlIgnoreCase(ui_code[0..2], "pt") and
        (ui_code.len == 2 or std.ascii.eqlIgnoreCase(ui_code, "pt-BR"));
    if (pt or std.ascii.eqlIgnoreCase(sys_country, "BR")) return 1;
    return 0;
}

/// O nome que aparece de uma categoria do SoundButtonsWorld ("Memes Soundboard" → "Memes").
pub fn nomeCategoriaSbw(nome: []const u8) []const u8 {
    const fim = " soundboard";
    if (nome.len > fim.len and std.ascii.eqlIgnoreCase(nome[nome.len - fim.len ..], fim)) return nome[0 .. nome.len - fim.len];
    return nome;
}

// --- O pedido e o endereço ----------------------------------------------------------------

pub const Pedido = struct {
    fonte: Fonte = .myinstants,
    tipo: Tipo = .alta,
    /// O texto da busca ou a categoria (como o site escreve, antes de codificar).
    texto_buf: [texto_max]u8 = undefined,
    texto_len: u8 = 0,
    /// Só no MyInstants: o país dos "do momento" e das categorias, e o idioma das páginas.
    regiao: [2]u8 = "us".*,
    idioma: [2]u8 = "en".*,
    pagina: u32 = 1,

    pub fn texto(p: *const Pedido) []const u8 {
        return p.texto_buf[0..p.texto_len];
    }

    pub fn setTexto(p: *Pedido, v: []const u8) void {
        const limpo = std.mem.trim(u8, v, " \t\r\n");
        const n = cortar(limpo, texto_max);
        @memcpy(p.texto_buf[0..n], limpo[0..n]);
        p.texto_len = @intCast(n);
    }

    /// O mesmo pedido, tirando a página.
    pub fn mesmaConsulta(a: *const Pedido, b: *const Pedido) bool {
        if (a.fonte != b.fonte or a.tipo != b.tipo or !std.mem.eql(u8, a.texto(), b.texto())) return false;
        // A região e o idioma só existem no MyInstants.
        return a.fonte == .soundbuttonsworld or (std.mem.eql(u8, &a.regiao, &b.regiao) and std.mem.eql(u8, &a.idioma, &b.idioma));
    }

    /// O endereço da página `pagina`. null: não coube em `buf`.
    pub fn url(p: *const Pedido, buf: []u8) ?[]const u8 {
        var e: Escrita = .{ .buf = buf };
        const pg = @max(p.pagina, 1);
        switch (p.fonte) {
            .myinstants => {
                e.put(mi_base ++ "/");
                e.put(&p.idioma);
                switch (p.tipo) {
                    .alta => {
                        // A primeira é a página de entrada da região; as outras o site manda
                        // (302) para /trending/, e quem baixa segue.
                        e.put("/index/");
                        e.put(&p.regiao);
                        e.put("/");
                        if (pg > 1) e.print("?page={d}", .{pg});
                    },
                    .busca => {
                        e.put("/search/?name=");
                        e.enc(p.texto(), false);
                        e.print("&page={d}", .{pg});
                    },
                    .categoria => {
                        e.put("/categories/");
                        e.enc(p.texto(), false);
                        e.put("/");
                        e.put(&p.regiao);
                        e.print("/?page={d}", .{pg});
                    },
                }
            },
            .soundbuttonsworld => switch (p.tipo) {
                .alta => e.print(sbw_base ++ "/api/memes/trends?page={d}&pageSize={d}", .{ pg, sbw_por_pagina }),
                .busca => {
                    e.print(sbw_base ++ "/api/memes/search?page={d}&pageSize={d}&q=", .{ pg, sbw_por_pagina });
                    e.enc(p.texto(), false);
                },
                .categoria => {
                    // A API filtra pelo nome da categoria em minúsculas ("memes soundboard").
                    e.print(sbw_base ++ "/api/memes/getall?page={d}&pageSize={d}&category=", .{ pg, sbw_por_pagina });
                    e.enc(p.texto(), true);
                },
            },
        }
        return e.fim();
    }
};

/// Escreve um endereço num buffer, aos pedaços; passou do fim, `fim` dá null.
const Escrita = struct {
    buf: []u8,
    n: usize = 0,
    ok: bool = true,

    fn put(e: *Escrita, s: []const u8) void {
        if (!e.ok or e.n + s.len > e.buf.len) {
            e.ok = false;
            return;
        }
        @memcpy(e.buf[e.n..][0..s.len], s);
        e.n += s.len;
    }

    fn print(e: *Escrita, comptime fmt: []const u8, args: anytype) void {
        if (!e.ok) return;
        const s = std.fmt.bufPrint(e.buf[e.n..], fmt, args) catch {
            e.ok = false;
            return;
        };
        e.n += s.len;
    }

    /// Codificação de porcentagem (tudo menos letras, números e `-_.~`); `lower` passa as
    /// letras ASCII para minúsculas.
    fn enc(e: *Escrita, s: []const u8, lower: bool) void {
        for (s) |ch0| {
            const ch = if (lower) std.ascii.toLower(ch0) else ch0;
            if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~') {
                e.put(&[_]u8{ch});
            } else e.print("%{X:0>2}", .{ch});
        }
    }

    fn fim(e: *const Escrita) ?[]const u8 {
        return if (e.ok) e.buf[0..e.n] else null;
    }
};

/// Quantos bytes de `s` cabem em `max` sem partir um caractere UTF-8.
fn cortar(s: []const u8, max: usize) usize {
    if (s.len <= max) return s.len;
    var k = max;
    while (k > 0 and (s[k] & 0xC0) == 0x80) k -= 1;
    return k;
}

// --- Para onde a rede pode ir ---------------------------------------------------------------

const hosts = [_][]const u8{ "www.myinstants.com", "myinstants.com", "soundbuttonsworld.com", "www.soundbuttonsworld.com" };

/// O endereço é HTTPS e de um dos dois sites (o que vale para os pedidos, os sons e os
/// redirecionamentos: nada daqui conecta o app a outro servidor).
pub fn hostPermitido(url: []const u8) bool {
    const pre = "https://";
    if (url.len <= pre.len or !std.ascii.eqlIgnoreCase(url[0..pre.len], pre)) return false;
    const resto = url[pre.len..];
    const fim = std.mem.indexOfAny(u8, resto, "/?#") orelse resto.len;
    const autoridade = resto[0..fim];
    // Sem usuário@ nem porta: só o nome.
    if (std.mem.indexOfAny(u8, autoridade, "@:\\") != null) return false;
    for (url) |ch| if (ch <= 0x20 or ch == 0x7f) return false;
    for (hosts) |h| if (std.ascii.eqlIgnoreCase(autoridade, h)) return true;
    return false;
}

/// O destino de um redirecionamento (`Location`) a partir de `atual`: absoluto, sem o
/// esquema ("//host/…") ou só o caminho ("/pt/trending/br/?page=2"). null: outro formato,
/// ou um destino fora dos dois sites.
pub fn destino(buf: []u8, atual: []const u8, location: []const u8) ?[]const u8 {
    const loc = std.mem.trim(u8, location, " \t\r\n");
    const out = if (std.mem.startsWith(u8, loc, "//"))
        std.fmt.bufPrint(buf, "https:{s}", .{loc}) catch return null
    else if (std.mem.startsWith(u8, loc, "/")) blk: {
        if (!hostPermitido(atual)) return null;
        const resto = atual["https://".len..];
        const fim = std.mem.indexOfAny(u8, resto, "/?#") orelse resto.len;
        break :blk std.fmt.bufPrint(buf, "https://{s}{s}", .{ resto[0..fim], loc }) catch return null;
    } else std.fmt.bufPrint(buf, "{s}", .{loc}) catch return null;
    return if (hostPermitido(out)) out else null;
}

// --- Os resultados ----------------------------------------------------------------------------

pub const Item = struct {
    nome: []u8,
    /// O arquivo de som (sempre num dos dois sites).
    audio: []u8,
    /// A página do som no site ("" se o site não deu).
    pagina: []u8,
    /// A cor do botão no site (0xRRGGBB).
    cor: u32,

    pub fn deinit(i: *const Item, gpa: std.mem.Allocator) void {
        gpa.free(i.nome);
        gpa.free(i.audio);
        gpa.free(i.pagina);
    }

    pub fn clone(i: *const Item, gpa: std.mem.Allocator) !Item {
        const nome = try gpa.dupe(u8, i.nome);
        errdefer gpa.free(nome);
        const audio = try gpa.dupe(u8, i.audio);
        errdefer gpa.free(audio);
        return .{ .nome = nome, .audio = audio, .pagina = try gpa.dupe(u8, i.pagina), .cor = i.cor };
    }
};

pub const Pagina = struct {
    itens: std.ArrayList(Item) = .empty,
    /// O site tem uma página depois desta.
    mais: bool = false,

    pub fn deinit(p: *Pagina, gpa: std.mem.Allocator) void {
        for (p.itens.items) |*i| i.deinit(gpa);
        p.itens.deinit(gpa);
        p.* = .{};
    }

    pub fn clone(p: *const Pagina, gpa: std.mem.Allocator) !Pagina {
        var out: Pagina = .{ .mais = p.mais };
        errdefer out.deinit(gpa);
        try out.itens.ensureTotalCapacity(gpa, p.itens.items.len);
        for (p.itens.items) |*i| out.itens.appendAssumeCapacity(try i.clone(gpa));
        return out;
    }
};

/// `Rede`: sem conexão (ou cancelado). `Site`: o site respondeu com erro (fora do ar, um
/// desafio do Cloudflare). `Mudou`: respondeu, mas não do jeito que sabemos ler.
pub const Erro = error{ Rede, Site, Mudou, OutOfMemory };

/// O que `rede.get` pode dar além do status.
pub const GetErro = error{ Rede, TooBig, Cancelado, OutOfMemory };

/// A resposta de `p` (o status e o corpo) como uma página de resultados.
pub fn ler(gpa: std.mem.Allocator, p: *const Pedido, status: u16, corpo: []const u8) Erro!Pagina {
    var out: Pagina = .{};
    errdefer out.deinit(gpa);
    switch (p.fonte) {
        .myinstants => {
            // O MyInstants responde 404 quando a busca não acha nada e depois da última página.
            if (status == 404) return out;
            if (status != 200) return error.Site;
            out.mais = try parseMyInstants(gpa, corpo, &out.itens);
        },
        .soundbuttonsworld => {
            if (status != 200) return error.Site;
            out.mais = try parseSoundButtons(gpa, corpo, p.pagina, &out.itens);
        },
    }
    return out;
}

/// Pede `p` por `rede` e lê a resposta.
pub fn buscar(gpa: std.mem.Allocator, rede: anytype, p: *const Pedido) Erro!Pagina {
    var ub: [url_max]u8 = undefined;
    const u = p.url(&ub) orelse return error.Site;
    var corpo: std.ArrayList(u8) = .empty;
    defer corpo.deinit(gpa);
    const status = rede.get(gpa, u, max_pagina, &corpo) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        // Uma página de resultados de mais de 4 MB não é a página que conhecemos.
        error.TooBig => error.Mudou,
        error.Rede, error.Cancelado => error.Rede,
    };
    return ler(gpa, p, status, corpo.items);
}

// --- MyInstants -------------------------------------------------------------------------------

/// Põe em `out` cada som da página. Devolve se o site tem mais páginas (a rolagem infinita
/// dele pede `?page=N+1`; passou da última, 404). `error.Mudou`: a página não tem a lista
/// de sons, ou tem e nenhum dá para ler.
pub fn parseMyInstants(gpa: std.mem.Allocator, html: []const u8, out: *std.ArrayList(Item)) Erro!bool {
    const marker = "<div class=\"instant\">";
    var pos = std.mem.indexOf(u8, html, marker) orelse {
        // A lista vazia ainda tem o lugar dela.
        if (std.mem.indexOf(u8, html, "instants_container") != null) return false;
        return error.Mudou;
    };
    const antes = out.items.len;
    while (true) {
        const next = std.mem.indexOfPos(u8, html, pos + marker.len, marker);
        const bloco = html[pos .. next orelse html.len];
        if (try lerInstant(gpa, bloco)) |item| {
            out.append(gpa, item) catch |e| {
                item.deinit(gpa);
                return e;
            };
        }
        pos = next orelse break;
    }
    if (out.items.len == antes) return error.Mudou;
    return std.mem.indexOf(u8, html, "infiniteScroll") != null or std.mem.indexOf(u8, html, "rel=\"next\"") != null;
}

/// Um `<div class="instant">`: o MP3 do `play('…')`, o nome do link, a página e a cor da
/// bolinha. null: sem som que dê para baixar daqui.
fn lerInstant(gpa: std.mem.Allocator, bloco: []const u8) error{OutOfMemory}!?Item {
    const mp3 = entre(bloco, "onclick=\"play('", "'") orelse return null;
    if (mp3.len == 0 or mp3.len > url_max - mi_base.len) return null;
    const audio = if (mp3[0] == '/' and (mp3.len < 2 or mp3[1] != '/'))
        try std.mem.concat(gpa, u8, &.{ mi_base, mp3 })
    else if (hostPermitido(mp3))
        try gpa.dupe(u8, mp3)
    else
        return null;
    errdefer gpa.free(audio);
    if (!hostPermitido(audio)) {
        gpa.free(audio);
        return null;
    }
    // Sem o link, o nome do arquivo ("/media/sounds/faaah.mp3" → "faaah").
    const cru = entre(bloco, "class=\"instant-link link-secondary\">", "</a>") orelse arquivoSemExtensao(mp3);
    const nome = try limparNome(gpa, cru);
    errdefer gpa.free(nome);
    const href = entre(bloco, "<a href=\"", "\"") orelse "";
    const pagina = if (href.len > 1 and href[0] == '/' and href[1] != '/' and href.len < url_max)
        try std.mem.concat(gpa, u8, &.{ mi_base, href })
    else
        try gpa.dupe(u8, if (hostPermitido(href)) href else "");
    const cor_txt = std.mem.trim(u8, entre(bloco, "background-color:", ";") orelse "", " ");
    return .{ .nome = nome, .audio = audio, .pagina = pagina, .cor = corHex(cor_txt) orelse 0xEF4444 };
}

fn entre(s: []const u8, comeco: []const u8, fim: []const u8) ?[]const u8 {
    const a = std.mem.indexOf(u8, s, comeco) orelse return null;
    const de = a + comeco.len;
    const b = std.mem.indexOfPos(u8, s, de, fim) orelse return null;
    return s[de..b];
}

fn arquivoSemExtensao(path: []const u8) []const u8 {
    const barra = std.mem.lastIndexOfScalar(u8, path, '/');
    var base = if (barra) |i| path[i + 1 ..] else path;
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |ponto| if (ponto > 0) {
        base = base[0..ponto];
    };
    return base;
}

fn corHex(s: []const u8) ?u32 {
    if (s.len != 7 or s[0] != '#') return null;
    return std.fmt.parseInt(u32, s[1..], 16) catch null;
}

/// O nome que veio do site: as entidades do HTML decodificadas, sem caracteres de controle
/// nem espaço nas pontas, e cortado em `nome_max`. Vazio vira "?".
fn limparNome(gpa: std.mem.Allocator, cru: []const u8) error{OutOfMemory}![]u8 {
    const dec = try decodeEntities(gpa, std.mem.trim(u8, cru, " \n\r\t"));
    defer gpa.free(dec);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var espaco = false;
    for (dec) |ch| {
        // Quebras e tabs viram um espaço só.
        if (ch < 0x20 or ch == 0x7f) {
            espaco = true;
            continue;
        }
        if (espaco and out.items.len > 0) try out.append(gpa, ' ');
        espaco = false;
        try out.append(gpa, ch);
    }
    const limpo = std.mem.trim(u8, out.items, " ");
    if (limpo.len == 0) return gpa.dupe(u8, "?");
    return gpa.dupe(u8, limpo[0..cortar(limpo, nome_max)]);
}

/// As entidades que o HTML do Django escreve (&amp; &#x27; &#39; …).
pub fn decodeEntities(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '&') if (std.mem.indexOfScalarPos(u8, s, i, ';')) |semi| if (semi - i <= 10) {
            const ent = s[i + 1 .. semi];
            const nomeada: ?[]const u8 = if (std.mem.eql(u8, ent, "amp")) "&" else if (std.mem.eql(u8, ent, "lt")) "<" else if (std.mem.eql(u8, ent, "gt")) ">" else if (std.mem.eql(u8, ent, "quot")) "\"" else if (std.mem.eql(u8, ent, "apos")) "'" else if (std.mem.eql(u8, ent, "nbsp")) " " else null;
            if (nomeada) |n| {
                try out.appendSlice(gpa, n);
                i = semi + 1;
                continue;
            }
            if (ent.len > 1 and ent[0] == '#') {
                const cp = if (ent[1] == 'x' or ent[1] == 'X')
                    std.fmt.parseInt(u21, ent[2..], 16) catch null
                else
                    std.fmt.parseInt(u21, ent[1..], 10) catch null;
                if (cp) |code| {
                    var tmp: [4]u8 = undefined;
                    if (std.unicode.utf8Encode(code, &tmp)) |n| {
                        try out.appendSlice(gpa, tmp[0..n]);
                        i = semi + 1;
                        continue;
                    } else |_| {}
                }
            }
        };
        try out.append(gpa, s[i]);
        i += 1;
    }
    return out.toOwnedSlice(gpa);
}

// --- SoundButtonsWorld ------------------------------------------------------------------------

const SbwItem = struct {
    name: []const u8 = "",
    color: []const u8 = "",
    fileName: []const u8 = "",
    url: ?[]const u8 = null,
};

const SbwPagina = struct {
    total: u64 = 0,
    data: ?[]const SbwItem = null,
    searchFound: ?bool = null,
};

/// Um nome de arquivo dos envios (`uploads/<nome>`): sem pasta, sem subir de pasta.
fn arquivoSbwOk(nome: []const u8) bool {
    if (nome.len == 0 or nome.len > 200 or nome[0] == '.') return false;
    for (nome) |ch| if (ch <= 0x20 or ch == '/' or ch == '\\' or ch == '?' or ch == '#' or ch == '%' or ch >= 0x7f) return false;
    return true;
}

/// Põe em `out` os sons da resposta da API (página `pagina`). Devolve se há mais páginas.
pub fn parseSoundButtons(gpa: std.mem.Allocator, json: []const u8, pagina: u32, out: *std.ArrayList(Item)) Erro!bool {
    const parsed = std.json.parseFromSlice(SbwPagina, gpa, json, .{ .ignore_unknown_fields = true }) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Mudou,
    };
    defer parsed.deinit();
    const data = parsed.value.data orelse return error.Mudou;
    // Sem resultado, a API manda uns sons quaisquer com "searchFound": false.
    if (parsed.value.searchFound == false) return false;
    for (data) |it| {
        if (!arquivoSbwOk(it.fileName)) continue;
        const nome = try limparNome(gpa, it.name);
        errdefer gpa.free(nome);
        const audio = try std.mem.concat(gpa, u8, &.{ sbw_base, "/uploads/", it.fileName });
        errdefer gpa.free(audio);
        const slug = it.url orelse "";
        const slug_ok = slug.len > 0 and slug.len < 200 and std.mem.indexOfAny(u8, slug, "/\\?# \"") == null;
        const pagina_url = if (slug_ok) try std.mem.concat(gpa, u8, &.{ sbw_base, "/sound-button/", slug }) else try gpa.dupe(u8, "");
        errdefer gpa.free(pagina_url);
        try out.append(gpa, .{ .nome = nome, .audio = audio, .pagina = pagina_url, .cor = corSbw(it.color) });
    }
    return @as(u64, @max(pagina, 1)) * sbw_por_pagina < parsed.value.total;
}

/// As cores do site são nomes.
fn corSbw(nome: []const u8) u32 {
    const tabela = [_]struct { []const u8, u32 }{
        .{ "red", 0xEF4444 },   .{ "blue", 0x3B82F6 },   .{ "purple", 0xA855F7 },
        .{ "black", 0x475569 }, .{ "yellow", 0xEAB308 }, .{ "green", 0x22C55E },
        .{ "gray", 0x9CA3AF },  .{ "grey", 0x9CA3AF },   .{ "orange", 0xF97316 },
        .{ "pink", 0xEC4899 },  .{ "white", 0xE2E8F0 },
    };
    for (tabela) |e| if (std.ascii.eqlIgnoreCase(nome, e[0])) return e[1];
    return 0x6EC1FF;
}

/// As categorias do SoundButtonsWorld (`/api/categories/getall`), com o nome inteiro
/// ("Memes Soundboard", que é o que o filtro da API quer); a "RANDOM ROLL" é outra página.
pub fn parseSbwCategorias(gpa: std.mem.Allocator, json: []const u8, out: *std.ArrayList([]u8)) Erro!void {
    const Cat = struct { name: []const u8 = "", url: ?[]const u8 = null };
    const parsed = std.json.parseFromSlice([]const Cat, gpa, json, .{ .ignore_unknown_fields = true }) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Mudou,
    };
    defer parsed.deinit();
    const antes = out.items.len;
    for (parsed.value) |cat| {
        if (cat.url) |u| if (u.len > 0) continue;
        const nome = std.mem.trim(u8, cat.name, " ");
        if (nome.len == 0 or nome.len > texto_max) continue;
        const copia = try gpa.dupe(u8, nome);
        out.append(gpa, copia) catch |e| {
            gpa.free(copia);
            return e;
        };
    }
    if (out.items.len == antes) return error.Mudou;
}

/// Pede e lê as categorias do SoundButtonsWorld.
pub fn buscarCategorias(gpa: std.mem.Allocator, rede: anytype, out: *std.ArrayList([]u8)) Erro!void {
    var corpo: std.ArrayList(u8) = .empty;
    defer corpo.deinit(gpa);
    const status = rede.get(gpa, sbw_categorias_url, max_categorias, &corpo) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooBig => error.Mudou,
        error.Rede, error.Cancelado => error.Rede,
    };
    if (status != 200) return error.Site;
    return parseSbwCategorias(gpa, corpo.items, out);
}

// --- O cache ----------------------------------------------------------------------------------

/// As últimas páginas vistas, pelo endereço: voltar a uma busca ou categoria não pede de
/// novo. Pequeno e só na memória (some ao fechar o app).
pub const Cache = struct {
    pub const max = 12;

    ents: [max]Ent = @splat(.{}),
    relogio: u64 = 0,

    const Ent = struct { chave: ?[]u8 = null, pagina: Pagina = .{}, uso: u64 = 0 };

    pub fn get(c: *Cache, chave: []const u8) ?*const Pagina {
        for (&c.ents) |*e| if (e.chave) |k| if (std.mem.eql(u8, k, chave)) {
            c.relogio += 1;
            e.uso = c.relogio;
            return &e.pagina;
        };
        return null;
    }

    /// Guarda uma cópia de `p` (no lugar da mais velha, quando lota).
    pub fn put(c: *Cache, gpa: std.mem.Allocator, chave: []const u8, p: *const Pagina) error{OutOfMemory}!void {
        var copia = try p.clone(gpa);
        errdefer copia.deinit(gpa);
        const k = try gpa.dupe(u8, chave);
        // A mesma chave troca no lugar; senão um lugar vazio ou o usado há mais tempo.
        const alvo = blk: {
            for (c.ents, 0..) |e, i| if (e.chave) |old| if (std.mem.eql(u8, old, chave)) break :blk i;
            var velho: usize = 0;
            for (c.ents, 0..) |e, i| {
                if (e.chave == null) break :blk i;
                if (e.uso < c.ents[velho].uso) velho = i;
            }
            break :blk velho;
        };
        c.soltar(gpa, alvo);
        c.relogio += 1;
        c.ents[alvo] = .{ .chave = k, .pagina = copia, .uso = c.relogio };
    }

    fn soltar(c: *Cache, gpa: std.mem.Allocator, i: usize) void {
        if (c.ents[i].chave) |k| gpa.free(k);
        c.ents[i].pagina.deinit(gpa);
        c.ents[i] = .{};
    }

    pub fn limpar(c: *Cache, gpa: std.mem.Allocator) void {
        for (0..max) |i| c.soltar(gpa, i);
    }

    pub fn len(c: *const Cache) usize {
        var n: usize = 0;
        for (c.ents) |e| n += @intFromBool(e.chave != null);
        return n;
    }
};

// --- A prévia ---------------------------------------------------------------------------------

/// A prévia ("Ouvir (só você)") do lado da interface: qual som, se ainda está baixando e o
/// último que não tocou, com o motivo (a bolinha dele fica vermelha até tentar de novo). A
/// thread dos sons diz o resto (`Audio`); a rede responde com o número do pedido, e o que
/// chega de um pedido velho (trocou de som, parou) não toca.
pub const Previa = struct {
    url_buf: [url_max]u8 = undefined,
    url_len: usize = 0,
    baixando: bool = false,
    gen: u32 = 0,
    erro_buf: [url_max]u8 = undefined,
    erro_len: usize = 0,
    /// O motivo do último que não tocou (quem usa decide os números).
    motivo: u8 = 0,

    /// O que a thread dos sons diz da prévia: nada, decodificando ou tocando.
    pub const Audio = enum(u8) { parada = 0, esperando = 1, tocando = 2 };
    pub const Estado = enum { nada, carregando, tocando, falhou };

    pub fn url(p: *const Previa) []const u8 {
        return p.url_buf[0..p.url_len];
    }

    fn eh(p: *const Previa, u: []const u8) bool {
        return p.url_len > 0 and std.mem.eql(u8, p.url(), u);
    }

    fn falhouEm(p: *const Previa, u: []const u8) bool {
        return p.erro_len > 0 and std.mem.eql(u8, p.erro_buf[0..p.erro_len], u);
    }

    /// Como desenhar a bolinha do som `u`. Baixando ou decodificando, carregando.
    pub fn estado(p: *const Previa, u: []const u8, audio: Audio) Estado {
        if (p.eh(u)) {
            if (p.baixando) return .carregando;
            return switch (audio) {
                .parada => .nada,
                .esperando => .carregando,
                .tocando => .tocando,
            };
        }
        return if (p.falhouEm(u)) .falhou else .nada;
    }

    /// O motivo, se o som `u` foi o último que não tocou.
    pub fn motivoDe(p: *const Previa, u: []const u8) ?u8 {
        return if (p.falhouEm(u)) p.motivo else null;
    }

    fn marcar(p: *Previa, u: []const u8) bool {
        if (u.len == 0 or u.len > p.url_buf.len) return false;
        @memcpy(p.url_buf[0..u.len], u);
        p.url_len = u.len;
        // Tentar de novo tira o vermelho.
        if (p.falhouEm(u)) p.erro_len = 0;
        return true;
    }

    /// Pediu o som `u` à rede com o número `gen`. false: endereço comprido demais.
    pub fn pedir(p: *Previa, u: []const u8, gen: u32) bool {
        if (!p.marcar(u)) return false;
        p.baixando = true;
        p.gen = gen;
        return true;
    }

    /// O som `u` já estava baixado (o último ouvido): vai direto para a thread dos sons.
    pub fn jaBaixado(p: *Previa, u: []const u8) bool {
        if (!p.marcar(u)) return false;
        p.baixando = false;
        return true;
    }

    /// A rede entregou o pedido `gen`. true: é o de agora (toca); false: velho, joga fora.
    pub fn chegou(p: *Previa, gen: u32) bool {
        if (!p.baixando or gen != p.gen) return false;
        p.baixando = false;
        return true;
    }

    /// A rede não entregou o pedido `gen`. true: era o de agora (o vermelho fica nele).
    pub fn naoChegou(p: *Previa, gen: u32, motivo: u8) bool {
        if (!p.baixando or gen != p.gen) return false;
        p.falhar(motivo);
        return true;
    }

    /// A thread dos sons não tocou o de agora (o arquivo não abriu, sem saída de som).
    pub fn falhar(p: *Previa, motivo: u8) void {
        if (p.url_len == 0) return;
        @memcpy(p.erro_buf[0..p.url_len], p.url());
        p.erro_len = p.url_len;
        p.motivo = motivo;
        p.parar();
    }

    pub fn parar(p: *Previa) void {
        p.url_len = 0;
        p.baixando = false;
    }

    /// Algo pedido ou tocando (quem para precisa avisar a rede e a thread dos sons).
    pub fn ativa(p: *const Previa) bool {
        return p.url_len > 0;
    }
};

// --- O som baixado ----------------------------------------------------------------------------

/// Confere um som baixado com os limites da mesa: até `mesa.max_bytes` (10 MB) e
/// `mesa.max_ms` (60 s), num formato que ela toca. Devolve a duração, em ms.
pub fn conferirSom(gpa: std.mem.Allocator, bytes: []const u8) mesa.Error!u32 {
    if (bytes.len > mesa.max_bytes) return error.TooBig;
    return mesa.check(gpa, bytes, mesa.max_ms);
}

pub const ErroBaixar = mesa.Error || error{ Rede, Site, Proibido };

pub const Baixado = struct { bytes: []u8, ms: u32 };

/// Baixa o som por `rede`, até o teto da mesa, e confere. Os bytes são de quem chama.
pub fn baixarSom(gpa: std.mem.Allocator, rede: anytype, url: []const u8) ErroBaixar!Baixado {
    if (!hostPermitido(url)) return error.Proibido;
    var corpo: std.ArrayList(u8) = .empty;
    defer corpo.deinit(gpa);
    const status = rede.get(gpa, url, mesa.max_bytes, &corpo) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooBig => error.TooBig,
        error.Rede, error.Cancelado => error.Rede,
    };
    if (status != 200) return error.Site;
    const ms = try conferirSom(gpa, corpo.items);
    return .{ .bytes = try corpo.toOwnedSlice(gpa), .ms = ms };
}

/// O nome da cópia na pasta da mesa: o nome do site, sem barras nem o que algum sistema
/// recusa, com a extensão do formato de verdade (pelo começo do arquivo); "-2", "-3"…
/// quando a lista já tem um igual (`mesa.copyName`). "" se não deu.
pub fn nomeCopia(buf: []u8, nome_site: []const u8, bytes: []const u8, cfg: *const mesa.Config) []const u8 {
    const ext: []const u8 = switch (mesa.sniff(bytes) orelse .mp3) {
        .mp3 => ".mp3",
        .wav => ".wav",
        .ogg => ".ogg",
    };
    var tmp: [mesa.file_max]u8 = undefined;
    var n: usize = 0;
    const room = tmp.len - ext.len - 4;
    const fonte = nome_site[0..cortar(nome_site, room)];
    for (fonte) |ch| {
        tmp[n] = if (ch < 0x20 or ch == '/' or ch == '\\') '_' else ch;
        n += 1;
    }
    const stem = std.mem.trim(u8, tmp[0..n], " .");
    var base: [mesa.file_max]u8 = undefined;
    const com_ext = std.fmt.bufPrint(&base, "{s}{s}", .{ if (stem.len > 0) stem else "som", ext }) catch return "";
    const out = mesa.copyName(buf, com_ext, cfg);
    return if (mesa.safeName(out)) out else "";
}

pub const ErroAdd = mesa.Error || error{ Cheia, Gravar };

/// Põe na mesa um som já conferido (`conferirSom`): grava a cópia por `disco` (que tem
/// `gravar(nome, bytes) bool`: no app o SDL na pasta da mesa, nos testes a memória) e o
/// som entra no fim da lista com o nome do site. Devolve o lugar dele na lista.
pub fn adicionarConferido(cfg: *mesa.Config, nome_site: []const u8, bytes: []const u8, disco: anytype) ErroAdd!usize {
    if (cfg.n == mesa.max_sounds) return error.Cheia;
    var nb: [mesa.file_max]u8 = undefined;
    const arquivo = nomeCopia(&nb, nome_site, bytes, cfg);
    if (arquivo.len == 0) return error.Gravar;
    if (!disco.gravar(arquivo, bytes)) return error.Gravar;
    return cfg.add(nome_site, arquivo) orelse error.Cheia;
}

/// O mesmo, conferindo antes.
pub fn adicionar(gpa: std.mem.Allocator, cfg: *mesa.Config, nome_site: []const u8, bytes: []const u8, disco: anytype) ErroAdd!usize {
    if (cfg.n == mesa.max_sounds) return error.Cheia;
    _ = try conferirSom(gpa, bytes);
    return adicionarConferido(cfg, nome_site, bytes, disco);
}

// --- Testes -------------------------------------------------------------------------------------

const t = std.testing;
const pcm_dec = @import("audio_pcm.zig");
const arq = @import("som_arquivo.zig");

const amostra_mi = @embedFile("sons_busca_amostras/myinstants_br.html");
const amostra_sbw = @embedFile("sons_busca_amostras/sbw_trends.json");
const amostra_cats = @embedFile("sons_busca_amostras/sbw_categorias.json");

fn soltarItens(gpa: std.mem.Allocator, l: *std.ArrayList(Item)) void {
    for (l.items) |*i| i.deinit(gpa);
    l.deinit(gpa);
}

test "buscar sons: a página do MyInstants (Brasil, guardada): nome, cor, MP3 e página de cada som" {
    const gpa = t.allocator;
    var itens: std.ArrayList(Item) = .empty;
    defer soltarItens(gpa, &itens);
    try t.expect(try parseMyInstants(gpa, amostra_mi, &itens));
    try t.expectEqual(@as(usize, 12), itens.items.len);
    const a = itens.items[0];
    try t.expectEqualStrings("Jogo do botão", a.nome);
    try t.expectEqualStrings("https://www.myinstants.com/media/sounds/psycho-scream-soundbible.mp3", a.audio);
    try t.expectEqualStrings("https://www.myinstants.com/pt/instant/jogo-do-botao/", a.pagina);
    try t.expectEqual(@as(u32, 0xFF0000), a.cor);
    var achou_pix = false;
    for (itens.items) |i| {
        try t.expect(hostPermitido(i.audio));
        try t.expect(std.mem.endsWith(u8, i.audio, ".mp3"));
        if (std.mem.eql(u8, i.nome, "E o pix? Nada ainda?")) {
            achou_pix = true;
            try t.expectEqual(@as(u32, 0xF3FF4F), i.cor);
        }
    }
    try t.expect(achou_pix);
}

test "buscar sons: MyInstants com entidades, sem link, link de outro site e a próxima página" {
    const gpa = t.allocator;
    const html =
        \\<div class="instant">
        \\<div class="circle small-button-background" style="background-color:#FF0000;"></div>
        \\<button class="small-button" onclick="play('/media/sounds/faaah.mp3', 'loader-502601', 'faaah-63455')" title="Play FAAAH sound" type="button"></button>
        \\<a href="/en/instant/faaah-63455/" class="instant-link link-secondary">I&#x27;ve got bark&amp;fart</a>
        \\</div>
        \\<div class="instant">
        \\<button class="small-button" onclick="play('/media/sounds/b.mp3', 'loader-1', 'b-1')" type="button"></button>
        \\</div>
        \\<div class="instant">
        \\<button class="small-button" onclick="play('https://evil.example/x.mp3', 'l', 'x')" type="button"></button>
        \\<a href="/en/instant/x/" class="instant-link link-secondary">De fora</a>
        \\</div>
        \\<a class="page-link" href="?page=2&name=meme" rel="next">Next page</a>
    ;
    var itens: std.ArrayList(Item) = .empty;
    defer soltarItens(gpa, &itens);
    try t.expect(try parseMyInstants(gpa, html, &itens));
    // O de outro site fica de fora: nada daqui baixa de lá.
    try t.expectEqual(@as(usize, 2), itens.items.len);
    try t.expectEqualStrings("I've got bark&fart", itens.items[0].nome);
    try t.expectEqualStrings("https://www.myinstants.com/media/sounds/faaah.mp3", itens.items[0].audio);
    try t.expectEqual(@as(u32, 0xFF0000), itens.items[0].cor);
    // Sem o link: o nome do arquivo, a cor de reserva e sem página.
    try t.expectEqualStrings("b", itens.items[1].nome);
    try t.expectEqual(@as(u32, 0xEF4444), itens.items[1].cor);
    try t.expectEqualStrings("", itens.items[1].pagina);
}

test "buscar sons: as entidades do HTML" {
    const gpa = t.allocator;
    const s = try decodeEntities(gpa, "a &amp; b &#39;c&#x27; &lt;3 &#233; &bogus; &");
    defer gpa.free(s);
    try t.expectEqualStrings("a & b 'c' <3 é &bogus; &", s);
}

test "buscar sons: não achou, site fora e site mudou são coisas diferentes" {
    const gpa = t.allocator;
    var p: Pedido = .{ .fonte = .myinstants, .tipo = .busca };
    p.setTexto("nada disso existe");
    // 404: a busca não achou (ou passou da última página): vazio, sem erro.
    var vazio = try ler(gpa, &p, 404, "<html>Not found</html>");
    defer vazio.deinit(gpa);
    try t.expectEqual(@as(usize, 0), vazio.itens.items.len);
    try t.expect(!vazio.mais);
    // A lista existe e está vazia.
    var vazia = try ler(gpa, &p, 200, "<div id=\"instants_container\"></div>");
    defer vazia.deinit(gpa);
    try t.expectEqual(@as(usize, 0), vazia.itens.items.len);
    // Fora do ar, ou um desafio do Cloudflare.
    try t.expectError(error.Site, ler(gpa, &p, 503, "<html>down</html>"));
    try t.expectError(error.Site, ler(gpa, &p, 403, "<html>Just a moment...</html>"));
    // Respondeu outra coisa: o site mudou.
    try t.expectError(error.Mudou, ler(gpa, &p, 200, "<html><body>novo layout</body></html>"));
    try t.expectError(error.Mudou, ler(gpa, &p, 200, "<div class=\"instant\"><button onclick=\"tocar()\"></button></div>"));
    // O mesmo no SoundButtonsWorld.
    const s: Pedido = .{ .fonte = .soundbuttonsworld };
    try t.expectError(error.Site, ler(gpa, &s, 500, "{}"));
    try t.expectError(error.Mudou, ler(gpa, &s, 200, "<html>não é JSON</html>"));
    try t.expectError(error.Mudou, ler(gpa, &s, 200, "{\"items\":[]}"));
}

test "buscar sons: a API do SoundButtonsWorld (os do momento, guardados, e o sem resultado)" {
    const gpa = t.allocator;
    var itens: std.ArrayList(Item) = .empty;
    defer soltarItens(gpa, &itens);
    try t.expect(!try parseSoundButtons(gpa, amostra_sbw, 1, &itens));
    try t.expectEqual(@as(usize, 10), itens.items.len);
    try t.expectEqualStrings("GET OUT TUCO", itens.items[0].nome);
    try t.expectEqualStrings("https://soundbuttonsworld.com/uploads/92116289-98e0-4dea-babc-e6f7f8bd08d9.mp3", itens.items[0].audio);
    try t.expectEqualStrings("https://soundbuttonsworld.com/sound-button/get-out-tuco-1713706345464", itens.items[0].pagina);
    try t.expectEqual(@as(u32, 0xEF4444), itens.items[0].cor);
    // O espaço no fim do nome sai.
    var achou = false;
    for (itens.items) |i| if (std.mem.eql(u8, i.nome, "ARE YOU SERIOUS RIGHT NOW BRO")) {
        achou = true;
    };
    try t.expect(achou);

    for (itens.items) |*i| i.deinit(gpa);
    itens.clearRetainingCapacity();
    const mais =
        \\{"total":81,"data":[{"id":338,"name":"Wet Fart Meme ","color":"black","fileName":"f5.mp3","url":"wet-fart-meme-1"},
        \\{"name":"sem arquivo","fileName":""},{"name":"subindo","fileName":"../../x.mp3"}]}
    ;
    // 81 sons, 40 por página: depois da 1 e da 2 tem mais; depois da 3, não.
    try t.expect(try parseSoundButtons(gpa, mais, 2, &itens));
    for (itens.items) |*i| i.deinit(gpa);
    itens.clearRetainingCapacity();
    try t.expect(!try parseSoundButtons(gpa, mais, 3, &itens));
    try t.expectEqual(@as(usize, 1), itens.items.len);
    try t.expectEqual(@as(u32, 0x475569), itens.items[0].cor);
    for (itens.items) |*i| i.deinit(gpa);
    itens.clearRetainingCapacity();

    const nada =
        \\{"total":20,"searchFound":false,"data":[{"name":"x","fileName":"x.mp3"}]}
    ;
    try t.expect(!try parseSoundButtons(gpa, nada, 1, &itens));
    try t.expectEqual(@as(usize, 0), itens.items.len);
}

test "buscar sons: as categorias do SoundButtonsWorld (sem a RANDOM ROLL) e o nome que aparece" {
    const gpa = t.allocator;
    var cats: std.ArrayList([]u8) = .empty;
    defer {
        for (cats.items) |s| gpa.free(s);
        cats.deinit(gpa);
    }
    try parseSbwCategorias(gpa, amostra_cats, &cats);
    try t.expectEqual(@as(usize, 8), cats.items.len);
    try t.expectEqualStrings("Memes Soundboard", cats.items[0]);
    for (cats.items) |s| try t.expect(!std.mem.eql(u8, s, "RANDOM ROLL"));
    try t.expectEqualStrings("Memes", nomeCategoriaSbw(cats.items[0]));
    try t.expectEqualStrings("Soundboard", nomeCategoriaSbw("Soundboard"));
    try t.expectError(error.Mudou, parseSbwCategorias(gpa, "{\"x\":1}", &cats));
    try t.expectError(error.Mudou, parseSbwCategorias(gpa, "[]", &cats));
}

test "buscar sons: o endereço de cada site, região, categoria, busca e página" {
    var buf: [url_max]u8 = undefined;
    var p: Pedido = .{ .fonte = .myinstants, .regiao = "br".*, .idioma = "pt".* };
    try t.expectEqualStrings("https://www.myinstants.com/pt/index/br/", p.url(&buf).?);
    p.pagina = 2;
    try t.expectEqualStrings("https://www.myinstants.com/pt/index/br/?page=2", p.url(&buf).?);
    p = .{ .fonte = .myinstants, .tipo = .busca, .regiao = "us".*, .idioma = "en".* };
    p.setTexto("  faustão & cia ");
    try t.expectEqualStrings("https://www.myinstants.com/en/search/?name=faust%C3%A3o%20%26%20cia&page=1", p.url(&buf).?);
    p = .{ .fonte = .myinstants, .tipo = .categoria, .regiao = "us".*, .idioma = "en".*, .pagina = 3 };
    p.setTexto("sound effects");
    try t.expectEqualStrings("https://www.myinstants.com/en/categories/sound%20effects/us/?page=3", p.url(&buf).?);
    p.setTexto("anime & manga");
    p.regiao = "jp".*;
    p.idioma = "ja".*;
    p.pagina = 1;
    try t.expectEqualStrings("https://www.myinstants.com/ja/categories/anime%20%26%20manga/jp/?page=1", p.url(&buf).?);

    p = .{ .fonte = .soundbuttonsworld, .pagina = 2 };
    try t.expectEqualStrings("https://soundbuttonsworld.com/api/memes/trends?page=2&pageSize=40", p.url(&buf).?);
    p = .{ .fonte = .soundbuttonsworld, .tipo = .busca };
    p.setTexto("vine boom");
    try t.expectEqualStrings("https://soundbuttonsworld.com/api/memes/search?page=1&pageSize=40&q=vine%20boom", p.url(&buf).?);
    p = .{ .fonte = .soundbuttonsworld, .tipo = .categoria };
    p.setTexto("Memes Soundboard");
    try t.expectEqualStrings("https://soundbuttonsworld.com/api/memes/getall?page=1&pageSize=40&category=memes%20soundboard", p.url(&buf).?);
    // A região não muda nada no SoundButtonsWorld; a página é a mesma consulta.
    var q = p;
    q.regiao = "br".*;
    q.pagina = 5;
    try t.expect(p.mesmaConsulta(&q));
    q.setTexto("Games Soundboard");
    try t.expect(!p.mesmaConsulta(&q));
    // O texto é cortado sem partir um caractere, e um buffer pequeno não estoura.
    var longo: Pedido = .{ .tipo = .busca };
    var as: [80]u8 = undefined;
    for (0..40) |k| @memcpy(as[k * 2 ..][0..2], "ã");
    longo.setTexto(&as);
    try t.expectEqual(@as(usize, 64), longo.texto().len);
    var pequeno: [20]u8 = undefined;
    try t.expect(longo.url(&pequeno) == null);
}

test "buscar sons: o idioma das páginas e a região de começo" {
    try t.expectEqualStrings("pt", idiomaSite("pt"));
    try t.expectEqualStrings("ja", idiomaSite("ja"));
    try t.expectEqualStrings("ru", idiomaSite("ru"));
    try t.expectEqualStrings("en", idiomaSite("en"));
    try t.expectEqualStrings("en", idiomaSite("tr"));
    try t.expectEqualStrings("en", idiomaSite(""));
    try t.expectEqualStrings("fr", idiomaSite("fr-CA"));
    // Brasil com a interface em português (do Brasil) ou o sistema no Brasil; senão EUA.
    try t.expectEqualStrings("br", regioes[regiaoPadrao("pt", "")]);
    try t.expectEqualStrings("br", regioes[regiaoPadrao("pt-BR", "US")]);
    try t.expectEqualStrings("br", regioes[regiaoPadrao("en", "BR")]);
    try t.expectEqualStrings("us", regioes[regiaoPadrao("en", "US")]);
    try t.expectEqualStrings("us", regioes[regiaoPadrao("ja", "JP")]);
    try t.expectEqualStrings("us", regioes[regiaoPadrao("pt-PT", "PT")]);
}

test "buscar sons: só HTTPS e só os dois sites, também nos redirecionamentos" {
    try t.expect(hostPermitido("https://www.myinstants.com/media/sounds/a.mp3"));
    try t.expect(hostPermitido("https://soundbuttonsworld.com/uploads/a.mp3"));
    try t.expect(hostPermitido("HTTPS://WWW.MYINSTANTS.COM/pt/index/br/"));
    try t.expect(!hostPermitido("http://www.myinstants.com/x"));
    try t.expect(!hostPermitido("https://www.myinstants.com.evil.example/x"));
    try t.expect(!hostPermitido("https://www.myinstants.com@evil.example/x"));
    try t.expect(!hostPermitido("https://www.myinstants.com:8443/x"));
    try t.expect(!hostPermitido("https://evil.example/?www.myinstants.com"));
    try t.expect(!hostPermitido("https://www.myinstants.com/a b"));
    try t.expect(!hostPermitido("ftp://soundbuttonsworld.com/"));
    var buf: [url_max]u8 = undefined;
    // O MyInstants manda a página 2 dos do momento para /trending/.
    try t.expectEqualStrings("https://www.myinstants.com/pt/trending/br/?page=2", destino(&buf, "https://www.myinstants.com/pt/index/br/?page=2", "/pt/trending/br/?page=2").?);
    try t.expectEqualStrings("https://myinstants.com/x", destino(&buf, "https://www.myinstants.com/", "//myinstants.com/x").?);
    try t.expectEqualStrings("https://soundbuttonsworld.com/a", destino(&buf, "https://www.myinstants.com/", "https://soundbuttonsworld.com/a").?);
    try t.expect(destino(&buf, "https://www.myinstants.com/", "https://evil.example/") == null);
    try t.expect(destino(&buf, "https://www.myinstants.com/", "//evil.example/") == null);
    try t.expect(destino(&buf, "https://www.myinstants.com/", "http://www.myinstants.com/") == null);
    try t.expect(destino(&buf, "https://www.myinstants.com/", "relativo.html") == null);
}

test "buscar sons: o cache guarda cópias, devolve pelo endereço e solta a mais velha" {
    const gpa = t.allocator;
    var c: Cache = .{};
    defer c.limpar(gpa);
    var p: Pagina = .{ .mais = true };
    defer p.deinit(gpa);
    try p.itens.append(gpa, try (Item{ .nome = @constCast("a"), .audio = @constCast("https://www.myinstants.com/a.mp3"), .pagina = @constCast(""), .cor = 1 }).clone(gpa));
    var kb: [32]u8 = undefined;
    for (0..Cache.max) |i| try c.put(gpa, std.fmt.bufPrint(&kb, "u{d}", .{i}) catch unreachable, &p);
    try t.expectEqual(@as(usize, Cache.max), c.len());
    // Usar a u0 faz dela a mais nova: quem sai na próxima é a u1.
    try t.expect(c.get("u0") != null);
    try c.put(gpa, "nova", &p);
    try t.expectEqual(@as(usize, Cache.max), c.len());
    try t.expect(c.get("u0") != null);
    try t.expect(c.get("u1") == null);
    const g = c.get("nova").?;
    try t.expect(g.mais);
    try t.expectEqualStrings("a", g.itens.items[0].nome);
    // É uma cópia: mexer na original não muda o cache.
    p.itens.items[0].nome[0] = 'z';
    try t.expectEqualStrings("a", c.get("nova").?.itens.items[0].nome);
    // A mesma chave troca no lugar.
    p.mais = false;
    try c.put(gpa, "nova", &p);
    try t.expectEqual(@as(usize, Cache.max), c.len());
    try t.expect(!c.get("nova").?.mais);
}

test "buscar sons: os limites do som baixado (10 MB, 60 s e o formato)" {
    const gpa = t.allocator;
    const ms = try conferirSom(gpa, pcm_dec.demo_mp3);
    try t.expect(ms > 3900 and ms < 4100);
    try t.expectError(error.Unsupported, conferirSom(gpa, "<html>404</html>"));
    // 61 s de WAV mono a 8 kHz (menos de 1 MB): longo demais.
    const longo = try gpa.alloc(i16, 8000 * 61);
    defer gpa.free(longo);
    @memset(longo, 0);
    const wav = try arq.writeWav16(gpa, 1, 8000, longo);
    defer gpa.free(wav);
    try t.expectError(error.TooLong, conferirSom(gpa, wav));
    // Até 60 s passa.
    const wav60 = try arq.writeWav16(gpa, 1, 8000, longo[0 .. 8000 * 60]);
    defer gpa.free(wav60);
    try t.expectEqual(@as(u32, 60_000), try conferirSom(gpa, wav60));
    // Passou de 10 MB: recusado antes de olhar dentro.
    const grande = try gpa.alloc(u8, mesa.max_bytes + 1);
    defer gpa.free(grande);
    @memset(grande, 0);
    @memcpy(grande[0..pcm_dec.demo_mp3.len], pcm_dec.demo_mp3);
    try t.expectError(error.TooBig, conferirSom(gpa, grande));
}

/// Uma rede de mentira: responde `corpo` com `status` para o endereço esperado.
const RedeFalsa = struct {
    esperado: []const u8 = "",
    status: u16 = 200,
    corpo: []const u8 = "",
    erro: ?GetErro = null,
    pedidos: usize = 0,

    pub fn get(r: *RedeFalsa, gpa: std.mem.Allocator, url: []const u8, max: usize, out: *std.ArrayList(u8)) GetErro!u16 {
        r.pedidos += 1;
        if (r.esperado.len > 0) t.expectEqualStrings(r.esperado, url) catch return error.Rede;
        if (r.erro) |e| return e;
        if (r.corpo.len > max) return error.TooBig;
        try out.appendSlice(gpa, r.corpo);
        return r.status;
    }
};

/// O disco de mentira: guarda o nome e o tamanho do que foi gravado.
const DiscoFalso = struct {
    nomes: [8][mesa.file_max]u8 = undefined,
    lens: [8]usize = @splat(0),
    tamanhos: [8]usize = @splat(0),
    n: usize = 0,
    falha: bool = false,

    pub fn gravar(dk: *DiscoFalso, arquivo: []const u8, bytes: []const u8) bool {
        if (dk.falha or dk.n == dk.nomes.len) return false;
        @memcpy(dk.nomes[dk.n][0..arquivo.len], arquivo);
        dk.lens[dk.n] = arquivo.len;
        dk.tamanhos[dk.n] = bytes.len;
        dk.n += 1;
        return true;
    }

    fn nome(dk: *const DiscoFalso, i: usize) []const u8 {
        return dk.nomes[i][0..dk.lens[i]];
    }
};

test "buscar sons: pedir pela rede (de mentira) e ler a página" {
    const gpa = t.allocator;
    var p: Pedido = .{ .fonte = .myinstants, .regiao = "br".*, .idioma = "pt".* };
    var r: RedeFalsa = .{ .esperado = "https://www.myinstants.com/pt/index/br/", .corpo = amostra_mi };
    var pg = try buscar(gpa, &r, &p);
    defer pg.deinit(gpa);
    try t.expectEqual(@as(usize, 12), pg.itens.items.len);
    try t.expect(pg.mais);
    // Sem conexão e uma página enorme.
    r = .{ .erro = error.Rede };
    try t.expectError(error.Rede, buscar(gpa, &r, &p));
    r = .{ .erro = error.TooBig };
    try t.expectError(error.Mudou, buscar(gpa, &r, &p));
    // As categorias.
    var cats: std.ArrayList([]u8) = .empty;
    defer {
        for (cats.items) |s| gpa.free(s);
        cats.deinit(gpa);
    }
    r = .{ .esperado = sbw_categorias_url, .corpo = amostra_cats };
    try buscarCategorias(gpa, &r, &cats);
    try t.expectEqual(@as(usize, 8), cats.items.len);
    r = .{ .status = 502 };
    try t.expectError(error.Site, buscarCategorias(gpa, &r, &cats));
}

test "buscar sons: baixar e pôr na mesa, com o nome do site, pela rede e pelo disco de mentira" {
    const gpa = t.allocator;
    var cfg: mesa.Config = .{};
    var dk: DiscoFalso = .{};
    const url = "https://www.myinstants.com/media/sounds/e-o-pix-nada-ainda.mp3";
    var r: RedeFalsa = .{ .esperado = url, .corpo = pcm_dec.demo_mp3 };
    const b = try baixarSom(gpa, &r, url);
    defer gpa.free(b.bytes);
    try t.expect(b.ms > 3900 and b.ms < 4100);
    const i = try adicionarConferido(&cfg, "E o pix? Nada ainda?", b.bytes, &dk);
    try t.expectEqual(@as(usize, 0), i);
    try t.expectEqual(@as(usize, 1), cfg.n);
    try t.expectEqualStrings("E o pix? Nada ainda?", cfg.sounds[0].name());
    // O "?" não vai para o nome do arquivo (o Windows recusa).
    try t.expectEqualStrings("E o pix_ Nada ainda_.mp3", cfg.sounds[0].file());
    try t.expectEqualStrings("E o pix_ Nada ainda_.mp3", dk.nome(0));
    try t.expectEqual(pcm_dec.demo_mp3.len, dk.tamanhos[0]);
    try t.expect(cfg.dirty);
    // O mesmo nome de novo: outra cópia, "-2".
    _ = try adicionar(gpa, &cfg, "E o pix? Nada ainda?", b.bytes, &dk);
    try t.expectEqualStrings("E o pix_ Nada ainda_-2.mp3", cfg.sounds[1].file());
    // Barras e pontos no nome do site não fazem caminho nem arquivo escondido.
    _ = try adicionar(gpa, &cfg, "../AC/DC ao vivo", b.bytes, &dk);
    try t.expectEqualStrings("_AC_DC ao vivo.mp3", cfg.sounds[2].file());
    try t.expect(mesa.safeName(cfg.sounds[2].file()));
    // O disco não gravou: a lista não muda.
    dk.falha = true;
    try t.expectError(error.Gravar, adicionar(gpa, &cfg, "outro", b.bytes, &dk));
    try t.expectEqual(@as(usize, 3), cfg.n);
    dk.falha = false;
    // Lista cheia.
    var cheia: mesa.Config = .{};
    for (0..mesa.max_sounds) |k| {
        var nb: [16]u8 = undefined;
        _ = cheia.add("s", std.fmt.bufPrint(&nb, "s{d}.mp3", .{k}) catch unreachable);
    }
    try t.expectError(error.Cheia, adicionar(gpa, &cheia, "mais um", b.bytes, &dk));
    // Longo demais e não é som: recusado antes de gravar.
    const antes = dk.n;
    try t.expectError(error.Unsupported, adicionar(gpa, &cfg, "texto", "<html></html>", &dk));
    try t.expectEqual(antes, dk.n);

    // O que a rede pode dar no caminho.
    r = .{ .status = 404 };
    try t.expectError(error.Site, baixarSom(gpa, &r, url));
    r = .{ .erro = error.Rede };
    try t.expectError(error.Rede, baixarSom(gpa, &r, url));
    r = .{ .erro = error.Cancelado };
    try t.expectError(error.Rede, baixarSom(gpa, &r, url));
    // O curl para no teto da mesa: grande demais.
    r = .{ .erro = error.TooBig };
    try t.expectError(error.TooBig, baixarSom(gpa, &r, url));
    // Um som de outro site nem chega a ser pedido.
    r = .{};
    try t.expectError(error.Proibido, baixarSom(gpa, &r, "https://evil.example/a.mp3"));
    try t.expectEqual(@as(usize, 0), r.pedidos);
    // Veio um HTML no lugar do som.
    r = .{ .corpo = "<html>erro</html>" };
    try t.expectError(error.Unsupported, baixarSom(gpa, &r, url));
}

test "buscar sons: a prévia carrega, toca, para e mostra o que não tocou" {
    var p: Previa = .{};
    const a = "https://www.myinstants.com/media/sounds/a.mp3";
    const b = "https://www.myinstants.com/media/sounds/b.mp3";
    try t.expectEqual(Previa.Estado.nada, p.estado(a, .parada));
    // Clicou: baixando (a bolinha gira), os outros sons ficam como estavam.
    try t.expect(p.pedir(a, 7));
    try t.expectEqual(Previa.Estado.carregando, p.estado(a, .parada));
    try t.expectEqual(Previa.Estado.nada, p.estado(b, .parada));
    // Chegou: a thread dos sons decodifica (ainda carregando) e toca.
    try t.expect(p.chegou(7));
    try t.expectEqual(Previa.Estado.carregando, p.estado(a, .esperando));
    try t.expectEqual(Previa.Estado.tocando, p.estado(a, .tocando));
    // Acabou de tocar: volta ao normal.
    try t.expectEqual(Previa.Estado.nada, p.estado(a, .parada));
    // Outro som enquanto o primeiro baixava: a resposta velha não toca.
    try t.expect(p.pedir(a, 8));
    try t.expect(p.pedir(b, 9));
    try t.expect(!p.chegou(8));
    try t.expect(!p.naoChegou(8, 3));
    try t.expectEqual(Previa.Estado.carregando, p.estado(b, .parada));
    // Parou antes de chegar: o que chega depois não toca.
    p.parar();
    try t.expect(!p.chegou(9));
    try t.expectEqual(Previa.Estado.nada, p.estado(b, .tocando));
}

test "buscar sons: a prévia que não baixou fica vermelha até tentar de novo" {
    var p: Previa = .{};
    const a = "https://www.myinstants.com/media/sounds/a.mp3";
    const b = "https://www.myinstants.com/media/sounds/b.mp3";
    try t.expect(p.pedir(a, 1));
    try t.expect(p.naoChegou(1, 4));
    try t.expectEqual(Previa.Estado.falhou, p.estado(a, .parada));
    try t.expectEqual(@as(?u8, 4), p.motivoDe(a));
    try t.expect(p.motivoDe(b) == null);
    try t.expect(!p.ativa());
    // Ouvir outro não apaga o vermelho do primeiro.
    try t.expect(p.pedir(b, 2));
    try t.expectEqual(Previa.Estado.falhou, p.estado(a, .parada));
    // A thread dos sons não tocou o segundo (sem saída de som): o vermelho passa para ele.
    try t.expect(p.chegou(2));
    p.falhar(0x88);
    try t.expectEqual(Previa.Estado.falhou, p.estado(b, .parada));
    try t.expectEqual(Previa.Estado.nada, p.estado(a, .parada));
    // Tentar de novo: carregando, sem o vermelho.
    try t.expect(p.jaBaixado(b));
    try t.expectEqual(Previa.Estado.carregando, p.estado(b, .esperando));
    try t.expect(p.motivoDe(b) == null);
    // Endereço comprido demais: nem começa.
    const longo: [url_max + 1]u8 = @splat('a');
    try t.expect(!p.pedir(&longo, 3));
}
