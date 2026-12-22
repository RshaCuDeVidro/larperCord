//! O cartão "O que há de novo" (ui/novidades.zig): quando ele aparece, o que ele mostra e
//! onde ficam os clipes. Lógica pura.
//!
//! O conteúdo vem de core/novidades.kdl, embutido no app (só texto): uma entrada por
//! versão, com as páginas do carrossel (seção, título e legenda em cada idioma e o nome do
//! clipe). Os clipes não vão no executável: são WebP animados do site do projeto
//! (docs/novidades/<versão>/<clipe>-<idioma>.webp, publicado no GitHub Pages), baixados
//! só com o cartão aberto e guardados na pasta de cache. Há clipe em inglês e em
//! português; os outros idiomas usam o inglês, com a legenda traduzida quando o arquivo
//! tem (en, pt e ja) ou, sem ela, a tradução do inglês no arquivo do idioma
//! (i18n/ru.kdl…; ui/novidades.zig).
//!
//! A 0.8.1 é a primeira versão com o cartão: o dela é um passeio pelo que o larperCord tem
//! e o Discord não (`tour=#true`), que também aparece para quem instala agora, depois de
//! entrar na conta pela primeira vez, e termina com as novidades da própria 0.8.1 (as
//! páginas `news=#true`, que saem do passeio quando ele aparece numa versão depois). Da
//! 0.8.2 em diante, cada versão mostra só o que é dela.
const std = @import("std");
const kdl = @import("../theme/kdl.zig");
const version = @import("version.zig");

/// O arquivo embutido.
pub const embutido = @embedFile("novidades.kdl");

/// Onde os clipes ficam publicados (tools/gen_site.py mantém docs/novidades/).
pub const site_padrao = "https://rshacudevidro.github.io/larperCord/novidades/";

// --- Quando aparece ---------------------------------------------------------------------

pub const Mostrar = enum { nada, tour, versao };

/// `vista`: a última versão cujo cartão já apareceu (vazia: nunca apareceu; instalação nova
/// ou de antes da 0.8.1; ilegível conta como vazia). `nova`: o app abriu sem arquivo de
/// configurações ou sem conta guardada (ninguém entrou ainda neste computador). `atual`:
/// esta versão.
pub fn decidir(vista: []const u8, nova: bool, atual: []const u8) Mostrar {
    if (!version.valid(atual)) return .nada;
    if (vista.len == 0 or !version.valid(vista)) return if (nova) .tour else .versao;
    if (version.newer(atual, vista)) return .versao;
    // A mesma versão, ou voltou para uma mais velha: já viu.
    return .nada;
}

/// A versão que fica salva depois de decidir: a mais nova entre a vista e a atual. Voltar
/// para uma versão velha e subir de novo não mostra o cartão outra vez.
pub fn vistaDepois(vista: []const u8, atual: []const u8) []const u8 {
    if (!version.valid(atual)) return vista;
    if (vista.len > 0 and version.valid(vista) and !version.newer(atual, vista)) return vista;
    return atual;
}

// --- O arquivo --------------------------------------------------------------------------

/// Um texto em vários idiomas: `en="…" pt="…" ja="…"` (o código do idioma é a chave).
pub const Textos = struct {
    pares: []const Par = &.{},

    pub const Par = struct { idioma: []const u8, texto: []const u8 };

    /// O texto de `codigo` ("pt", "ja", "pt-BR"…): o exato, o da língua sem a região, o
    /// inglês, ou o primeiro que houver.
    pub fn em(tx: Textos, codigo: []const u8) []const u8 {
        if (tx.proprio(codigo)) |s| return s;
        for (tx.pares) |p| if (std.mem.eql(u8, p.idioma, "en")) return p.texto;
        return if (tx.pares.len > 0) tx.pares[0].texto else "";
    }

    /// Só o texto do próprio idioma (o exato ou o da língua sem a região), sem cair no
    /// inglês: null quando o arquivo não tem esse idioma (ui/novidades.zig procura então a
    /// tradução do inglês no arquivo do idioma, i18n/<código>.kdl).
    pub fn proprio(tx: Textos, codigo: []const u8) ?[]const u8 {
        for (tx.pares) |p| if (std.ascii.eqlIgnoreCase(p.idioma, codigo)) return p.texto;
        const base = codigo[0 .. std.mem.indexOfAny(u8, codigo, "-_") orelse codigo.len];
        for (tx.pares) |p| if (std.ascii.eqlIgnoreCase(p.idioma, base)) return p.texto;
        return null;
    }
};

