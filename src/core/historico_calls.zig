//! Histórico das calls de cada canal de voz: quem entrou e saiu, quando, e quanto tempo
//! ficou. Vem dos VOICE_STATE_UPDATE (e da lista de quem já estava, no READY e no
//! GUILD_CREATE) enquanto o app está aberto: o que aconteceu com ele fechado não entra, e
//! a tela diz isso.
//!
//! Na memória ficam só as sessões abertas (quem está numa call agora, `Abertas`). Cada
//! uma que fecha vira um registro (core/historico_formato.zig, "LCH1") num arquivo por mês
//! (`calls-2026-12.lch`); os meses de mais de 90 dias saem, e o total tem um teto. Quem
//! já estava na call quando o app viu pela primeira vez fica marcado (`ja_estava`: a
//! entrada é aproximada), quem saiu com o app desconectado também (`aproximado`), e quem
//! ainda estava lá quando o app fechou fecha com a hora da saída do app
//! (`aberta_ao_sair`). Puro e testado no `zig build test`.
const std = @import("std");
const formato = @import("historico_formato.zig");
const Id = @import("types.zig").Id;

pub const magic = "LCH1";

/// Pessoas em call ao mesmo tempo que o app acompanha (passando disso, quem entra não é
/// anotado até alguém sair).
pub const max_abertas = 4096;
/// Os meses que terminaram há mais que isso saem.
pub const dias_guardados = 90;
/// Teto de todos os meses juntos.
pub const max_total: u64 = 8 << 20;
/// Sessões de um canal que a tela lê, no máximo (as mais novas).
pub const max_lidas = 3000;

pub const ja_estava: u8 = 1;
pub const aberta_ao_sair: u8 = 2;
pub const aproximado: u8 = 4;
/// Só na tela: ainda na call agora (o fim é o agora).
pub const ao_vivo: u8 = 8;

pub const Sessao = struct {
    channel: Id,
    guild: Id,
    user: Id,
    entrou_s: i64,
    saiu_s: i64,
    flags: u8 = 0,
    /// O nome e a foto de quando saiu (a pessoa pode sumir do Store depois).
    nome: []const u8 = "",
    avatar: []const u8 = "",

    pub fn duracao(s: *const Sessao) i64 {
        return @max(s.saiu_s - s.entrou_s, 0);
    }

    pub fn escrever(s: *const Sessao, buf: []u8) ?[]const u8 {
        var e: formato.Escrita = .{ .buf = buf };
        e.int(u64, s.channel);
        e.int(u64, s.guild);
        e.int(u64, s.user);
        e.int(i64, s.entrou_s);
        e.int(i64, s.saiu_s);
        e.int(u8, s.flags & (ja_estava | aberta_ao_sair | aproximado));
        e.str(s.nome);
        e.str(s.avatar);
        return e.bytes();
    }

    /// Os textos apontam para dentro de `c`.
    pub fn ler(c: []const u8) ?Sessao {
        var r: formato.Leitura = .{ .b = c };
        var s: Sessao = .{ .channel = r.int(u64) catch return null, .guild = r.int(u64) catch return null, .user = r.int(u64) catch return null, .entrou_s = r.int(i64) catch return null, .saiu_s = r.int(i64) catch return null };
        s.flags = r.int(u8) catch return null;
        s.nome = r.str() catch return null;
        s.avatar = r.str() catch return null;
        return s;
    }
};

// --- As sessões abertas ---------------------------------------------------------------

pub const Aberta = struct { channel: Id, guild: Id, desde_s: i64, flags: u8 = 0 };

/// Uma sessão que acabou de fechar (o nome e a foto quem chama põe).
pub const Fechada = struct { user: Id, aberta: Aberta, saiu_s: i64, flags: u8 };

/// Por (pessoa, servidor): uma conta de verdade só fica numa call de cada vez, mas um bot
/// pode estar numa em cada servidor.
pub const Chave = [2]Id;

