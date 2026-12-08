//! Histórico de perfis: os nomes e as fotos antigas de quem o app já viu ("kaio já foi:
//! kaiozin, kaio1️⃣3️⃣⭐…"). Só o que o Discord já manda para este cliente: os objetos de
//! pessoa (READY, autores de mensagem, listas de membros, GUILD_MEMBER_UPDATE…) passam
//! por aqui (net/historico_obs.zig), e cada um é comparado com o último visto.
//!
//! O que vai para o disco (core/historico_formato.zig, "LPH1"): um registro quando a
//! pessoa aparece pela primeira vez (a base, não uma mudança: é ela que guarda o texto
//! de antes para a próxima sessão) e um a cada mudança. Quem não tem apelido nem foto
//! no servidor (quase todo mundo) não vira registro nenhum.
//!
//! Na memória fica só o "último visto" (`Ultimos`): um hash por pessoa (e por pessoa e
//! servidor), num tamanho fixo; passando dele, sai o visto há mais tempo, e a próxima vez
//! que ele aparecer vale como base de novo (no máximo um registro repetido, que a leitura
//! junta). A leitura (o perfil aberto, a busca por um nome antigo) é numa thread, do
//! arquivo inteiro. Puro e testado no `zig build test`.
const std = @import("std");
const formato = @import("historico_formato.zig");
const Id = @import("types.zig").Id;

pub const magic = "LPH1";

/// O arquivo passou disso: a próxima abertura junta os registros repetidos.
pub const compactar_acima: usize = 6 << 20;
/// Teto depois de juntar: sai o mais antigo.
pub const max_bytes: usize = 16 << 20;

pub const Tipo = enum(u8) {
    /// A conta: nome de exibição, @usuário e foto.
    conta = 1,
    /// A pessoa num servidor: apelido e foto de lá.
    membro = 2,
};

pub const Registro = struct {
    tipo: Tipo,
    quando_s: i64,
    user: Id,
    /// Só no `membro`.
    guild: Id = 0,
    /// conta: o nome de exibição ("" = não tem); membro: o apelido ("" = não tem).
    a: []const u8 = "",
    /// conta: o @usuário; membro: vazio.
    b: []const u8 = "",
    /// O hash da foto (da conta ou do servidor); "" = sem foto.
    avatar: []const u8 = "",

    pub fn chave(r: *const Registro) u64 {
        return chaveDe(r.tipo, r.user, r.guild);
    }

    pub fn valor(r: *const Registro) u32 {
        var h = std.hash.Wyhash.init(@intFromEnum(r.tipo));
        h.update(r.a);
        h.update("\x00");
        h.update(r.b);
        h.update("\x00");
        h.update(r.avatar);
        return @truncate(h.final());
    }

    /// O conteúdo do registro em `buf` (null: não coube).
    pub fn escrever(r: *const Registro, buf: []u8) ?[]const u8 {
        var e: formato.Escrita = .{ .buf = buf };
        e.int(u8, @intFromEnum(r.tipo));
        e.int(i64, r.quando_s);
        e.int(u64, r.user);
        if (r.tipo == .membro) e.int(u64, r.guild);
        e.str(r.a);
        e.str(r.b);
        e.str(r.avatar);
        return e.bytes();
    }

    /// Os textos apontam para dentro de `c`. null: registro de um tipo que esta versão
    /// não conhece, ou estragado.
    pub fn ler(c: []const u8) ?Registro {
        var r: formato.Leitura = .{ .b = c };
        const t = r.int(u8) catch return null;
        const tipo = std.enums.fromInt(Tipo, t) orelse return null;
        var out: Registro = .{ .tipo = tipo, .quando_s = r.int(i64) catch return null, .user = r.int(u64) catch return null };
        if (tipo == .membro) out.guild = r.int(u64) catch return null;
        out.a = r.str() catch return null;
        out.b = r.str() catch return null;
        out.avatar = r.str() catch return null;
        return out;
    }
};

pub fn chaveDe(tipo: Tipo, user: Id, guild: Id) u64 {
    var h = std.hash.Wyhash.init(0x4C50 + @as(u64, @intFromEnum(tipo)));
    h.update(std.mem.asBytes(&user));
    h.update(std.mem.asBytes(&guild));
    // 0 é o lugar vazio.
    return h.final() | 1;
}

