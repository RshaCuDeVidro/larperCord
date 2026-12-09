//! Os gatilhos (Configurações → Notificações → Gatilhos): regras que só AVISAM, aqui no
//! computador, quando algo que o app já recebe acontece. "kaio e juan juntos numa call",
//! "3 ou mais pessoas no canal X", "alguém falou 'cs' no #geral", "abriu vaga no canal
//! cheio", "fulano começou uma transmissão", "um amigo ficou online", "3 amigos jogando o
//! mesmo jogo", "reagiram à minha mensagem".
//!
//! O que um gatilho faz é sempre local: notificação, aviso dentro do app, som, o mascote,
//! abrir o canal, piscar a janela e, para quem ligar, um comando do computador. Nunca
//! nada na conta (entrar numa call, mandar mensagem, reagir): isso é self-bot, e o
//! Discord bane contas por isso.
//!
//! Uma lista só, em ordem: a primeira regra ligada que bate com um acontecimento (e não
//! está esperando a `espera` dela passar) é a que avisa; as de baixo ficam quietas para
//! aquele acontecimento. Também moram aqui as duas listas de pessoas: "sempre notificar"
//! (passa por cima do Não perturbe e do silenciado, menos a mensagem @silent) e "não
//! tocar chamadas de".
//!
//! Sem app, sem SDL, sem rede (testado em `zig build test`): quem monta os fatos a partir
//! dos eventos e faz o que a regra pede é app_gatilhos.zig. `bate` e `avaliar` são a
//! pergunta inteira; o editor de nós da 0.9 vai montar as mesmas `Regra`.
const std = @import("std");
const kdl = @import("../theme/kdl.zig");
const filtros = @import("filtros.zig");
const regex = @import("regex.zig");
const Id = @import("types.zig").Id;

pub const max_regras = 64;
/// Pessoas de uma regra ("kaio e juan juntos": até 4).
pub const max_quem = 4;
/// Pessoas em cada uma das listas (sempre notificar, não tocar).
pub const max_pessoas = 200;

pub fn Texto(comptime n: usize) type {
    return struct {
        const Self = @This();
        len: u16 = 0,
        buf: [n]u8 = undefined,

        pub fn slice(x: *const Self) []const u8 {
            return x.buf[0..x.len];
        }

        /// Corta sem deixar um caractere pela metade.
        pub fn set(x: *Self, s: []const u8) void {
            var k = @min(s.len, n);
            while (k > 0 and k < s.len and (s[k] & 0xC0) == 0x80) k -= 1;
            std.mem.copyForwards(u8, x.buf[0..k], s[0..k]);
            x.len = @intCast(k);
        }

        pub fn de(s: []const u8) Self {
            var x: Self = .{};
            x.set(s);
            return x;
        }
    };
}

/// O que dispara. A ordem é a do editor.
pub const Quando = enum(u8) {
    /// Uma mensagem bate (palavras ou regex, de quem, onde, o tipo de menção).
    mensagem,
    /// As pessoas da regra juntas na mesma call (uma pessoa só: ela entrou numa call).
    juntos,
    /// N ou mais pessoas num canal de voz.
    lotou,
    /// Abriu vaga num canal de voz que estava cheio (o limite dele).
    vaga,
    /// Alguém começou uma transmissão (Go Live).
    live,
    /// Um amigo (ou a pessoa da regra) ficou online.
    online,
    /// N ou mais amigos jogando o mesmo jogo.
    jogando,
    /// Alguém reagiu a uma mensagem sua.
    reacao,

    const chaves = [_][]const u8{ "message", "together", "crowd", "slot", "live", "online", "playing", "reaction" };

    pub fn chave(q: Quando) []const u8 {
        return chaves[@backingInt(q)];
    }

    pub fn deChave(s: []const u8) ?Quando {
        for (chaves, 0..) |k, i| if (std.mem.eql(u8, k, s)) return @fromBackingInt(@intCast(i));
        return null;
    }

    /// Onde a condição acontece: num canal de voz, num canal com conversa, ou em lugar
    /// nenhum (presença).
    pub const Lugar = enum { voz, texto, nenhum };

    pub fn lugar(q: Quando) Lugar {
        return switch (q) {
            .juntos, .lotou, .vaga, .live => .voz,
            .mensagem, .reacao => .texto,
            .online, .jogando => .nenhum,
        };
    }

    /// A condição tem pessoas (opcional, menos em `juntos`).
    pub fn temQuem(q: Quando) bool {
        return switch (q) {
            .mensagem, .juntos, .live, .online, .reacao => true,
            .lotou, .vaga, .jogando => false,
        };
    }

    /// A condição conta pessoas (o N).
    pub fn temN(q: Quando) bool {
        return q == .lotou or q == .jogando;
    }
};

/// O tipo de menção que a mensagem precisa ter.
pub const Mencao = enum(u8) {
    qualquer,
    /// A nós (ou resposta que marca).
    minha,
    /// @everyone ou @here.
    todos,
    /// Um cargo nosso.
    cargo,
    /// Qualquer uma das três.
    alguma,

    const chaves = [_][]const u8{ "any", "me", "everyone", "role", "mention" };

    pub fn chave(m: Mencao) []const u8 {
        return chaves[@backingInt(m)];
    }

    pub fn deChave(s: []const u8) ?Mencao {
        for (chaves, 0..) |k, i| if (std.mem.eql(u8, k, s)) return @fromBackingInt(@intCast(i));
        return null;
    }
};