pub const Tipo = enum {
    /// Título, legenda e um clipe.
    clipe,
    /// O que mudou nesta versão, tirado do CHANGELOG embutido (sem clipe).
    changelog,
};

pub const Pagina = struct {
    id: []const u8,
    secao: []const u8 = "",
    tipo: Tipo = .clipe,
    /// O nome do arquivo sem o idioma nem a extensão ("" = sem clipe).
    clipe: []const u8 = "",
    /// Novidade da versão (`news=#true`): no passeio, só quando ele é o da própria versão.
    novidade: bool = false,
    titulo: Textos = .{},
    legenda: Textos = .{},
};

pub const Versao = struct {
    nome: []const u8,
    /// O passeio pelo app: o que quem instala agora vê.
    tour: bool = false,
    paginas: []const Pagina = &.{},
};

pub const Secao = struct { id: []const u8, nome: Textos = .{} };

pub const Manifesto = struct {
    site: []const u8 = site_padrao,
    secoes: []const Secao = &.{},
    versoes: []const Versao = &.{},

    pub fn versao(m: *const Manifesto, nome: []const u8) ?*const Versao {
        for (m.versoes) |*v| if (std.mem.eql(u8, v.nome, nome)) return v;
        return null;
    }

    pub fn tourVersao(m: *const Manifesto) ?*const Versao {
        for (m.versoes) |*v| if (v.tour) return v;
        return null;
    }

    pub fn secao(m: *const Manifesto, id: []const u8) ?*const Secao {
        for (m.secoes) |*s| if (std.mem.eql(u8, s.id, id)) return s;
        return null;
    }
};

pub const Erro = error{ Invalido, OutOfMemory };

/// Lê o arquivo. Os textos apontam para `src`; o resto vai em `arena`. Uma página com
/// nome de arquivo que sairia da pasta (barra, `..`) ou versão ilegível invalida tudo:
/// o arquivo é nosso, e errado assim é erro de quem escreveu.
pub fn parse(arena: std.mem.Allocator, src: []const u8) Erro!Manifesto {
    const nodes = kdl.parse(arena, src, null) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.Invalido;
    var m: Manifesto = .{};
    var secoes: std.ArrayList(Secao) = .empty;
    var versoes: std.ArrayList(Versao) = .empty;
    for (nodes) |*n| {
        if (std.mem.eql(u8, n.name, "site")) {
            const s = (n.arg(0) orelse return error.Invalido).asString() orelse return error.Invalido;
            if (!std.mem.startsWith(u8, s, "https://") or !std.mem.endsWith(u8, s, "/")) return error.Invalido;
            m.site = s;
        } else if (std.mem.eql(u8, n.name, "section")) {
            const id = (n.arg(0) orelse return error.Invalido).asString() orelse return error.Invalido;
            try secoes.append(arena, .{ .id = id, .nome = try textosDe(arena, n) });
        } else if (std.mem.eql(u8, n.name, "version")) {
            const nome = (n.arg(0) orelse return error.Invalido).asString() orelse return error.Invalido;
            if (!version.valid(nome) or !nomeSeguro(nome)) return error.Invalido;
            var lista: std.ArrayList(Pagina) = .empty;
            for (n.children) |*pn| {
                if (!std.mem.eql(u8, pn.name, "page")) continue;
                var p: Pagina = .{ .id = (pn.arg(0) orelse return error.Invalido).asString() orelse return error.Invalido };
                p.secao = pn.str("section") orelse "";
                p.novidade = pn.flag("news") orelse false;
                if (pn.str("kind")) |k| p.tipo = std.meta.stringToEnum(Tipo, k) orelse return error.Invalido;
                if (pn.str("clip")) |cl| {
                    if (!nomeSeguro(cl)) return error.Invalido;
                    p.clipe = cl;
                }
                if (pn.child("title")) |tn| p.titulo = try textosDe(arena, tn);
                if (pn.child("caption")) |cn| p.legenda = try textosDe(arena, cn);
                try lista.append(arena, p);
            }
            try versoes.append(arena, .{ .nome = nome, .tour = n.flag("tour") orelse false, .paginas = try lista.toOwnedSlice(arena) });
        }
    }
    m.secoes = try secoes.toOwnedSlice(arena);
    m.versoes = try versoes.toOwnedSlice(arena);
    return m;
}