/// O que se sabe do último visto de cada pessoa: um hash do que ela era, num tamanho fixo
/// (grupos de 4; cheio, sai o usado há mais tempo).
pub const Ultimos = struct {
    pub const vias = 4;
    const Entrada = struct { chave: u64 = 0, valor: u32 = 0, uso: u32 = 0 };

    entradas: []Entrada = &.{},
    relogio: u32 = 0,

    /// `grupos`: uma potência de 2 (4096 grupos = 16384 pessoas, 256 KB).
    pub fn init(gpa: std.mem.Allocator, grupos: usize) !Ultimos {
        std.debug.assert(std.math.isPowerOfTwo(grupos));
        const e = try gpa.alloc(Entrada, grupos * vias);
        @memset(e, .{});
        return .{ .entradas = e };
    }

    pub fn deinit(u: *Ultimos, gpa: std.mem.Allocator) void {
        gpa.free(u.entradas);
        u.* = .{};
    }

    pub fn ativo(u: *const Ultimos) bool {
        return u.entradas.len > 0;
    }

    fn grupo(u: *Ultimos, chave: u64) []Entrada {
        const n = u.entradas.len / vias;
        const g: usize = @intCast((chave >> 20) & (n - 1));
        return u.entradas[g * vias ..][0..vias];
    }

    fn tick(u: *Ultimos) u32 {
        u.relogio +%= 1;
        return u.relogio;
    }

    pub fn contem(u: *Ultimos, chave: u64) bool {
        if (!u.ativo()) return false;
        for (u.grupo(chave)) |e| if (e.chave == chave) return true;
        return false;
    }

    pub const Visto = enum { novo, igual, mudou };

    /// Compara com o último visto e já guarda este.
    pub fn ver(u: *Ultimos, chave: u64, valor: u32) Visto {
        if (!u.ativo()) return .novo;
        const g = u.grupo(chave);
        for (g) |*e| if (e.chave == chave) {
            e.uso = u.tick();
            if (e.valor == valor) return .igual;
            e.valor = valor;
            return .mudou;
        };
        var lugar = &g[0];
        for (g) |*e| {
            if (e.chave == 0) {
                lugar = e;
                break;
            }
            // O visto há mais tempo (a idade conta com a volta do relógio).
            if (u.relogio -% e.uso > u.relogio -% lugar.uso) lugar = e;
        }
        lugar.* = .{ .chave = chave, .valor = valor, .uso = u.tick() };
        return .novo;
    }

    /// Esquece tudo (outra conta, histórico apagado) sem soltar a memória.
    pub fn limpar(u: *Ultimos) void {
        @memset(u.entradas, .{});
        u.relogio = 0;
    }
};

/// Vale gravar este objeto? A primeira vez (a base) e cada mudança, sim. Um membro sem
/// apelido nem foto que nunca teve nada não vira registro (nem ocupa lugar na memória).
pub fn decidir(u: *Ultimos, r: *const Registro) bool {
    const k = r.chave();
    if (r.tipo == .membro and r.a.len == 0 and r.avatar.len == 0 and !u.contem(k)) return false;
    return u.ver(k, r.valor()) != .igual;
}

/// O último visto de cada um, a partir do arquivo (o mais novo vale).
pub fn carregar(u: *Ultimos, bytes: []const u8) void {
    var l = formato.Leitor.abrir(bytes, magic) orelse return;
    while (l.proximo()) |c| {
        const r = Registro.ler(c) orelse continue;
        _ = u.ver(r.chave(), r.valor());
    }
}

// --- Leitura: o que a pessoa já foi ---------------------------------------------------

pub const Campo = enum(u8) { nome, usuario, avatar, apelido, avatar_servidor };

/// Um nome (ou foto) que a pessoa usou e trocou: visto pela primeira vez em `desde_s`, e
/// a troca percebida em `ate_s`.
pub const Antigo = struct {
    campo: Campo,
    guild: Id = 0,
    valor: []const u8,
    desde_s: i64,
    ate_s: i64,
};

pub const max_antigos = 48;

const Atual = struct { valor: []const u8, desde_s: i64 };