pub const Abertas = struct {
    por_pessoa: std.AutoHashMapUnmanaged(Chave, Aberta) = .empty,

    pub fn deinit(a: *Abertas, gpa: std.mem.Allocator) void {
        a.por_pessoa.deinit(gpa);
    }

    pub fn count(a: *const Abertas) usize {
        return a.por_pessoa.count();
    }

    fn fechar(a: *Abertas, gpa: std.mem.Allocator, k: Chave, now_s: i64, extra: u8, out: *std.ArrayList(Fechada)) !void {
        const kv = a.por_pessoa.fetchRemove(k) orelse return;
        try out.append(gpa, .{ .user = k[0], .aberta = kv.value, .saiu_s = @max(now_s, kv.value.desde_s), .flags = kv.value.flags | extra });
    }

    fn abrir(a: *Abertas, gpa: std.mem.Allocator, user: Id, channel: Id, guild: Id, now_s: i64, flags: u8) !void {
        if (a.por_pessoa.count() >= max_abertas) return;
        try a.por_pessoa.put(gpa, .{ user, guild }, .{ .channel = channel, .guild = guild, .desde_s = now_s, .flags = flags });
    }

    /// Um VOICE_STATE_UPDATE: `channel` null = saiu da call do servidor `guild` (0 = não
    /// se sabe de qual: sai de todas). Mesmo canal (mudo, câmera) não muda nada; outro
    /// canal do mesmo servidor fecha um e abre o outro.
    pub fn mudou(a: *Abertas, gpa: std.mem.Allocator, user: Id, channel: ?Id, guild: Id, now_s: i64, out: *std.ArrayList(Fechada)) !void {
        if (user == 0) return;
        const ch = channel orelse 0;
        if (ch == 0 and guild == 0) {
            var sair: std.ArrayList(Chave) = .empty;
            defer sair.deinit(gpa);
            var it = a.por_pessoa.keyIterator();
            while (it.next()) |k| if (k[0] == user) try sair.append(gpa, k.*);
            for (sair.items) |k| try a.fechar(gpa, k, now_s, 0, out);
            return;
        }
        const k: Chave = .{ user, guild };
        if (a.por_pessoa.get(k)) |x| {
            if (x.channel == ch) return;
            try a.fechar(gpa, k, now_s, 0, out);
        }
        if (ch != 0) try a.abrir(gpa, user, ch, guild, now_s, 0);
    }

    /// Quem está em call agora, de uma lista inteira (READY: `cobertos` com os servidores
    /// dele; GUILD_CREATE: só o servidor que chegou). Quem estava aberto num desses
    /// servidores e não está na lista saiu com o app sem ver (`aproximado`); quem está na
    /// lista e não estava aberto já estava lá (`ja_estava`).
    pub fn sincronizar(a: *Abertas, gpa: std.mem.Allocator, cobertos: []const Id, presentes: []const Presente, now_s: i64, out: *std.ArrayList(Fechada)) !void {
        // Primeiro quem sumiu (antes de abrir os novos, que podem ser a mesma pessoa).
        var sair: std.ArrayList(Chave) = .empty;
        defer sair.deinit(gpa);
        var it = a.por_pessoa.iterator();
        while (it.next()) |kv| {
            if (std.mem.indexOfScalar(Id, cobertos, kv.value_ptr.guild) == null) continue;
            const ainda = for (presentes) |p| {
                if (p.user == kv.key_ptr[0] and p.guild == kv.key_ptr[1] and p.channel == kv.value_ptr.channel) break true;
            } else false;
            if (!ainda) try sair.append(gpa, kv.key_ptr.*);
        }
        for (sair.items) |k| try a.fechar(gpa, k, now_s, aproximado, out);
        for (presentes) |p| {
            if (p.user == 0 or p.channel == 0) continue;
            const k: Chave = .{ p.user, p.guild };
            if (a.por_pessoa.get(k)) |x| {
                if (x.channel == p.channel) continue;
                try a.fechar(gpa, k, now_s, aproximado, out);
            }
            try a.abrir(gpa, p.user, p.channel, p.guild, now_s, ja_estava);
        }
    }

    /// Saímos de um servidor (ou ele sumiu): as sessões de lá fecham agora.
    pub fn fecharServidor(a: *Abertas, gpa: std.mem.Allocator, guild: Id, now_s: i64, out: *std.ArrayList(Fechada)) !void {
        var sair: std.ArrayList(Chave) = .empty;
        defer sair.deinit(gpa);
        var it = a.por_pessoa.iterator();
        while (it.next()) |kv| if (kv.value_ptr.guild == guild) try sair.append(gpa, kv.key_ptr.*);
        for (sair.items) |k| try a.fechar(gpa, k, now_s, aproximado, out);
    }

    /// O app vai fechar (ou o histórico foi desligado, ou a conta trocou): todas fecham
    /// agora, com `extra` (`aberta_ao_sair`).
    pub fn fecharTudo(a: *Abertas, gpa: std.mem.Allocator, now_s: i64, extra: u8, out: *std.ArrayList(Fechada)) !void {
        var it = a.por_pessoa.iterator();
        while (it.next()) |kv| try out.append(gpa, .{ .user = kv.key_ptr[0], .aberta = kv.value_ptr.*, .saiu_s = @max(now_s, kv.value_ptr.desde_s), .flags = kv.value_ptr.flags | extra });
        a.por_pessoa.clearRetainingCapacity();
    }
};