fn textosDe(arena: std.mem.Allocator, n: *const kdl.Node) Erro!Textos {
    var out: std.ArrayList(Textos.Par) = .empty;
    for (n.props) |p| {
        const s = p.value.asString() orelse continue;
        try out.append(arena, .{ .idioma = p.key, .texto = s });
    }
    return .{ .pares = try out.toOwnedSlice(arena) };
}

/// Só letras minúsculas, números, `-` e `.` (sem começar com ponto): vira nome de
/// arquivo e pedaço de endereço.
pub fn nomeSeguro(s: []const u8) bool {
    if (s.len == 0 or s.len > 48 or s[0] == '.') return false;
    for (s) |ch| switch (ch) {
        'a'...'z', '0'...'9', '-', '.' => {},
        else => return false,
    };
    return std.mem.indexOf(u8, s, "..") == null;
}

// --- O que o cartão mostra --------------------------------------------------------------

/// As páginas do cartão. `.versao`: as da versão atual (sem entrada no arquivo, só a do
/// changelog; antes da primeira versão com cartão, nenhuma). `.tour`: as do passeio; as
/// novidades e o changelog dele só ficam se o passeio for da própria versão atual (quem
/// instala a 0.8.5 não precisa das novidades da 0.8.1). `buf` guarda as páginas montadas
/// aqui.
pub fn paginas(m: *const Manifesto, modo: Mostrar, atual: []const u8, buf: []Pagina) []const Pagina {
    switch (modo) {
        .nada => return &.{},
        .versao => {
            if (m.versao(atual)) |v| return v.paginas;
            if (m.tourVersao()) |tv| if (!version.newer(atual, tv.nome)) return &.{};
        },
        .tour => if (m.tourVersao()) |v| {
            if (std.mem.eql(u8, v.nome, atual)) return v.paginas;
            var n: usize = 0;
            for (v.paginas) |p| {
                if (p.tipo == .changelog or p.novidade or n == buf.len) continue;
                buf[n] = p;
                n += 1;
            }
            return buf[0..n];
        },
    }
    if (buf.len == 0) return &.{};
    buf[0] = .{ .id = "changelog", .secao = "version", .tipo = .changelog };
    return buf[0..1];
}

// --- Os clipes --------------------------------------------------------------------------

/// O idioma do clipe: português para qualquer português, inglês para o resto.
pub fn idiomaClipe(codigo: []const u8) []const u8 {
    const base = codigo[0 .. std.mem.indexOfAny(u8, codigo, "-_") orelse codigo.len];
    return if (std.ascii.eqlIgnoreCase(base, "pt")) "pt" else "en";
}

/// "<clipe>-<idioma>.webp"
pub fn arquivo(buf: []u8, clipe: []const u8, idioma: []const u8) ?[]const u8 {
    if (!nomeSeguro(clipe)) return null;
    return std.fmt.bufPrint(buf, "{s}-{s}.webp", .{ clipe, idiomaClipe(idioma) }) catch null;
}

/// O endereço no site: "<site><versão>/<clipe>-<idioma>.webp".
pub fn url(buf: []u8, site: []const u8, versao_nome: []const u8, clipe: []const u8, idioma: []const u8) ?[:0]const u8 {
    if (!nomeSeguro(versao_nome)) return null;
    var fb: [80]u8 = undefined;
    const f = arquivo(&fb, clipe, idioma) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}{s}/{s}", .{ site, versao_nome, f }, 0) catch null;
}

/// Onde o clipe fica guardado: "<cache>/larpercord/novidades/<versão>/<clipe>-<idioma>.webp"
/// (`cache`: $XDG_CACHE_HOME, ~/.cache ou %LOCALAPPDATA%).
pub fn caminho(buf: []u8, cache: []const u8, versao_nome: []const u8, clipe: []const u8, idioma: []const u8) ?[:0]const u8 {
    if (cache.len == 0 or !nomeSeguro(versao_nome)) return null;
    var fb: [80]u8 = undefined;
    const f = arquivo(&fb, clipe, idioma) orelse return null;
    const sep: []const u8 = if (cache[cache.len - 1] == '/' or cache[cache.len - 1] == '\\') "" else "/";
    return std.fmt.bufPrintSentinel(buf, "{s}{s}larpercord/novidades/{s}/{s}", .{ cache, sep, versao_nome, f }, 0) catch null;
}

// --- Testes -----------------------------------------------------------------------------

const t = std.testing;