/// Os nomes e fotos antigos de `user`, do mais recente para o mais antigo. Os textos
/// apontam para `bytes` (quem chama copia ou mantém o arquivo vivo).
pub fn montar(gpa: std.mem.Allocator, bytes: []const u8, user: Id) ![]Antigo {
    var atuais: std.AutoHashMapUnmanaged([2]u64, Atual) = .empty;
    defer atuais.deinit(gpa);
    var out: std.ArrayList(Antigo) = .empty;
    errdefer out.deinit(gpa);
    var l = formato.Leitor.abrir(bytes, magic) orelse return out.toOwnedSlice(gpa);
    while (l.proximo()) |c| {
        const r = Registro.ler(c) orelse continue;
        if (r.user != user) continue;
        const campos: []const struct { Campo, []const u8 } = switch (r.tipo) {
            .conta => &.{ .{ .nome, r.a }, .{ .usuario, r.b }, .{ .avatar, r.avatar } },
            .membro => &.{ .{ .apelido, r.a }, .{ .avatar_servidor, r.avatar } },
        };
        for (campos) |cv| {
            const key: [2]u64 = .{ @intFromEnum(cv[0]), r.guild };
            const gop = try atuais.getOrPut(gpa, key);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{ .valor = cv[1], .desde_s = r.quando_s };
                continue;
            }
            if (std.mem.eql(u8, gop.value_ptr.valor, cv[1])) continue;
            try juntar(gpa, &out, .{ .campo = cv[0], .guild = r.guild, .valor = gop.value_ptr.valor, .desde_s = gop.value_ptr.desde_s, .ate_s = r.quando_s });
            gop.value_ptr.* = .{ .valor = cv[1], .desde_s = r.quando_s };
        }
    }
    std.sort.pdq(Antigo, out.items, {}, maisRecente);
    if (out.items.len > max_antigos) out.shrinkRetainingCapacity(max_antigos);
    return out.toOwnedSlice(gpa);
}

/// O mesmo nome usado de novo (A → B → A → B) aparece uma vez só, com a troca mais nova.
/// Vazio (sem nome de exibição, sem apelido, sem foto) não é um nome antigo.
fn juntar(gpa: std.mem.Allocator, out: *std.ArrayList(Antigo), a: Antigo) !void {
    if (a.valor.len == 0) return;
    for (out.items) |*x| if (x.campo == a.campo and x.guild == a.guild and std.mem.eql(u8, x.valor, a.valor)) {
        x.ate_s = @max(x.ate_s, a.ate_s);
        x.desde_s = @min(x.desde_s, a.desde_s);
        return;
    };
    try out.append(gpa, a);
}

fn maisRecente(_: void, a: Antigo, b: Antigo) bool {
    return a.ate_s > b.ate_s;
}

// --- Busca: quem já se chamou assim ---------------------------------------------------

pub const Achado = struct {
    user: Id,
    campo: Campo,
    guild: Id = 0,
    valor: []const u8,
    ate_s: i64,
};

pub const max_achados = 50;

/// O texto aparece no nome? Sem diferença de maiúsculas no ASCII; um @ na frente da
/// consulta é ignorado.
pub fn casa(valor: []const u8, consulta_in: []const u8) bool {
    const consulta = std.mem.trimStart(u8, std.mem.trim(u8, consulta_in, " \t"), "@");
    if (consulta.len == 0 or valor.len < consulta.len) return false;
    for (0..valor.len - consulta.len + 1) |i| {
        if (std.ascii.startsWithIgnoreCase(valor[i..], consulta)) return true;
    }
    return false;
}