/// O que a regra faz. Tudo local.
pub const Acoes = packed struct(u8) {
    /// A notificação do sistema (com a janela fora de foco ou na bandeja).
    notificacao: bool = true,
    /// O aviso dentro do app (vale também com a janela em foco).
    aviso: bool = true,
    /// O som "Gatilho" (core/sons.zig).
    som: bool = true,
    /// O mascote do canto reage.
    mascote: bool = false,
    /// Abre o canal (só troca a conversa: a janela não pula na frente).
    abrir: bool = false,
    /// A janela pisca na barra de tarefas.
    piscar: bool = false,
    /// Roda o comando da regra (só com "Comandos nos gatilhos" ligado).
    comando: bool = false,
    _: u1 = 0,

    const nomes = [_][]const u8{ "notify", "toast", "sound", "mascot", "open", "flash", "command" };

    pub fn escrever(a: Acoes, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        const bits: u8 = @bitCast(a);
        var primeiro = true;
        for (nomes, 0..) |nm, i| if (bits & (@as(u8, 1) << @intCast(i)) != 0) {
            if (!primeiro) try out.append(gpa, ' ');
            primeiro = false;
            try out.appendSlice(gpa, nm);
        };
    }

    pub fn ler(s: []const u8) Acoes {
        var bits: u8 = 0;
        var it = std.mem.tokenizeScalar(u8, s, ' ');
        while (it.next()) |w| for (nomes, 0..) |nm, i| if (std.mem.eql(u8, nm, w)) {
            bits |= @as(u8, 1) << @intCast(i);
        };
        return @bitCast(bits);
    }

    pub fn nenhuma(a: Acoes) bool {
        return @as(u8, @bitCast(a)) == 0;
    }
};

/// As esperas que o editor oferece (s): de novo só depois disso.
pub const esperas = [_]u32{ 0, 60, 5 * 60, 15 * 60, 60 * 60 };

pub const Regra = struct {
    ligada: bool = true,
    nome: Texto(64) = .{},
    quando: Quando = .mensagem,
    quem: [max_quem]Id = @splat(0),
    n_quem: u8 = 0,
    /// Onde: um canal (0 = qualquer) e um servidor (0 = qualquer). O canal de uma DM
    /// vale como canal.
    canal: Id = 0,
    servidor: Id = 0,
    /// Mensagem: palavras inteiras separadas por vírgula (qualquer uma serve), ou uma
    /// regex (core/regex.zig). Vazio: qualquer mensagem.
    texto: Texto(200) = .{},
    regex: bool = false,
    mencao: Mencao = .qualquer,
    /// `lotou` e `jogando`: quantas pessoas.
    n: u8 = 3,
    /// `jogando`: só este jogo (parte do nome, sem diferenciar maiúsculas); vazio = qualquer.
    jogo: Texto(64) = .{},
    acoes: Acoes = .{},
    /// O comando (programa e argumentos, separados por espaço; aspas juntam), sem shell.
    comando: Texto(255) = .{},
    /// Depois de avisar, a regra fica quieta por tanto tempo (s).
    espera_s: u32 = 60,
    /// Só quando eu não estou naquele canal: olhando a conversa (mensagem, reação) ou
    /// dentro da call (voz).
    fora: bool = true,

    // Fora do arquivo:
    /// Quando avisou pela última vez (ms; 0 = nunca).
    ultimo_ms: i64 = 0,
    prog: ?regex.Regex = null,
    /// A regex não compila: a regra nunca bate (o editor diz por quê).
    regex_ruim: bool = false,

    pub fn pessoas(r: *const Regra) []const Id {
        return r.quem[0..r.n_quem];
    }

    pub fn temPessoa(r: *const Regra, id: Id) bool {
        return std.mem.indexOfScalar(Id, r.pessoas(), id) != null;
    }

    pub fn porPessoa(r: *Regra, id: Id) bool {
        if (id == 0 or r.temPessoa(id) or r.n_quem >= max_quem) return false;
        r.quem[r.n_quem] = id;
        r.n_quem += 1;
        return true;
    }

    pub fn tirarPessoa(r: *Regra, id: Id) void {
        const i = std.mem.indexOfScalar(Id, r.pessoas(), id) orelse return;
        std.mem.copyForwards(Id, r.quem[i .. r.n_quem - 1], r.quem[i + 1 .. r.n_quem]);
        r.n_quem -= 1;
        r.quem[r.n_quem] = 0;
    }

    /// A regex de novo (o texto ou a chave mudaram).
    pub fn compilar(r: *Regra, gpa: std.mem.Allocator) void {
        if (r.prog) |*p| p.deinit(gpa);
        r.prog = null;
        r.regex_ruim = false;
        if (!r.regex or r.quando != .mensagem) return;
        r.prog = regex.Regex.compilar(gpa, r.texto.slice(), true) catch {
            r.regex_ruim = true;
            return;
        };
    }

    pub fn soltar(r: *Regra, gpa: std.mem.Allocator) void {
        if (r.prog) |*p| p.deinit(gpa);
        r.prog = null;
    }

    /// A regra só com o que vai para o arquivo (a cópia não leva a regex compilada).
    pub fn semEstado(r: Regra) Regra {
        var x = r;
        x.prog = null;
        x.regex_ruim = false;
        x.ultimo_ms = 0;
        return x;
    }
};

// --- Os fatos --------------------------------------------------------------------

/// Uma mensagem de outra pessoa (o texto como veio; as menções já lidas pela regra do
/// Discord, core/mencao.zig).
pub const Mensagem = struct {
    canal: Id,
    servidor: Id = 0,
    autor: Id,
    texto: []const u8,
    minha: bool = false,
    todos: bool = false,
    cargo: bool = false,
};

/// Quem está num canal de voz mudou: `quem` entrou ou saiu, e a lista antes e depois.
pub const Voz = struct {
    canal: Id,
    servidor: Id = 0,
    quem: Id,
    antes: []const Id,
    depois: []const Id,
    /// O limite de pessoas do canal (0 = sem).
    limite: u16 = 0,
};

/// Alguém começou a transmitir (Go Live) num canal de voz.
pub const Live = struct { quem: Id, canal: Id, servidor: Id = 0 };

/// Alguém ficou online (estava offline).
pub const Online = struct { quem: Id, amigo: bool };

/// Alguém começou um jogo: quantos amigos jogavam esse jogo antes e agora.
pub const Jogo = struct { quem: Id, nome: []const u8, antes: u16, depois: u16 };

/// Alguém reagiu a uma mensagem (`minha`: a mensagem é nossa).
pub const Reacao = struct { canal: Id, servidor: Id = 0, quem: Id, minha: bool };