pub const Presente = struct { channel: Id, user: Id, guild: Id };

// --- Os arquivos de cada mês ----------------------------------------------------------

pub const Mes = struct {
    ano: u16,
    mes: u8,

    pub fn de(unix_s: i64) Mes {
        const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(std.math.clamp(unix_s, 0, 253402300799)) };
        const yd = es.getEpochDay().calculateYearDay();
        const md = yd.calculateMonthDay();
        return .{ .ano = yd.year, .mes = md.month.numeric() };
    }

    pub fn anterior(m: Mes) Mes {
        return if (m.mes == 1) .{ .ano = m.ano - 1, .mes = 12 } else .{ .ano = m.ano, .mes = m.mes - 1 };
    }

    pub fn eql(a: Mes, b: Mes) bool {
        return a.ano == b.ano and a.mes == b.mes;
    }

    fn ordem(m: Mes) u32 {
        return @as(u32, m.ano) * 12 + m.mes - 1;
    }

    /// Quando o mês termina (o primeiro segundo do mês seguinte, UTC).
    pub fn fim(m: Mes) i64 {
        const prox: Mes = if (m.mes == 12) .{ .ano = m.ano + 1, .mes = 1 } else .{ .ano = m.ano, .mes = m.mes + 1 };
        return diasDesde1970(prox.ano, prox.mes, 1) * 86400;
    }

    /// "calls-2026-12.lch".
    pub fn nome(m: Mes, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "calls-{d:0>4}-{d:0>2}.lch", .{ m.ano, m.mes }) catch "";
    }

    pub fn deNome(n: []const u8) ?Mes {
        if (n.len != "calls-2026-12.lch".len or !std.mem.startsWith(u8, n, "calls-") or !std.mem.endsWith(u8, n, ".lch") or n[10] != '-') return null;
        const ano = std.fmt.parseInt(u16, n[6..10], 10) catch return null;
        const mes = std.fmt.parseInt(u8, n[11..13], 10) catch return null;
        if (mes < 1 or mes > 12 or ano < 2015) return null;
        return .{ .ano = ano, .mes = mes };
    }
};