/// Quem usou um nome (de exibição, @usuário ou apelido) parecido com `consulta` e depois
/// trocou: o nome de agora não conta (para isso há a busca de membros). Do mais recente
/// para o mais antigo. Os textos apontam para `bytes`.
pub fn buscar(gpa: std.mem.Allocator, bytes: []const u8, consulta: []const u8) ![]Achado {
    var ultimo: std.AutoHashMapUnmanaged(u64, []const u8) = .empty;
    defer ultimo.deinit(gpa);
    var out: std.ArrayList(Achado) = .empty;
    errdefer out.deinit(gpa);
    var l = formato.Leitor.abrir(bytes, magic) orelse return out.toOwnedSlice(gpa);
    while (l.proximo()) |c| {
        const r = Registro.ler(c) orelse continue;
        const gop = try ultimo.getOrPut(gpa, r.chave());
        if (gop.found_existing) if (Registro.ler(gop.value_ptr.*)) |antes| {
            const pares: []const struct { Campo, []const u8, []const u8 } = switch (r.tipo) {
                .conta => &.{ .{ .nome, antes.a, r.a }, .{ .usuario, antes.b, r.b } },
                .membro => &.{.{ .apelido, antes.a, r.a }},
            };
            for (pares) |p| {
                if (std.mem.eql(u8, p[1], p[2]) or !casa(p[1], consulta)) continue;
                try juntarAchado(gpa, &out, .{ .user = r.user, .campo = p[0], .guild = r.guild, .valor = p[1], .ate_s = r.quando_s });
            }
        };
        gop.value_ptr.* = c;
    }
    std.sort.pdq(Achado, out.items, {}, achadoRecente);
    if (out.items.len > max_achados) out.shrinkRetainingCapacity(max_achados);
    return out.toOwnedSlice(gpa);
}

fn juntarAchado(gpa: std.mem.Allocator, out: *std.ArrayList(Achado), a: Achado) !void {
    for (out.items) |*x| if (x.user == a.user and x.campo == a.campo and x.guild == a.guild and std.mem.eql(u8, x.valor, a.valor)) {
        x.ate_s = @max(x.ate_s, a.ate_s);
        return;
    };
    try out.append(gpa, a);
}

fn achadoRecente(_: void, a: Achado, b: Achado) bool {
    return a.ate_s > b.ate_s;
}

// --- Arrumar o arquivo ----------------------------------------------------------------

/// O arquivo de novo, sem os registros repetidos (a mesma pessoa vista igual de novo,
/// depois de sair da memória) e, passando de `max`, sem os mais antigos. Com a assinatura.
pub fn compactar(gpa: std.mem.Allocator, bytes: []const u8, max: usize) ![]u8 {
    var visto: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    defer visto.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, magic);
    var l = formato.Leitor.abrir(bytes, magic) orelse return out.toOwnedSlice(gpa);
    while (l.proximo()) |c| {
        const r = Registro.ler(c) orelse continue;
        const gop = try visto.getOrPut(gpa, r.chave());
        const v = r.valor();
        if (gop.found_existing and gop.value_ptr.* == v) continue;
        gop.value_ptr.* = v;
        try formato.registro(&out, gpa, c);
    }
    if (out.items.len <= max) return out.toOwnedSlice(gpa);
    // Grande demais: fica o fim (os mais novos), cortado no começo de um registro.
    var corte: usize = 4;
    var lc = formato.Leitor.abrir(out.items, magic).?;
    while (out.items.len - corte + 4 > max) {
        _ = lc.proximo() orelse break;
        corte = lc.i;
    }
    const resto = out.items.len - corte;
    std.mem.copyForwards(u8, out.items[4..][0..resto], out.items[corte..]);
    out.shrinkRetainingCapacity(4 + resto);
    return out.toOwnedSlice(gpa);
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

fn conta(user: Id, t: i64, nome: []const u8, usuario: []const u8, av: []const u8) Registro {
    return .{ .tipo = .conta, .quando_s = t, .user = user, .a = nome, .b = usuario, .avatar = av };
}

fn membro(user: Id, guild: Id, t: i64, nick: []const u8, av: []const u8) Registro {
    return .{ .tipo = .membro, .quando_s = t, .user = user, .guild = guild, .a = nick, .avatar = av };
}

fn arquivo(gpa: std.mem.Allocator, regs: []const Registro) !std.ArrayList(u8) {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(gpa, magic);
    var buf: [1024]u8 = undefined;
    for (regs) |*r| try formato.registro(&out, gpa, r.escrever(&buf).?);
    return out;
}