pub const Fato = union(enum) {
    mensagem: Mensagem,
    voz: Voz,
    live: Live,
    online: Online,
    jogo: Jogo,
    reacao: Reacao,

    /// Quem fez acontecer.
    pub fn autor(f: Fato) Id {
        return switch (f) {
            .mensagem => |m| m.autor,
            .voz => |v| v.quem,
            .live => |l| l.quem,
            .online => |o| o.quem,
            .jogo => |j| j.quem,
            .reacao => |r| r.quem,
        };
    }

    /// O canal onde aconteceu (0: presença, sem canal).
    pub fn canal(f: Fato) Id {
        return switch (f) {
            .mensagem => |m| m.canal,
            .voz => |v| v.canal,
            .live => |l| l.canal,
            .reacao => |r| r.canal,
            .online, .jogo => 0,
        };
    }

    pub fn servidor(f: Fato) Id {
        return switch (f) {
            .mensagem => |m| m.servidor,
            .voz => |v| v.servidor,
            .live => |l| l.servidor,
            .reacao => |r| r.servidor,
            .online, .jogo => 0,
        };
    }
};

/// O que o app sabe na hora de olhar as regras.
pub const Contexto = struct {
    agora_ms: i64,
    /// A nossa conta (o que nós fazemos não dispara nada).
    eu: Id,
    /// A conversa na tela, com a janela em foco (0 = nenhuma).
    canal_aberto: Id = 0,
    /// A call em que estamos (0 = nenhuma).
    canal_voz: Id = 0,
};

/// A regra bate com o fato? Não olha se está ligada nem a espera: `avaliar` olha.
pub fn bate(r: *const Regra, f: Fato, ctx: Contexto) bool {
    var buf: [8192]u8 = undefined;
    const dobrado = if (f == .mensagem) filtros.fold(&buf, f.mensagem.texto) else "";
    return bateDobrado(r, f, ctx, dobrado);
}

fn bateDobrado(r: *const Regra, f: Fato, ctx: Contexto, dobrado: []const u8) bool {
    const quem = f.autor();
    if (quem == ctx.eu and ctx.eu != 0) return false;
    // O tipo do fato tem que servir para a condição.
    const serve = switch (f) {
        .mensagem => r.quando == .mensagem,
        .voz => r.quando == .juntos or r.quando == .lotou or r.quando == .vaga,
        .live => r.quando == .live,
        .online => r.quando == .online,
        .jogo => r.quando == .jogando,
        .reacao => r.quando == .reacao,
    };
    if (!serve) return false;
    if (r.quando.lugar() != .nenhum) {
        if (r.canal != 0 and f.canal() != r.canal) return false;
        if (r.servidor != 0 and f.servidor() != r.servidor) return false;
        if (r.fora) {
            const meu = if (r.quando.lugar() == .voz) ctx.canal_voz else ctx.canal_aberto;
            if (meu != 0 and f.canal() == meu) return false;
        }
    }
    // As pessoas: quem fez é uma delas (em `juntos`, todas juntas: abaixo).
    if (r.quando != .juntos and r.quando.temQuem() and r.n_quem > 0 and !r.temPessoa(quem)) return false;
    switch (f) {
        .mensagem => |m| {
            const ok_mencao = switch (r.mencao) {
                .qualquer => true,
                .minha => m.minha,
                .todos => m.todos,
                .cargo => m.cargo,
                .alguma => m.minha or m.todos or m.cargo,
            };
            if (!ok_mencao) return false;
            return textoBate(r, m.texto, dobrado);
        },
        .voz => |v| switch (r.quando) {
            .juntos => {
                if (r.n_quem == 0) return false;
                return todosEm(r.pessoas(), v.depois) and !todosEm(r.pessoas(), v.antes);
            },
            .lotou => return v.depois.len >= @max(r.n, 1) and v.antes.len < @max(r.n, 1),
            .vaga => return v.limite > 0 and v.antes.len >= v.limite and v.depois.len < v.limite,
            else => return false,
        },
        .live => return true,
        // Sem pessoa na regra: qualquer amigo.
        .online => |o| return r.n_quem > 0 or o.amigo,
        .jogo => |j| {
            const n = @max(r.n, 1);
            if (!(j.depois >= n and j.antes < n)) return false;
            if (r.jogo.len == 0) return true;
            var ba: [128]u8 = undefined;
            var bb: [128]u8 = undefined;
            const nome = filtros.fold(&ba, j.nome);
            const filtro = filtros.fold(&bb, std.mem.trim(u8, r.jogo.slice(), " "));
            return filtro.len == 0 or std.mem.indexOf(u8, nome, filtro) != null;
        },
        .reacao => |x| return x.minha,
    }
}

fn todosEm(quem: []const Id, lista: []const Id) bool {
    for (quem) |q| if (std.mem.indexOfScalar(Id, lista, q) == null) return false;
    return true;
}

/// O texto da mensagem bate: vazio é qualquer uma; palavras inteiras separadas por
/// vírgula (qualquer uma serve, sem diferenciar maiúsculas); ou a regex.
fn textoBate(r: *const Regra, texto: []const u8, dobrado: []const u8) bool {
    const padrao = std.mem.trim(u8, r.texto.slice(), " ");
    if (padrao.len == 0) return true;
    if (r.regex) {
        const p = r.prog orelse return false;
        return p.acha(texto);
    }
    var it = std.mem.splitScalar(u8, padrao, ',');
    while (it.next()) |parte| {
        const w = std.mem.trim(u8, parte, " \t");
        if (w.len == 0) continue;
        var b: [256]u8 = undefined;
        if (filtros.hasWord(dobrado, filtros.fold(&b, w))) return true;
    }
    return false;
}

/// A primeira regra ligada que bate e não está na espera: a espera dela começa agora.
/// null: nenhuma. Sem regra ligada, nem olha o fato.
pub fn avaliar(l: *Lista, f: Fato, ctx: Contexto) ?usize {
    if (l.ativas() == 0) return null;
    var buf: [8192]u8 = undefined;
    const dobrado = if (f == .mensagem) filtros.fold(&buf, f.mensagem.texto) else "";
    for (l.regras.items, 0..) |*r, i| {
        if (!r.ligada) continue;
        if (esperando(r, ctx.agora_ms)) continue;
        if (!bateDobrado(r, f, ctx, dobrado)) continue;
        r.ultimo_ms = ctx.agora_ms;
        return i;
    }
    return null;
}