test "novidades: instalação nova, mesma versão, versão nova e versão velha" {
    // Instalação nova: o passeio, depois de entrar.
    try t.expectEqual(Mostrar.tour, decidir("", true, "0.8.1"));
    // Tinha configurações de antes da 0.8.1 (nada salvo): o cartão da versão.
    try t.expectEqual(Mostrar.versao, decidir("", false, "0.8.1"));
    // Já viu esta.
    try t.expectEqual(Mostrar.nada, decidir("0.8.1", false, "0.8.1"));
    try t.expectEqual(Mostrar.nada, decidir("0.8.1", true, "0.8.1"));
    // Atualizou.
    try t.expectEqual(Mostrar.versao, decidir("0.8.1", false, "0.8.2"));
    try t.expectEqual(Mostrar.versao, decidir("0.8.1", false, "0.9.0"));
    // Voltou para uma mais velha: nada.
    try t.expectEqual(Mostrar.nada, decidir("0.8.2", false, "0.8.1"));
    // Lixo salvo conta como nada salvo; versão atual ilegível nunca mostra.
    try t.expectEqual(Mostrar.versao, decidir("banana", false, "0.8.1"));
    try t.expectEqual(Mostrar.nada, decidir("", true, "dev"));
}

test "novidades: o que fica salvo é a mais nova" {
    try t.expectEqualStrings("0.8.1", vistaDepois("", "0.8.1"));
    try t.expectEqualStrings("0.8.2", vistaDepois("0.8.1", "0.8.2"));
    // Voltou para a 0.8.1: a 0.8.2 continua vista.
    try t.expectEqualStrings("0.8.2", vistaDepois("0.8.2", "0.8.1"));
    try t.expectEqualStrings("0.8.1", vistaDepois("lixo", "0.8.1"));
    try t.expectEqualStrings("0.8.1", vistaDepois("0.8.1", "dev"));
}

const exemplo =
    \\site "https://exemplo.test/novidades/"
    \\section "calls" en="Calls" pt="Chamadas" ja="通話"
    \\version "0.8.1" tour=#true {
    \\    page "video" section="calls" clip="call-video" {
    \\        title en="Video" pt="Vídeo"
    \\        caption en="Cameras and Go Live." pt="Câmeras e Go Live." ja="カメラ"
    \\    }
    \\    page "audit" section="version" clip="audit" news=#true {
    \\        title en="Audit log" pt="Registro de auditoria"
    \\    }
    \\    page "changes" section="version" kind="changelog" {
    \\        title en="New in 0.8.1" pt="Novo na 0.8.1"
    \\    }
    \\}
    \\version "0.8.2" {
    \\    page "x" clip="x"
    \\}
;

test "novidades: lê o arquivo" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(), exemplo);
    try t.expectEqualStrings("https://exemplo.test/novidades/", m.site);
    try t.expectEqual(@as(usize, 2), m.versoes.len);
    const v = m.versao("0.8.1").?;
    try t.expect(v.tour);
    try t.expectEqual(@as(usize, 3), v.paginas.len);
    try t.expectEqualStrings("call-video", v.paginas[0].clipe);
    try t.expectEqualStrings("calls", v.paginas[0].secao);
    try t.expect(!v.paginas[0].novidade);
    try t.expect(v.paginas[1].novidade);
    try t.expectEqual(Tipo.changelog, v.paginas[2].tipo);
    try t.expectEqualStrings("", v.paginas[2].clipe);
    // Idiomas: exato, sem a região, inglês, e o japonês só onde tem.
    try t.expectEqualStrings("Vídeo", v.paginas[0].titulo.em("pt"));
    try t.expectEqualStrings("Vídeo", v.paginas[0].titulo.em("pt-BR"));
    try t.expectEqualStrings("Video", v.paginas[0].titulo.em("ja"));
    try t.expectEqualStrings("カメラ", v.paginas[0].legenda.em("ja"));
    try t.expectEqualStrings("Video", v.paginas[0].titulo.em("ru"));
    // Sem o idioma no arquivo, `proprio` não inventa: a interface procura a tradução do
    // inglês no arquivo do idioma.
    try t.expect(v.paginas[0].titulo.proprio("ru") == null);
    try t.expect(v.paginas[0].titulo.proprio("ja") == null);
    try t.expectEqualStrings("カメラ", v.paginas[0].legenda.proprio("ja").?);
    try t.expectEqualStrings("Vídeo", v.paginas[0].titulo.proprio("pt-BR").?);
    try t.expectEqualStrings("通話", m.secao("calls").?.nome.em("ja"));
    try t.expect(m.versao("0.9.0") == null);
    try t.expectEqualStrings("0.8.1", m.tourVersao().?.nome);
}