test "histórico de perfis: registro ida e volta" {
    var buf: [1024]u8 = undefined;
    const r = membro(7, 99, 1_700_000_000, "Kaká do Zig", "a_abc");
    const c = r.escrever(&buf).?;
    const l = Registro.ler(c).?;
    try tt.expectEqual(Tipo.membro, l.tipo);
    try tt.expectEqual(@as(Id, 7), l.user);
    try tt.expectEqual(@as(Id, 99), l.guild);
    try tt.expectEqual(@as(i64, 1_700_000_000), l.quando_s);
    try tt.expectEqualStrings("Kaká do Zig", l.a);
    try tt.expectEqualStrings("a_abc", l.avatar);
    // Tipo desconhecido e conteúdo cortado: nada.
    var ruim = buf;
    ruim[0] = 9;
    try tt.expect(Registro.ler(ruim[0..c.len]) == null);
    try tt.expect(Registro.ler(c[0 .. c.len - 1]) == null);
}

test "histórico de perfis: a primeira vez é a base, depois só as mudanças" {
    const gpa = tt.allocator;
    var u = try Ultimos.init(gpa, 16);
    defer u.deinit(gpa);
    const a = conta(5, 10, "kaio", "kaio", "h1");
    try tt.expect(decidir(&u, &a)); // base
    try tt.expect(!decidir(&u, &a)); // igual
    try tt.expect(!decidir(&u, &conta(5, 20, "kaio", "kaio", "h1")));
    try tt.expect(decidir(&u, &conta(5, 30, "kaiozin", "kaio", "h1"))); // mudou o nome
    try tt.expect(decidir(&u, &conta(5, 40, "kaiozin", "kaio", "h2"))); // e a foto
    // O membro sem apelido nem foto, nunca visto: nada (e não ocupa lugar).
    try tt.expect(!decidir(&u, &membro(5, 1, 50, "", "")));
    try tt.expect(!u.contem(chaveDe(.membro, 5, 1)));
    // Pôs apelido: base; tirou: mudança (o vazio de agora vale).
    try tt.expect(decidir(&u, &membro(5, 1, 60, "Kaká", "")));
    try tt.expect(decidir(&u, &membro(5, 1, 70, "", "")));
    try tt.expect(!decidir(&u, &membro(5, 1, 80, "", "")));
    // Outro servidor é outra chave.
    try tt.expect(decidir(&u, &membro(5, 2, 90, "K", "")));
}

test "histórico de perfis: tamanho fixo, sai o visto há mais tempo" {
    const gpa = tt.allocator;
    var u = try Ultimos.init(gpa, 1); // um grupo só: 4 lugares
    defer u.deinit(gpa);
    for (1..5) |i| try tt.expectEqual(Ultimos.Visto.novo, u.ver(i, 0));
    _ = u.ver(1, 0); // o 1 foi visto de novo agora
    try tt.expectEqual(Ultimos.Visto.novo, u.ver(9, 0)); // sai o 2 (o mais velho)
    try tt.expect(u.contem(1) and !u.contem(2) and u.contem(3) and u.contem(9));
    try tt.expectEqual(@as(usize, 4), u.entradas.len);
}

test "histórico de perfis: carregar do arquivo e perceber a mudança de quando o app estava fechado" {
    const gpa = tt.allocator;
    var f = try arquivo(gpa, &.{ conta(5, 10, "kaio", "kaio", "h1"), conta(5, 30, "kaiozin", "kaio", "h1") });
    defer f.deinit(gpa);
    var u = try Ultimos.init(gpa, 16);
    defer u.deinit(gpa);
    carregar(&u, f.items);
    try tt.expect(!decidir(&u, &conta(5, 50, "kaiozin", "kaio", "h1")));
    try tt.expect(decidir(&u, &conta(5, 60, "kaio1️⃣3️⃣⭐", "kaio", "h1")));
}