/// Dias de 1970-01-01 até a data (o algoritmo de dias do calendário civil).
fn diasDesde1970(ano: u16, mes: u8, dia: u8) i64 {
    const y: i64 = @as(i64, ano) - @as(i64, if (mes <= 2) 1 else 0);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp: i64 = @mod(@as(i64, mes) + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + @as(i64, dia) - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

pub const Arquivo = struct { mes: Mes, bytes: u64 };

pub const Poda = struct {
    /// Índices em `arquivos` para apagar.
    apagar: []usize,
    /// O mês de agora sozinho já passou do teto: não grava mais nada até o mês virar.
    cheio: bool,
};

/// O que sai: os meses que terminaram há mais de `dias_guardados`, e depois, enquanto o
/// total passar de `teto`, o mais antigo (nunca o mês de agora). `buf` guarda os índices.
pub fn podar(arquivos: []const Arquivo, agora_s: i64, teto: u64, buf: []usize) Poda {
    const atual = Mes.de(agora_s);
    var n: usize = 0;
    var total: u64 = 0;
    var vivo: [64]bool = @splat(true);
    for (arquivos, 0..) |a, i| {
        if (i >= vivo.len) break;
        if (!a.mes.eql(atual) and a.mes.fim() + dias_guardados * 86400 < agora_s) {
            vivo[i] = false;
            if (n < buf.len) {
                buf[n] = i;
                n += 1;
            }
        } else total += a.bytes;
    }
    while (total > teto) {
        var velho: ?usize = null;
        for (arquivos, 0..) |a, i| {
            if (i >= vivo.len or !vivo[i] or a.mes.eql(atual)) continue;
            if (velho == null or a.mes.ordem() < arquivos[velho.?].mes.ordem()) velho = i;
        }
        const v = velho orelse break;
        vivo[v] = false;
        total -= arquivos[v].bytes;
        if (n < buf.len) {
            buf[n] = v;
            n += 1;
        }
    }
    var cheio = false;
    for (arquivos, 0..) |a, i| if (i < vivo.len and vivo[i] and a.mes.eql(atual) and a.bytes >= teto) {
        cheio = true;
    };
    return .{ .apagar = buf[0..n], .cheio = cheio };
}

/// Os meses que ainda podem ter algo (o de agora e os anteriores dentro dos 90 dias),
/// do mais novo para o mais antigo.
pub fn mesesVivos(agora_s: i64, out: []Mes) []Mes {
    var m = Mes.de(agora_s);
    var n: usize = 0;
    while (n < out.len) {
        out[n] = m;
        n += 1;
        const ant = m.anterior();
        if (ant.fim() + dias_guardados * 86400 < agora_s) break;
        m = ant;
    }
    return out[0..n];
}

// --- Leitura: as calls de um canal ----------------------------------------------------

/// As sessões do canal num arquivo, copiadas (os textos) para `a`.
pub fn lerCanal(a: std.mem.Allocator, bytes: []const u8, channel: Id, out: *std.ArrayList(Sessao)) !void {
    var l = formato.Leitor.abrir(bytes, magic) orelse return;
    while (l.proximo()) |c| {
        const s = Sessao.ler(c) orelse continue;
        if (s.channel != channel) continue;
        var x = s;
        x.nome = try a.dupe(u8, s.nome);
        x.avatar = try a.dupe(u8, s.avatar);
        try out.append(a, x);
    }
}

/// Uma call: um trecho em que o canal teve gente sem parar (quem entra até um minuto
/// depois de todo mundo sair conta na mesma).
pub const Bloco = struct { inicio_s: i64, fim_s: i64, primeira: usize, n: usize };

pub const folga_s: i64 = 60;

/// Ordena as sessões (por entrada) e junta em calls; as calls saem da mais nova para a
/// mais antiga, cada uma com as sessões dela em `sessoes[primeira..][0..n]`, na ordem de
/// chegada.
pub fn agrupar(gpa: std.mem.Allocator, sessoes: []Sessao, out: *std.ArrayList(Bloco)) !void {
    std.sort.pdq(Sessao, sessoes, {}, entrouAntes);
    var i: usize = 0;
    while (i < sessoes.len) {
        var b: Bloco = .{ .inicio_s = sessoes[i].entrou_s, .fim_s = sessoes[i].saiu_s, .primeira = i, .n = 1 };
        i += 1;
        while (i < sessoes.len and sessoes[i].entrou_s <= b.fim_s + folga_s) : (i += 1) {
            b.fim_s = @max(b.fim_s, sessoes[i].saiu_s);
            b.n += 1;
        }
        try out.append(gpa, b);
    }
    std.mem.reverse(Bloco, out.items);
}

fn entrouAntes(_: void, a: Sessao, b: Sessao) bool {
    return if (a.entrou_s != b.entrou_s) a.entrou_s < b.entrou_s else a.user < b.user;
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

test "histórico de calls: entrar, sair e trocar de canal" {
    const gpa = tt.allocator;
    var a: Abertas = .{};
    defer a.deinit(gpa);
    var f: std.ArrayList(Fechada) = .empty;
    defer f.deinit(gpa);
    try a.mudou(gpa, 7, 100, 1, 1000, &f);
    try a.mudou(gpa, 7, 100, 1, 1010, &f); // mudo, câmera: nada
    try tt.expectEqual(@as(usize, 0), f.items.len);
    try a.mudou(gpa, 7, 200, 1, 1060, &f); // foi para outro canal
    try tt.expectEqual(@as(usize, 1), f.items.len);
    try tt.expectEqual(@as(Id, 100), f.items[0].aberta.channel);
    try tt.expectEqual(@as(i64, 1000), f.items[0].aberta.desde_s);
    try tt.expectEqual(@as(i64, 1060), f.items[0].saiu_s);
    try tt.expectEqual(@as(u8, 0), f.items[0].flags);
    try a.mudou(gpa, 7, null, 1, 1100, &f); // saiu
    try tt.expectEqual(@as(usize, 2), f.items.len);
    try tt.expectEqual(@as(Id, 200), f.items[1].aberta.channel);
    try tt.expectEqual(@as(i64, 40), f.items[1].saiu_s - f.items[1].aberta.desde_s);
    try tt.expectEqual(@as(usize, 0), a.count());
    // Sair sem ter entrado (o app abriu depois): nada.
    try a.mudou(gpa, 8, null, 1, 1200, &f);
    try tt.expectEqual(@as(usize, 2), f.items.len);
}

test "histórico de calls: quem já estava, quem saiu sem o app ver e o fechamento ao sair" {
    const gpa = tt.allocator;
    var a: Abertas = .{};
    defer a.deinit(gpa);
    var f: std.ArrayList(Fechada) = .empty;
    defer f.deinit(gpa);
    // READY: duas pessoas no servidor 1, uma no 2.
    try a.sincronizar(gpa, &.{ 1, 2 }, &.{ .{ .channel = 100, .user = 7, .guild = 1 }, .{ .channel = 100, .user = 8, .guild = 1 }, .{ .channel = 300, .user = 9, .guild = 2 } }, 500, &f);
    try tt.expectEqual(@as(usize, 3), a.count());
    try tt.expectEqual(ja_estava, a.por_pessoa.get(.{ 7, 1 }).?.flags);
    // Um READY novo (a sessão caiu): o 8 saiu sem o app ver, o 7 foi para o canal 101.
    try a.sincronizar(gpa, &.{ 1, 2 }, &.{ .{ .channel = 101, .user = 7, .guild = 1 }, .{ .channel = 300, .user = 9, .guild = 2 } }, 900, &f);
    try tt.expectEqual(@as(usize, 2), f.items.len);
    for (f.items) |x| {
        try tt.expectEqual(@as(i64, 900), x.saiu_s);
        try tt.expect(x.flags & aproximado != 0 and x.flags & ja_estava != 0);
    }
    try tt.expectEqual(@as(Id, 101), a.por_pessoa.get(.{ 7, 1 }).?.channel);
    // O GUILD_CREATE do servidor 2 sem ninguém: só o 9 fecha (o servidor 1 não é coberto).
    try a.sincronizar(gpa, &.{2}, &.{}, 950, &f);
    try tt.expectEqual(@as(usize, 3), f.items.len);
    try tt.expectEqual(@as(Id, 9), f.items[2].user);
    try tt.expect(a.por_pessoa.contains(.{ 7, 1 }));
    // O app fecha: quem estava fecha com a hora da saída, marcado.
    try a.mudou(gpa, 10, 101, 1, 960, &f);
    try a.fecharTudo(gpa, 1000, aberta_ao_sair, &f);
    try tt.expectEqual(@as(usize, 5), f.items.len);
    for (f.items[3..]) |x| {
        try tt.expectEqual(@as(i64, 1000), x.saiu_s);
        try tt.expect(x.flags & aberta_ao_sair != 0);
    }
    // O 10 entrou com o app vendo: só a marca da saída; o 7 já estava desde o READY.
    for (f.items[3..]) |x| try tt.expectEqual(if (x.user == 10) aberta_ao_sair else aberta_ao_sair | ja_estava, x.flags);
    try tt.expectEqual(@as(usize, 0), a.count());
}

test "histórico de calls: sair de um servidor fecha as calls de lá" {
    const gpa = tt.allocator;
    var a: Abertas = .{};
    defer a.deinit(gpa);
    var f: std.ArrayList(Fechada) = .empty;
    defer f.deinit(gpa);
    try a.mudou(gpa, 7, 100, 1, 10, &f);
    try a.mudou(gpa, 8, 300, 2, 10, &f);
    try a.fecharServidor(gpa, 1, 50, &f);
    try tt.expectEqual(@as(usize, 1), f.items.len);
    try tt.expectEqual(@as(Id, 7), f.items[0].user);
    try tt.expect(a.por_pessoa.contains(.{ 8, 2 }));
}

test "histórico de calls: um bot em call em dois servidores" {
    const gpa = tt.allocator;
    var a: Abertas = .{};
    defer a.deinit(gpa);
    var f: std.ArrayList(Fechada) = .empty;
    defer f.deinit(gpa);
    try a.mudou(gpa, 9, 100, 1, 10, &f);
    try a.mudou(gpa, 9, 300, 2, 20, &f);
    try tt.expectEqual(@as(usize, 2), a.count());
    try tt.expectEqual(@as(usize, 0), f.items.len);
    // Saiu da do servidor 2: a do 1 continua.
    try a.mudou(gpa, 9, null, 2, 30, &f);
    try tt.expectEqual(@as(usize, 1), f.items.len);
    try tt.expectEqual(@as(Id, 300), f.items[0].aberta.channel);
    try tt.expect(a.por_pessoa.contains(.{ 9, 1 }));
    // Saiu sem dizer de onde: sai de todas.
    try a.mudou(gpa, 9, 300, 2, 40, &f);
    try a.mudou(gpa, 9, null, 0, 50, &f);
    try tt.expectEqual(@as(usize, 3), f.items.len);
    try tt.expectEqual(@as(usize, 0), a.count());
}

test "histórico de calls: registro ida e volta e leitura de um canal" {
    const gpa = tt.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, magic);
    var buf: [600]u8 = undefined;
    const regs = [_]Sessao{
        .{ .channel = 100, .guild = 1, .user = 7, .entrou_s = 10, .saiu_s = 70, .flags = ja_estava | ao_vivo, .nome = "Kaká", .avatar = "h1" },
        .{ .channel = 200, .guild = 1, .user = 8, .entrou_s = 20, .saiu_s = 30, .nome = "outro" },
        .{ .channel = 100, .guild = 1, .user = 8, .entrou_s = 40, .saiu_s = 90 },
    };
    for (&regs) |*r| try formato.registro(&out, gpa, r.escrever(&buf).?);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var l: std.ArrayList(Sessao) = .empty;
    try lerCanal(arena.allocator(), out.items, 100, &l);
    try tt.expectEqual(@as(usize, 2), l.items.len);
    try tt.expectEqualStrings("Kaká", l.items[0].nome);
    // `ao_vivo` é só da tela: não vai para o disco.
    try tt.expectEqual(ja_estava, l.items[0].flags);
    try tt.expectEqual(@as(i64, 60), l.items[0].duracao());
}

test "histórico de calls: juntar as sessões em calls" {
    const gpa = tt.allocator;
    var s = [_]Sessao{
        .{ .channel = 1, .guild = 1, .user = 3, .entrou_s = 5000, .saiu_s = 5100 },
        .{ .channel = 1, .guild = 1, .user = 1, .entrou_s = 100, .saiu_s = 400 },
        .{ .channel = 1, .guild = 1, .user = 2, .entrou_s = 300, .saiu_s = 900 },
        .{ .channel = 1, .guild = 1, .user = 4, .entrou_s = 930, .saiu_s = 1000 }, // 30 s depois: mesma call
    };
    var b: std.ArrayList(Bloco) = .empty;
    defer b.deinit(gpa);
    try agrupar(gpa, &s, &b);
    try tt.expectEqual(@as(usize, 2), b.items.len);
    // A mais nova primeiro.
    try tt.expectEqual(@as(i64, 5000), b.items[0].inicio_s);
    try tt.expectEqual(@as(usize, 1), b.items[0].n);
    try tt.expectEqual(@as(i64, 100), b.items[1].inicio_s);
    try tt.expectEqual(@as(i64, 1000), b.items[1].fim_s);
    try tt.expectEqual(@as(usize, 3), b.items[1].n);
    try tt.expectEqual(@as(Id, 1), s[b.items[1].primeira].user);
}

test "histórico de calls: meses, nomes dos arquivos e a poda" {
    // 2026-12-08 12:00 UTC.
    const agora: i64 = 1796731200;
    const m = Mes.de(agora);
    try tt.expectEqual(@as(u16, 2026), m.ano);
    try tt.expectEqual(@as(u8, 12), m.mes);
    var nb: [32]u8 = undefined;
    try tt.expectEqualStrings("calls-2026-12.lch", m.nome(&nb));
    try tt.expect(Mes.deNome("calls-2026-12.lch").?.eql(m));
    try tt.expect(Mes.deNome("calls-2026-13.lch") == null);
    try tt.expect(Mes.deNome("perfis.lph") == null);
    // O fim de novembro é o 1º de dezembro.
    try tt.expectEqual(@as(i64, 1796083200), (Mes{ .ano = 2026, .mes = 11 }).fim());
    try tt.expectEqual(@as(i64, 1798761600), m.fim());
    // Vivos: dezembro, novembro, outubro, setembro (terminou em 1º/10, há 68 dias) e
    // agosto (terminou em 1º/9, há 98 dias: fora).
    var vb: [12]Mes = undefined;
    const vivos = mesesVivos(agora, &vb);
    try tt.expectEqual(@as(usize, 4), vivos.len);
    try tt.expect(vivos[3].eql(.{ .ano = 2026, .mes = 9 }));
    // A poda: agosto (velho demais) sai; com teto, o mais antigo que sobrou também.
    const arqs = [_]Arquivo{
        .{ .mes = .{ .ano = 2026, .mes = 8 }, .bytes = 100 },
        .{ .mes = .{ .ano = 2026, .mes = 12 }, .bytes = 300 },
        .{ .mes = .{ .ano = 2026, .mes = 10 }, .bytes = 400 },
        .{ .mes = .{ .ano = 2026, .mes = 11 }, .bytes = 500 },
    };
    var pb: [8]usize = undefined;
    const p1 = podar(&arqs, agora, 10_000, &pb);
    try tt.expectEqualSlices(usize, &.{0}, p1.apagar);
    try tt.expect(!p1.cheio);
    const p2 = podar(&arqs, agora, 900, &pb);
    try tt.expectEqualSlices(usize, &.{ 0, 2 }, p2.apagar);
    // O mês de agora nunca sai; sozinho acima do teto, o histórico para de gravar.
    const p3 = podar(&arqs, agora, 250, &pb);
    try tt.expectEqual(@as(usize, 3), p3.apagar.len);
    try tt.expect(p3.cheio);
}