test "novidades: arquivo com nome perigoso ou ilegível não passa" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.Invalido, parse(a, "version \"0.8.1\" {\n page \"a\" clip=\"../../x\"\n}\n"));
    try t.expectError(error.Invalido, parse(a, "version \"0.8.1\" {\n page \"a\" clip=\"A/B\"\n}\n"));
    try t.expectError(error.Invalido, parse(a, "version \"banana\"\n"));
    try t.expectError(error.Invalido, parse(a, "version \"0.8.1\" {\n page \"a\" kind=\"video\"\n}\n"));
    try t.expectError(error.Invalido, parse(a, "site \"http://sem-tls/\"\n"));
    try t.expectError(error.Invalido, parse(a, "version \"0.8.1\" {"));
}

test "novidades: o arquivo embutido é válido e cada página tem texto em inglês e português" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(), embutido);
    const tour = m.tourVersao() orelse return error.SemTour;
    // O passeio (sem as novidades da versão) tem pelo menos uma dúzia de páginas.
    var passeio: usize = 0;
    for (tour.paginas) |p| passeio += @intFromBool(!p.novidade and p.tipo == .clipe);
    try t.expect(passeio >= 12);
    for (m.versoes) |v| for (v.paginas) |p| {
        try t.expect(p.titulo.em("en").len > 0);
        for ([_][]const u8{ "en", "pt" }) |lang| {
            var achou = false;
            for (p.titulo.pares) |par| achou = achou or std.mem.eql(u8, par.idioma, lang);
            try t.expect(achou);
        }
        if (p.tipo == .clipe) {
            try t.expect(p.clipe.len > 0);
            try t.expect(p.legenda.em("pt").len > 0);
        }
        try t.expect(m.secao(p.secao) != null);
    };
}

test "novidades: as páginas do passeio e as da versão" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(), exemplo);
    var buf: [8]Pagina = undefined;
    // O passeio da própria versão leva as novidades e a página do changelog.
    try t.expectEqual(@as(usize, 3), paginas(&m, .tour, "0.8.1", &buf).len);
    try t.expectEqual(@as(usize, 3), paginas(&m, .versao, "0.8.1", &buf).len);
    // O passeio numa versão depois: sem elas.
    const p = paginas(&m, .tour, "0.8.2", &buf);
    try t.expectEqual(@as(usize, 1), p.len);
    try t.expectEqualStrings("video", p[0].id);
    try t.expectEqualStrings("x", paginas(&m, .versao, "0.8.2", &buf)[0].id);
    // Versão sem entrada: só o changelog.
    const so = paginas(&m, .versao, "0.8.3", &buf);
    try t.expectEqual(@as(usize, 1), so.len);
    try t.expectEqual(Tipo.changelog, so[0].tipo);
    // Antes da primeira versão com cartão: nenhum.
    try t.expectEqual(@as(usize, 0), paginas(&m, .versao, "0.8.0", &buf).len);
    try t.expectEqual(@as(usize, 0), paginas(&m, .nada, "0.8.1", &buf).len);
}

test "novidades: nome, endereço e caminho dos clipes" {
    var b: [256]u8 = undefined;
    try t.expectEqualStrings("call-video-pt.webp", arquivo(&b, "call-video", "pt-BR").?);
    try t.expectEqualStrings("call-video-en.webp", arquivo(&b, "call-video", "ja").?);
    try t.expectEqualStrings("call-video-en.webp", arquivo(&b, "call-video", "en").?);
    try t.expectEqualStrings("https://exemplo.test/novidades/0.8.1/polls-pt.webp", url(&b, "https://exemplo.test/novidades/", "0.8.1", "polls", "pt").?);
    try t.expectEqualStrings("/home/a/.cache/larpercord/novidades/0.8.1/polls-en.webp", caminho(&b, "/home/a/.cache", "0.8.1", "polls", "ru").?);
    try t.expectEqualStrings("C:\\x\\larpercord/novidades/0.8.1/polls-en.webp", caminho(&b, "C:\\x\\", "0.8.1", "polls", "en").?);
    try t.expect(caminho(&b, "", "0.8.1", "polls", "en") == null);
    try t.expect(caminho(&b, "/c", "../x", "polls", "en") == null);
    try t.expect(url(&b, "https://e/", "0.8.1", "a/b", "en") == null);
    var small: [8]u8 = undefined;
    try t.expect(caminho(&small, "/home/a/.cache", "0.8.1", "polls", "en") == null);
}