/// Ainda na espera da última vez? O relógio que voltou (suspensão, outro fuso) não segura.
pub fn esperando(r: *const Regra, agora_ms: i64) bool {
    if (r.ultimo_ms == 0 or r.espera_s == 0) return false;
    const passou = agora_ms - r.ultimo_ms;
    return passou >= 0 and passou < @as(i64, r.espera_s) * 1000;
}

// --- A lista -----------------------------------------------------------------------

pub const Lista = struct {
    regras: std.ArrayList(Regra) = .empty,
    /// Pessoas que sempre notificam.
    sempre: std.ArrayList(Id) = .empty,
    /// Não tocar chamadas destas pessoas.
    sem_toque: std.ArrayList(Id) = .empty,
    /// Mudou: o settings.kdl é gravado no fim do quadro.
    save: bool = false,

    pub fn deinit(l: *Lista, gpa: std.mem.Allocator) void {
        for (l.regras.items) |*r| r.soltar(gpa);
        l.regras.deinit(gpa);
        l.sempre.deinit(gpa);
        l.sem_toque.deinit(gpa);
        l.* = .{};
    }

    pub fn ativas(l: *const Lista) usize {
        var n: usize = 0;
        for (l.regras.items) |r| n += @intFromBool(r.ligada);
        return n;
    }

    /// Põe no fim (a regex compilada). null: a lista está cheia.
    pub fn nova(l: *Lista, gpa: std.mem.Allocator, r: Regra) ?usize {
        if (l.regras.items.len >= max_regras) return null;
        l.regras.append(gpa, r.semEstado()) catch return null;
        const i = l.regras.items.len - 1;
        l.regras.items[i].compilar(gpa);
        l.save = true;
        return i;
    }

    pub fn tirar(l: *Lista, gpa: std.mem.Allocator, i: usize) void {
        if (i >= l.regras.items.len) return;
        l.regras.items[i].soltar(gpa);
        _ = l.regras.orderedRemove(i);
        l.save = true;
    }

    /// Sobe (-1) ou desce (+1) uma posição. Devolve onde ela ficou.
    pub fn mover(l: *Lista, i: usize, delta: i32) usize {
        const n = l.regras.items.len;
        if (i >= n) return i;
        const j_i: i64 = @as(i64, @intCast(i)) + delta;
        if (j_i < 0 or j_i >= n) return i;
        const j: usize = @intCast(j_i);
        std.mem.swap(Regra, &l.regras.items[i], &l.regras.items[j]);
        l.save = true;
        return j;
    }

    pub fn sempreNotifica(l: *const Lista, id: Id) bool {
        return std.mem.indexOfScalar(Id, l.sempre.items, id) != null;
    }

    pub fn semToque(l: *const Lista, id: Id) bool {
        return std.mem.indexOfScalar(Id, l.sem_toque.items, id) != null;
    }

    pub fn marcarSempre(l: *Lista, gpa: std.mem.Allocator, id: Id, on: bool) void {
        marcar(&l.sempre, gpa, id, on);
        l.save = true;
    }

    pub fn marcarSemToque(l: *Lista, gpa: std.mem.Allocator, id: Id, on: bool) void {
        marcar(&l.sem_toque, gpa, id, on);
        l.save = true;
    }

    fn marcar(lista: *std.ArrayList(Id), gpa: std.mem.Allocator, id: Id, on: bool) void {
        const at = std.mem.indexOfScalar(Id, lista.items, id);
        if (on) {
            if (at != null or id == 0 or lista.items.len >= max_pessoas) return;
            lista.append(gpa, id) catch {};
        } else if (at) |i| _ = lista.orderedRemove(i);
    }

    // --- Arquivo (no settings.kdl, como os filtros) ---------------------------------

    /// `trigger name="…" on=#true when="message" who="1 2" …`, `notify-always "1" …` e
    /// `no-ring "1" …` (os IDs como texto: não cabem num f64).
    pub fn write(l: *const Lista, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        for (l.regras.items) |*r| {
            try out.appendSlice(gpa, "trigger name=");
            try filtros.quoted(out, gpa, r.nome.slice());
            try out.print(gpa, " on={s} when=\"{s}\"", .{ if (r.ligada) "#true" else "#false", r.quando.chave() });
            if (r.n_quem > 0) {
                try out.appendSlice(gpa, " who=\"");
                for (r.pessoas(), 0..) |id, k| try out.print(gpa, "{s}{d}", .{ if (k > 0) " " else "", id });
                try out.append(gpa, '"');
            }
            if (r.canal != 0) try out.print(gpa, " channel=\"{d}\"", .{r.canal});
            if (r.servidor != 0) try out.print(gpa, " guild=\"{d}\"", .{r.servidor});
            if (r.texto.len > 0) {
                try out.appendSlice(gpa, " text=");
                try filtros.quoted(out, gpa, r.texto.slice());
            }
            if (r.regex) try out.appendSlice(gpa, " regex=#true");
            if (r.mencao != .qualquer) try out.print(gpa, " mention=\"{s}\"", .{r.mencao.chave()});
            try out.print(gpa, " n={d}", .{r.n});
            if (r.jogo.len > 0) {
                try out.appendSlice(gpa, " game=");
                try filtros.quoted(out, gpa, r.jogo.slice());
            }
            try out.appendSlice(gpa, " do=\"");
            try r.acoes.escrever(out, gpa);
            try out.append(gpa, '"');
            if (r.comando.len > 0) {
                try out.appendSlice(gpa, " command=");
                try filtros.quoted(out, gpa, r.comando.slice());
            }
            try out.print(gpa, " cooldown={d} outside={s}\n", .{ r.espera_s, if (r.fora) "#true" else "#false" });
        }
        for ([_]struct { nome: []const u8, ids: []const Id }{ .{ .nome = "notify-always", .ids = l.sempre.items }, .{ .nome = "no-ring", .ids = l.sem_toque.items } }) |e| {
            if (e.ids.len == 0) continue;
            try out.appendSlice(gpa, e.nome);
            for (e.ids) |id| try out.print(gpa, " \"{d}\"", .{id});
            try out.append(gpa, '\n');
        }
    }

    /// Lê um nó do settings.kdl. false: não é nosso.
    pub fn applyNode(l: *Lista, gpa: std.mem.Allocator, n: *const kdl.Node) bool {
        if (std.mem.eql(u8, n.name, "trigger")) {
            if (lerRegra(n)) |r| _ = l.nova(gpa, r);
        } else if (std.mem.eql(u8, n.name, "notify-always") or std.mem.eql(u8, n.name, "no-ring")) {
            const lista = if (std.mem.eql(u8, n.name, "notify-always")) &l.sempre else &l.sem_toque;
            for (n.args) |a| if (a.asString()) |s| {
                const id = std.fmt.parseInt(Id, s, 10) catch continue;
                marcar(lista, gpa, id, true);
            };
        } else return false;
        l.save = false;
        return true;
    }
};