test "histórico de perfis: os nomes antigos da pessoa, do mais novo ao mais antigo" {
    const gpa = tt.allocator;
    var f = try arquivo(gpa, &.{
        conta(5, 100, "kaio", "kaio_", "h1"),
        conta(6, 110, "outra", "outra", ""),
        conta(5, 200, "kaiozin", "kaio_", "h1"),
        membro(5, 77, 210, "Kaká", ""),
        conta(5, 300, "kaio1️⃣3️⃣⭐", "kaio", "h2"),
        conta(5, 300, "kaio1️⃣3️⃣⭐", "kaio", "h2"), // repetido (saiu da memória)
        membro(5, 77, 400, "Kaká do Zig", ""),
        conta(5, 500, "kaiozin", "kaio", "h2"), // voltou a um nome de antes
    });
    defer f.deinit(gpa);
    const l = try montar(gpa, f.items, 5);
    defer gpa.free(l);
    // nome: kaio (100→200), kaiozin (200→300), kaio1️⃣3️⃣⭐ (300→500); @: kaio_; foto: h1;
    // apelido: Kaká. "kaiozin" é o de agora de novo, mas também foi antigo (a tela tira o
    // que é igual ao de agora).
    try tt.expectEqual(@as(usize, 6), l.len);
    try tt.expectEqual(Campo.nome, l[0].campo);
    try tt.expectEqualStrings("kaio1️⃣3️⃣⭐", l[0].valor);
    try tt.expectEqual(@as(i64, 500), l[0].ate_s);
    try tt.expectEqual(Campo.apelido, l[1].campo);
    try tt.expectEqualStrings("Kaká", l[1].valor);
    try tt.expectEqual(@as(Id, 77), l[1].guild);
    var tem_foto = false;
    var tem_usuario = false;
    for (l) |a| {
        if (a.campo == .avatar) tem_foto = std.mem.eql(u8, a.valor, "h1");
        if (a.campo == .usuario) tem_usuario = std.mem.eql(u8, a.valor, "kaio_") and a.desde_s == 100 and a.ate_s == 300;
    }
    try tt.expect(tem_foto and tem_usuario);
    // Quem nunca mudou não tem nada.
    const nada = try montar(gpa, f.items, 6);
    defer gpa.free(nada);
    try tt.expectEqual(@as(usize, 0), nada.len);
}

test "histórico de perfis: busca por um nome antigo" {
    const gpa = tt.allocator;
    var f = try arquivo(gpa, &.{
        conta(5, 100, "Kaiozin", "kaio", "h1"),
        conta(6, 100, "kaiozão", "zao", ""),
        conta(5, 200, "kaio", "kaio", "h1"),
        membro(7, 3, 250, "kaiozin do server", ""),
        membro(7, 3, 260, "outro", ""),
    });
    defer f.deinit(gpa);
    const r = try buscar(gpa, f.items, "@KAIOZ");
    defer gpa.free(r);
    // "Kaiozin" (5, trocou em 200) e o apelido de 7; "kaiozão" ainda é o nome do 6: fora.
    try tt.expectEqual(@as(usize, 2), r.len);
    try tt.expectEqual(@as(Id, 7), r[0].user);
    try tt.expectEqual(Campo.apelido, r[0].campo);
    try tt.expectEqual(@as(Id, 5), r[1].user);
    try tt.expectEqualStrings("Kaiozin", r[1].valor);
    const vazio = try buscar(gpa, f.items, "  ");
    defer gpa.free(vazio);
    try tt.expectEqual(@as(usize, 0), vazio.len);
}

test "histórico de perfis: compactar junta os repetidos e corta o mais antigo" {
    const gpa = tt.allocator;
    var f = try arquivo(gpa, &.{
        conta(5, 100, "kaio", "kaio", ""),
        conta(5, 150, "kaio", "kaio", ""), // repetido
        conta(5, 200, "kaiozin", "kaio", ""),
        conta(6, 210, "ana", "ana", ""),
        conta(6, 220, "ana", "ana", ""), // repetido
    });
    defer f.deinit(gpa);
    const c = try compactar(gpa, f.items, 1 << 20);
    defer gpa.free(c);
    var n: usize = 0;
    var l = formato.Leitor.abrir(c, magic).?;
    while (l.proximo()) |_| n += 1;
    try tt.expectEqual(@as(usize, 3), n);
    // Com teto pequeno: só os mais novos, e o arquivo continua legível do começo.
    const curto = try compactar(gpa, f.items, 4 + 80);
    defer gpa.free(curto);
    try tt.expect(curto.len <= 4 + 80);
    var l2 = formato.Leitor.abrir(curto, magic).?;
    var ultimo: ?Registro = null;
    var n2: usize = 0;
    while (l2.proximo()) |x| {
        ultimo = Registro.ler(x);
        n2 += 1;
    }
    try tt.expect(!l2.estragado and !l2.cortado);
    try tt.expectEqual(@as(usize, 2), n2);
    try tt.expectEqualStrings("ana", ultimo.?.a);
}