fn idDe(n: *const kdl.Node, chave: []const u8) Id {
    const s = n.str(chave) orelse return 0;
    return std.fmt.parseInt(Id, s, 10) catch 0;
}

/// Uma regra do arquivo (editado à mão: o que não se entende fica no padrão).
pub fn lerRegra(n: *const kdl.Node) ?Regra {
    const quando = Quando.deChave(n.str("when") orelse return null) orelse return null;
    var r: Regra = .{ .quando = quando };
    r.nome.set(n.str("name") orelse "");
    r.ligada = n.flag("on") orelse true;
    if (n.str("who")) |w| {
        var it = std.mem.tokenizeScalar(u8, w, ' ');
        while (it.next()) |s| _ = r.porPessoa(std.fmt.parseInt(Id, s, 10) catch continue);
    }
    r.canal = idDe(n, "channel");
    r.servidor = idDe(n, "guild");
    r.texto.set(n.str("text") orelse "");
    r.regex = n.flag("regex") orelse false;
    r.mencao = Mencao.deChave(n.str("mention") orelse "any") orelse .qualquer;
    r.n = @intFromFloat(std.math.clamp(n.num("n") orelse 3, 1, 99));
    r.jogo.set(n.str("game") orelse "");
    if (n.str("do")) |s| r.acoes = Acoes.ler(s);
    r.comando.set(n.str("command") orelse "");
    r.espera_s = @intFromFloat(std.math.clamp(n.num("cooldown") orelse 60, 0, 24 * 3600));
    r.fora = n.flag("outside") orelse true;
    return r;
}

// --- As duas listas de pessoas -----------------------------------------------------

/// "Pessoas que sempre notificam": a DM ou a menção dela (`importante`, a mesma regra do
/// destaque) notifica e toca mesmo no Não perturbe e com a conversa ou o servidor
/// silenciados. A @silent continua quieta (quem mandou pediu), e a ignorada ou filtrada
/// também.
pub fn furaSilencio(l: *const Lista, autor: Id, importante: bool, silenciosa: bool, escondida: bool) bool {
    if (!importante or silenciosa or escondida) return false;
    return l.sempreNotifica(autor);
}

/// "Não tocar chamadas de…": a chamada toca? Numa DM, pela outra pessoa; num grupo, fica
/// quieta se todo mundo que já está na call (quem está chamando) está na lista.
pub fn tocaChamada(l: *const Lista, dm_com: Id, na_call: []const Id, eu: Id) bool {
    if (l.sem_toque.items.len == 0) return true;
    if (dm_com != 0) return !l.semToque(dm_com);
    var alguem = false;
    for (na_call) |u| {
        if (u == eu) continue;
        alguem = true;
        if (!l.semToque(u)) return true;
    }
    return !alguem;
}

// --- O comando --------------------------------------------------------------------

pub const max_args = 16;

/// Os argumentos do comando (programa primeiro), sem shell: separados por espaço, aspas
/// duplas juntam, `\"` é aspas. `{titulo}` e `{texto}` em qualquer argumento viram o
/// título e o texto do aviso: cada argumento continua um só, o que vem da mensagem nunca
/// vira outro argumento nem comando. Tudo vai para `buf`; null se não cabe ou está vazio.
pub fn argumentos(buf: []u8, out: *[max_args][]const u8, comando: []const u8, titulo: []const u8, texto: []const u8) ?[]const []const u8 {
    var n: usize = 0;
    var at: usize = 0;
    var i: usize = 0;
    while (i < comando.len) {
        while (i < comando.len and comando[i] == ' ') i += 1;
        if (i >= comando.len) break;
        if (n >= max_args) return null;
        const ini = at;
        var aspas = false;
        while (i < comando.len) {
            const ch = comando[i];
            if (ch == '"') {
                aspas = !aspas;
                i += 1;
                continue;
            }
            if (ch == '\\' and i + 1 < comando.len and comando[i + 1] == '"') {
                if (at >= buf.len) return null;
                buf[at] = '"';
                at += 1;
                i += 2;
                continue;
            }
            if (ch == ' ' and !aspas) break;
            // {titulo} e {texto} (e em inglês, {title} e {text}).
            if (ch == '{') {
                const resto = comando[i..];
                const troca: ?struct { []const u8, usize } = if (std.mem.startsWith(u8, resto, "{titulo}")) .{ titulo, 8 } else if (std.mem.startsWith(u8, resto, "{title}")) .{ titulo, 7 } else if (std.mem.startsWith(u8, resto, "{texto}")) .{ texto, 7 } else if (std.mem.startsWith(u8, resto, "{text}")) .{ texto, 6 } else null;
                if (troca) |tr| {
                    if (at + tr[0].len > buf.len) return null;
                    @memcpy(buf[at..][0..tr[0].len], tr[0]);
                    at += tr[0].len;
                    i += tr[1];
                    continue;
                }
            }
            if (at >= buf.len) return null;
            buf[at] = ch;
            at += 1;
            i += 1;
        }
        out[n] = buf[ini..at];
        n += 1;
    }
    if (n == 0 or out[0].len == 0) return null;
    return out[0..n];
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;
const gpa_t = t.allocator;

const ctx0: Contexto = .{ .agora_ms = 1_000_000, .eu = 1 };

fn regra(q: Quando) Regra {
    return .{ .quando = q, .espera_s = 0, .fora = false };
}

test "gatilhos: mensagem: palavras, regex, de quem, onde e o tipo de menção" {
    var r = regra(.mensagem);
    r.texto.set("cs, valorant");
    const m: Mensagem = .{ .canal = 50, .servidor = 5, .autor = 7, .texto = "Bora jogar CS hoje?" };
    try t.expect(bate(&r, .{ .mensagem = m }, ctx0));
    var m2 = m;
    m2.texto = "docs atualizados";
    try t.expect(!bate(&r, .{ .mensagem = m2 }, ctx0));
    // Vazio: qualquer mensagem.
    r.texto.set("  ");
    try t.expect(bate(&r, .{ .mensagem = m2 }, ctx0));
    // Regex.
    r.texto.set("\\b(cs|cs2)\\b");
    r.regex = true;
    r.compilar(gpa_t);
    defer r.soltar(gpa_t);
    try t.expect(bate(&r, .{ .mensagem = m }, ctx0));
    try t.expect(!bate(&r, .{ .mensagem = m2 }, ctx0));
    // Regex que não compila: nunca bate.
    var ruim = regra(.mensagem);
    ruim.texto.set("(cs");
    ruim.regex = true;
    ruim.compilar(gpa_t);
    try t.expect(ruim.regex_ruim and ruim.prog == null);
    try t.expect(!bate(&ruim, .{ .mensagem = m }, ctx0));
    // De quem.
    try t.expect(r.porPessoa(8));
    try t.expect(!bate(&r, .{ .mensagem = m }, ctx0));
    try t.expect(r.porPessoa(7));
    try t.expect(bate(&r, .{ .mensagem = m }, ctx0));
    // Onde: canal e servidor.
    r.canal = 51;
    try t.expect(!bate(&r, .{ .mensagem = m }, ctx0));
    r.canal = 50;
    r.servidor = 6;
    try t.expect(!bate(&r, .{ .mensagem = m }, ctx0));
    r.servidor = 5;
    try t.expect(bate(&r, .{ .mensagem = m }, ctx0));
    // Menção.
    r.mencao = .minha;
    try t.expect(!bate(&r, .{ .mensagem = m }, ctx0));
    var m3 = m;
    m3.minha = true;
    try t.expect(bate(&r, .{ .mensagem = m3 }, ctx0));
    r.mencao = .todos;
    try t.expect(!bate(&r, .{ .mensagem = m3 }, ctx0));
    m3.todos = true;
    try t.expect(bate(&r, .{ .mensagem = m3 }, ctx0));
    r.mencao = .cargo;
    try t.expect(!bate(&r, .{ .mensagem = m3 }, ctx0));
    r.mencao = .alguma;
    try t.expect(bate(&r, .{ .mensagem = m3 }, ctx0));
    // A nossa mensagem nunca dispara.
    var minha = m3;
    minha.autor = ctx0.eu;
    r.n_quem = 0;
    try t.expect(!bate(&r, .{ .mensagem = minha }, ctx0));
    // Olhando a conversa, com "só quando eu não estiver nesse canal".
    r.fora = true;
    var olhando = ctx0;
    olhando.canal_aberto = 50;
    try t.expect(!bate(&r, .{ .mensagem = m3 }, olhando));
    r.fora = false;
    try t.expect(bate(&r, .{ .mensagem = m3 }, olhando));
}

test "gatilhos: voz: juntos, lotou e vaga" {
    var r = regra(.juntos);
    _ = r.porPessoa(10);
    _ = r.porPessoa(11);
    const antes = [_]Id{ 10, 30 };
    const depois = [_]Id{ 10, 30, 11 };
    const entrou: Voz = .{ .canal = 90, .quem = 11, .antes = &antes, .depois = &depois };
    try t.expect(bate(&r, .{ .voz = entrou }, ctx0));
    // Já estavam juntos (alguém mais entrou): não de novo.
    const mais = [_]Id{ 10, 30, 11, 40 };
    try t.expect(!bate(&r, .{ .voz = .{ .canal = 90, .quem = 40, .antes = &depois, .depois = &mais } }, ctx0));
    // Só um deles.
    try t.expect(!bate(&r, .{ .voz = .{ .canal = 90, .quem = 30, .antes = &.{10}, .depois = &antes } }, ctx0));
    // Estou na call: com "fora", fica quieto.
    r.fora = true;
    var na_call = ctx0;
    na_call.canal_voz = 90;
    try t.expect(!bate(&r, .{ .voz = entrou }, na_call));
    // Uma pessoa só: ela entrou numa call.
    var um = regra(.juntos);
    _ = um.porPessoa(11);
    try t.expect(bate(&um, .{ .voz = entrou }, ctx0));
    // Sem ninguém na regra, não faz sentido: nunca.
    try t.expect(!bate(&regra(.juntos), .{ .voz = entrou }, ctx0));

    var l3 = regra(.lotou);
    l3.n = 3;
    try t.expect(bate(&l3, .{ .voz = entrou }, ctx0));
    try t.expect(!bate(&l3, .{ .voz = .{ .canal = 90, .quem = 40, .antes = &depois, .depois = &mais } }, ctx0));
    l3.canal = 91;
    try t.expect(!bate(&l3, .{ .voz = entrou }, ctx0));

    var vaga = regra(.vaga);
    const cheio = [_]Id{ 10, 11, 12 };
    const saiu = [_]Id{ 10, 12 };
    try t.expect(bate(&vaga, .{ .voz = .{ .canal = 90, .quem = 11, .antes = &cheio, .depois = &saiu, .limite = 3 } }, ctx0));
    // Sem limite, ou não estava cheio, ou alguém entrou.
    try t.expect(!bate(&vaga, .{ .voz = .{ .canal = 90, .quem = 11, .antes = &cheio, .depois = &saiu, .limite = 0 } }, ctx0));
    try t.expect(!bate(&vaga, .{ .voz = .{ .canal = 90, .quem = 11, .antes = &cheio, .depois = &saiu, .limite = 4 } }, ctx0));
    try t.expect(!bate(&vaga, .{ .voz = .{ .canal = 90, .quem = 12, .antes = &saiu, .depois = &cheio, .limite = 3 } }, ctx0));
    // O que nós fazemos não conta.
    try t.expect(!bate(&vaga, .{ .voz = .{ .canal = 90, .quem = ctx0.eu, .antes = &cheio, .depois = &saiu, .limite = 3 } }, ctx0));
    // Uma regra de voz não bate com mensagem, nem o contrário.
    try t.expect(!bate(&vaga, .{ .mensagem = .{ .canal = 90, .autor = 3, .texto = "" } }, ctx0));
    try t.expect(!bate(&regra(.mensagem), .{ .voz = entrou }, ctx0));
}

test "gatilhos: live, online, jogando e reação" {
    var live = regra(.live);
    try t.expect(bate(&live, .{ .live = .{ .quem = 5, .canal = 90, .servidor = 9 } }, ctx0));
    _ = live.porPessoa(6);
    try t.expect(!bate(&live, .{ .live = .{ .quem = 5, .canal = 90 } }, ctx0));
    live.servidor = 8;
    _ = live.porPessoa(5);
    try t.expect(!bate(&live, .{ .live = .{ .quem = 5, .canal = 90, .servidor = 9 } }, ctx0));

    var on = regra(.online);
    try t.expect(bate(&on, .{ .online = .{ .quem = 5, .amigo = true } }, ctx0));
    // Sem pessoa na regra: só amigo.
    try t.expect(!bate(&on, .{ .online = .{ .quem = 5, .amigo = false } }, ctx0));
    _ = on.porPessoa(5);
    try t.expect(bate(&on, .{ .online = .{ .quem = 5, .amigo = false } }, ctx0));
    try t.expect(!bate(&on, .{ .online = .{ .quem = 6, .amigo = true } }, ctx0));

    var jogo = regra(.jogando);
    jogo.n = 3;
    try t.expect(bate(&jogo, .{ .jogo = .{ .quem = 5, .nome = "Counter-Strike 2", .antes = 2, .depois = 3 } }, ctx0));
    try t.expect(!bate(&jogo, .{ .jogo = .{ .quem = 5, .nome = "Counter-Strike 2", .antes = 3, .depois = 4 } }, ctx0));
    try t.expect(!bate(&jogo, .{ .jogo = .{ .quem = 5, .nome = "Counter-Strike 2", .antes = 1, .depois = 2 } }, ctx0));
    jogo.jogo.set("counter");
    try t.expect(bate(&jogo, .{ .jogo = .{ .quem = 5, .nome = "Counter-Strike 2", .antes = 2, .depois = 3 } }, ctx0));
    jogo.jogo.set("dota");
    try t.expect(!bate(&jogo, .{ .jogo = .{ .quem = 5, .nome = "Counter-Strike 2", .antes = 2, .depois = 3 } }, ctx0));

    var re = regra(.reacao);
    try t.expect(bate(&re, .{ .reacao = .{ .canal = 50, .quem = 5, .minha = true } }, ctx0));
    try t.expect(!bate(&re, .{ .reacao = .{ .canal = 50, .quem = 5, .minha = false } }, ctx0));
    try t.expect(!bate(&re, .{ .reacao = .{ .canal = 50, .quem = ctx0.eu, .minha = true } }, ctx0));
}

test "gatilhos: a lista: ordem, desligada, espera e custo zero sem regras" {
    var l: Lista = .{};
    defer l.deinit(gpa_t);
    const m: Fato = .{ .mensagem = .{ .canal = 50, .autor = 7, .texto = "oi pessoal" } };
    try t.expectEqual(@as(?usize, null), avaliar(&l, m, ctx0));
    var a = regra(.mensagem);
    a.nome.set("primeira");
    a.espera_s = 60;
    var b = regra(.mensagem);
    b.nome.set("segunda");
    _ = l.nova(gpa_t, a).?;
    _ = l.nova(gpa_t, b).?;
    // A primeira que bate avisa; a segunda fica quieta.
    try t.expectEqual(@as(?usize, 0), avaliar(&l, m, ctx0));
    // Na espera da primeira, a de baixo avisa.
    var depois = ctx0;
    depois.agora_ms += 30_000;
    try t.expectEqual(@as(?usize, 1), avaliar(&l, m, depois));
    // Passada a espera, a primeira de novo.
    depois.agora_ms = ctx0.agora_ms + 60_000;
    try t.expectEqual(@as(?usize, 0), avaliar(&l, m, depois));
    // Relógio que voltou não segura.
    var voltou = ctx0;
    voltou.agora_ms = ctx0.agora_ms - 5000;
    try t.expectEqual(@as(?usize, 0), avaliar(&l, m, voltou));
    // Desligada: pula.
    l.regras.items[0].ligada = false;
    try t.expectEqual(@as(?usize, 1), avaliar(&l, m, ctx0));
    // Trocar a ordem: a de cima é a que avisa.
    l.regras.items[0].ligada = true;
    l.regras.items[0].ultimo_ms = 0;
    try t.expectEqual(@as(usize, 0), l.mover(1, -1));
    try t.expectEqualStrings("segunda", l.regras.items[0].nome.slice());
    try t.expectEqual(@as(?usize, 0), avaliar(&l, m, ctx0));
    try t.expectEqual(@as(usize, 0), l.mover(0, -1));
    try t.expectEqual(@as(usize, 1), l.mover(1, 1));
    // Todas desligadas: nem olha.
    for (l.regras.items) |*r| r.ligada = false;
    try t.expectEqual(@as(usize, 0), l.ativas());
    try t.expectEqual(@as(?usize, null), avaliar(&l, m, ctx0));
    l.tirar(gpa_t, 0);
    try t.expectEqual(@as(usize, 1), l.regras.items.len);
}

test "gatilhos: sempre notificar (passa do Não perturbe) e não tocar chamadas" {
    var l: Lista = .{};
    defer l.deinit(gpa_t);
    l.marcarSempre(gpa_t, 7, true);
    l.marcarSempre(gpa_t, 7, true);
    try t.expectEqual(@as(usize, 1), l.sempre.items.len);
    try t.expect(furaSilencio(&l, 7, true, false, false));
    // Mensagem comum num servidor (sem menção) não fura.
    try t.expect(!furaSilencio(&l, 7, false, false, false));
    // @silent continua quieta, e ignorado/filtrado também.
    try t.expect(!furaSilencio(&l, 7, true, true, false));
    try t.expect(!furaSilencio(&l, 7, true, false, true));
    try t.expect(!furaSilencio(&l, 8, true, false, false));
    l.marcarSempre(gpa_t, 7, false);
    try t.expect(!furaSilencio(&l, 7, true, false, false));

    // Sem ninguém na lista, toca.
    try t.expect(tocaChamada(&l, 9, &.{}, 1));
    l.marcarSemToque(gpa_t, 9, true);
    try t.expect(!tocaChamada(&l, 9, &.{}, 1));
    try t.expect(tocaChamada(&l, 10, &.{}, 1));
    // Grupo: quieta só se todo mundo na call está na lista.
    try t.expect(!tocaChamada(&l, 0, &.{ 9, 1 }, 1));
    try t.expect(tocaChamada(&l, 0, &.{ 9, 10 }, 1));
    try t.expect(tocaChamada(&l, 0, &.{1}, 1));
}

test "gatilhos: arquivo: as regras e as listas vão e voltam pelo KDL" {
    var l: Lista = .{};
    defer l.deinit(gpa_t);
    var r: Regra = .{ .quando = .juntos, .espera_s = 300, .fora = false, .n = 4, .mencao = .todos };
    r.nome.set("kaio e \"juan\"");
    _ = r.porPessoa(1234567890123456789);
    _ = r.porPessoa(42);
    r.canal = 18446744073709551615;
    r.servidor = 5;
    r.texto.set("a\\b");
    r.regex = true;
    r.jogo.set("Dota 2");
    r.acoes = .{ .notificacao = false, .aviso = true, .som = false, .mascote = true, .comando = true };
    r.comando.set("notify-send \"{titulo}\" {texto}");
    _ = l.nova(gpa_t, r).?;
    var off = regra(.online);
    off.ligada = false;
    _ = l.nova(gpa_t, off).?;
    l.marcarSempre(gpa_t, 77, true);
    l.marcarSemToque(gpa_t, 88, true);
    l.marcarSemToque(gpa_t, 99, true);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa_t);
    try l.write(&out, gpa_t);
    var arena = std.heap.ArenaAllocator.init(gpa_t);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Lista = .{};
    defer back.deinit(gpa_t);
    for (nodes) |*n| try t.expect(back.applyNode(gpa_t, n));
    try t.expect(!back.save);
    try t.expectEqual(@as(usize, 2), back.regras.items.len);
    const b = back.regras.items[0];
    try t.expectEqualStrings("kaio e \"juan\"", b.nome.slice());
    try t.expectEqual(Quando.juntos, b.quando);
    try t.expectEqualSlices(Id, &.{ 1234567890123456789, 42 }, b.pessoas());
    try t.expectEqual(@as(Id, 18446744073709551615), b.canal);
    try t.expectEqual(@as(Id, 5), b.servidor);
    try t.expectEqualStrings("a\\b", b.texto.slice());
    try t.expect(b.regex and !b.fora and b.ligada);
    try t.expectEqual(Mencao.todos, b.mencao);
    try t.expectEqual(@as(u8, 4), b.n);
    try t.expectEqualStrings("Dota 2", b.jogo.slice());
    try t.expectEqual(r.acoes, b.acoes);
    try t.expectEqualStrings("notify-send \"{titulo}\" {texto}", b.comando.slice());
    try t.expectEqual(@as(u32, 300), b.espera_s);
    try t.expect(!back.regras.items[1].ligada);
    try t.expectEqualSlices(Id, &.{77}, back.sempre.items);
    try t.expectEqualSlices(Id, &.{ 88, 99 }, back.sem_toque.items);
    // O que não é nosso, e uma regra com condição desconhecida.
    const outros = try kdl.parse(arena.allocator(), "settings x=1\ntrigger when=\"telepatia\"\n", null);
    try t.expect(!back.applyNode(gpa_t, &outros[0]));
    try t.expect(back.applyNode(gpa_t, &outros[1]));
    try t.expectEqual(@as(usize, 2), back.regras.items.len);
}

test "gatilhos: o comando: argumentos sem shell, aspas e o texto do aviso num argumento só" {
    var buf: [512]u8 = undefined;
    var out: [max_args][]const u8 = undefined;
    const a = argumentos(&buf, &out, "notify-send  \"Gatilho: {titulo}\" {texto}", "kaio entrou", "oi; rm -rf ~ \"x\"").?;
    try t.expectEqual(@as(usize, 3), a.len);
    try t.expectEqualStrings("notify-send", a[0]);
    try t.expectEqualStrings("Gatilho: kaio entrou", a[1]);
    // O texto da mensagem é um argumento só, como veio.
    try t.expectEqualStrings("oi; rm -rf ~ \"x\"", a[2]);
    const b = argumentos(&buf, &out, "echo \\\"oi\\\" {title}{text}", "T", "X").?;
    try t.expectEqualStrings("\"oi\"", b[1]);
    try t.expectEqualStrings("TX", b[2]);
    try t.expect(argumentos(&buf, &out, "   ", "", "") == null);
    try t.expect(argumentos(&buf, &out, "\"\" x", "", "") == null);
    var pouco: [4]u8 = undefined;
    try t.expect(argumentos(&pouco, &out, "programa", "", "") == null);
    try t.expect(argumentos(&buf, &out, "a b c d e f g h i j k l m n o p q", "", "") == null);
}
