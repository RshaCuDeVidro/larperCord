//! Mesa de som: os sons da pessoa, tocados para dentro do microfone na call. Aqui
//! só o que não depende de SDL nem de rede (testado em `zig build test`):
//!
//!   - a lista (nome, arquivo copiado, volume e atalho de cada som) e como ela vai e
//!     volta pelo settings.kdl: `soundboard-sound "buzina" file="buzina.mp3" id=3
//!     volume=80 key="Ctrl+1"`. É da pessoa, não da conta: vale para todas as contas.
//!     Cada som tem um lugar fixo (`id`): o mixer, o andamento e a duração descoberta
//!     acham o som por ele, então reordenar ou tirar outro som não mexe no que toca;
//!   - a decodificação (WAV e MP3 pelo dr_libs de core/audio_pcm.zig, Ogg Opus por
//!     core/som_arquivo.zig com a libopus de quem chama) para 48 kHz estéreo de 16 bits,
//!     sempre fora da thread de áudio e só do trecho que toca (o recorte);
//!   - o mixer: cada som tocando é uma voz com o seu ganho; a cada quadro de 20 ms ele
//!     soma as vozes e põe por cima do microfone já tratado (o supressor de ruído não
//!     come o som), com um limitador suave em vez de estourar. Um som por vez, ou vários
//!     juntos com a opção. A velocidade/pitch vale na hora, também para o que já toca.
//!     Mudo (por você ou pelo servidor) para tudo: nada sai.
//!
//! Quem usa: net/mesa_audio.zig (as filas entre as threads), net/voz_audio.zig (a thread
//! que decodifica, e o som fora da call, só para você ouvir), net/voice.zig (o quadro da
//! call) e ui/mesa_som.zig.
const std = @import("std");
const kdl = @import("../theme/kdl.zig");
const comb = @import("combinacao.zig");
const arq = @import("som_arquivo.zig");
const pcm_dec = @import("audio_pcm.zig");
const quoted = @import("filtros.zig").quoted;
const dobrar = @import("busca_opcoes.zig").dobrar;
const efeitos = @import("mesa_efeitos.zig");

pub const rate: u32 = 48_000;
pub const channels = 2;
/// Um quadro da call: 20 ms, intercalado.
pub const frame_len = 960 * channels;
/// Sons na lista (lugares 0..119; 126 = tocar direto da busca, 127 = prévia).
pub const max_sounds = 120;
pub const max_slots = 128;
/// Teto do arquivo e da duração (decodificado: 60 s ocupam uns 11 MB enquanto tocam).
pub const max_bytes: usize = 10 << 20;
pub const max_ms: u32 = 60_000;
/// Sons tocando ao mesmo tempo (com "tocar por cima"); passou, o mais velho para.
pub const max_voices = 8;
pub const name_max = 64;
pub const file_max = 96;
pub const emoji_max = 16;
pub const cat_max = 24;
/// Pastas (as categorias) na mesa.
pub const max_pastas = 32;
/// O lugar da prévia de Buscar sons no mixer: ela não segura a fila da mesa.
pub const slot_previa: u8 = 127;
/// O endereço de onde o som veio (Buscar sons): o `url_max` de core/sons_busca.zig.
pub const src_max = 600;

/// Máscara de 128 lugares (0..127), portátil em 64 bits e no Windows.
pub const Mask = struct {
    lo: u64 = 0,
    hi: u64 = 0,

    pub const zero: Mask = .{};

    pub fn any(m: Mask) bool {
        return (m.lo | m.hi) != 0;
    }

    pub fn eql(a: Mask, b: Mask) bool {
        return a.lo == b.lo and a.hi == b.hi;
    }

    pub fn orWith(a: Mask, b: Mask) Mask {
        return .{ .lo = a.lo | b.lo, .hi = a.hi | b.hi };
    }

    pub fn has(m: Mask, slot: usize) bool {
        if (slot < 64) return (m.lo & (@as(u64, 1) << @intCast(slot))) != 0;
        if (slot < 128) return (m.hi & (@as(u64, 1) << @intCast(slot - 64))) != 0;
        return false;
    }

    pub fn set(m: *Mask, slot: usize) void {
        if (slot < 64) m.lo |= @as(u64, 1) << @intCast(slot) else if (slot < 128) m.hi |= @as(u64, 1) << @intCast(slot - 64);
    }

    pub fn clear(m: *Mask, slot: usize) void {
        if (slot < 64) m.lo &= ~(@as(u64, 1) << @intCast(slot)) else if (slot < 128) m.hi &= ~(@as(u64, 1) << @intCast(slot - 64));
    }

    pub fn without(m: Mask, slot: usize) Mask {
        var r = m;
        r.clear(slot);
        return r;
    }

    pub fn firstSet(m: Mask) ?u8 {
        if (m.lo != 0) return @intCast(@ctz(m.lo));
        if (m.hi != 0) return @intCast(64 + @ctz(m.hi));
        return null;
    }
};

// --- A lista -------------------------------------------------------------------------

/// O que acontece ao tocar de novo um som que já toca (e "segurar", que toca só enquanto o
/// botão ou a tecla está apertada). `mesa`: como está no painel (corta, junta ou fila).
pub const Toque = enum(u8) {
    mesa,
    recomecar,
    parar,
    cima,
    segurar,

    /// Os nomes no settings.kdl: não mudam.
    pub fn kdl(q: Toque) []const u8 {
        return switch (q) {
            .mesa => "board",
            .recomecar => "restart",
            .parar => "stop",
            .cima => "overlap",
            .segurar => "hold",
        };
    }

    pub fn deKdl(v: []const u8) ?Toque {
        for (std.enums.values(Toque)) |q| if (std.mem.eql(u8, q.kdl(), v)) return q;
        return null;
    }
};

/// Uma pasta da mesa: o nome (os sons apontam para ela pelo nome, `Sound.cat`) e a cor.
/// Pode ficar vazia; as que os sons usam sem estar declaradas entram ao ler.
pub const Pasta = struct {
    nome_buf: [cat_max]u8 = undefined,
    nome_len: u8 = 0,
    cor: u32 = 0,

    pub fn nome(p: *const Pasta) []const u8 {
        return p.nome_buf[0..p.nome_len];
    }

    fn setNome(p: *Pasta, v: []const u8) void {
        const n = cut(v, cat_max);
        @memcpy(p.nome_buf[0..n], v[0..n]);
        p.nome_len = @intCast(n);
    }
};

pub const Sound = struct {
    name_buf: [name_max]u8 = undefined,
    name_len: u8 = 0,
    file_buf: [file_max]u8 = undefined,
    file_len: u8 = 0,
    /// 0..200 (%; 100 = como o arquivo é).
    volume: u8 = 100,
    /// Atalho dentro da janela (com Ctrl ou Alt, ou uma tecla F: ver `comb.usable`).
    key: ?comb.Combinacao = null,
    /// A duração total, em ms (0: ainda não se sabe; quem toca descobre e a interface guarda).
    ms: u32 = 0,
    /// Fixado nos favoritos (sobe na lista e aparece na aba Favoritos).
    favorite: bool = false,
    /// Cor de destaque 0xRRGGBB (0 = padrão do tema).
    color: u32 = 0,
    /// Emoji opcional na frente do nome.
    emoji_buf: [emoji_max]u8 = undefined,
    emoji_len: u8 = 0,
    /// Categoria/pasta opcional (para filtrar nas abas).
    cat_buf: [cat_max]u8 = undefined,
    cat_len: u8 = 0,
    /// Recorte (ms): início e fim (0 no fim = até o final do som).
    trim_start_ms: u32 = 0,
    trim_end_ms: u32 = 0,
    /// O lugar fixo do som (0 a `max_sounds` - 1, um por som): o mixer, o andamento, a
    /// duração descoberta e a interface acham o som por ele, nunca pela posição na lista.
    /// Vai para o settings.kdl (`id=`); quem não tinha (listas de antes) ganha o primeiro
    /// livre ao ler.
    id: u8 = 0,
    /// Repete até alguém parar (o botão do cartão, o atalho dele ou "Parar tudo").
    loop: bool = false,
    /// O endereço do arquivo no site, quando o som veio de Buscar sons: o ✓ de "já está
    /// na mesa" compara por ele (dois sons do site podem ter o mesmo nome).
    src_buf: [src_max]u8 = undefined,
    src_len: u16 = 0,
    /// Velocidade, tom, efeito, volume igualado e começo e fim suaves (core/mesa_efeitos.zig).
    aj: efeitos.Ajustes = .{},
    toque: Toque = .mesa,
    /// Quantas vezes tocou e quando foi a última (segundos desde 1970; 0 = nunca): "Recentes"
    /// e "Mais tocados".
    vezes: u32 = 0,
    ultima: i64 = 0,

    pub fn name(s: *const Sound) []const u8 {
        return s.name_buf[0..s.name_len];
    }

    pub fn file(s: *const Sound) []const u8 {
        return s.file_buf[0..s.file_len];
    }

    pub fn emoji(s: *const Sound) []const u8 {
        return s.emoji_buf[0..s.emoji_len];
    }

    pub fn cat(s: *const Sound) []const u8 {
        return s.cat_buf[0..s.cat_len];
    }

    pub fn src(s: *const Sound) []const u8 {
        return s.src_buf[0..s.src_len];
    }

    /// Um endereço que não cabe inteiro não fica (meio endereço acharia outro som).
    pub fn setSrc(s: *Sound, v: []const u8) void {
        if (v.len > src_max) {
            s.src_len = 0;
            return;
        }
        @memcpy(s.src_buf[0..v.len], v);
        s.src_len = @intCast(v.len);
    }

    pub fn setName(s: *Sound, v: []const u8) void {
        const trimmed = std.mem.trim(u8, v, " \t\r\n");
        const n = cut(trimmed, name_max);
        @memcpy(s.name_buf[0..n], trimmed[0..n]);
        s.name_len = @intCast(n);
    }

    pub fn setFile(s: *Sound, v: []const u8) void {
        const n = cut(v, file_max);
        @memcpy(s.file_buf[0..n], v[0..n]);
        s.file_len = @intCast(n);
    }

    pub fn setEmoji(s: *Sound, v: []const u8) void {
        const trimmed = std.mem.trim(u8, v, " \t\r\n");
        const n = cut(trimmed, emoji_max);
        @memcpy(s.emoji_buf[0..n], trimmed[0..n]);
        s.emoji_len = @intCast(n);
    }

    pub fn setCat(s: *Sound, v: []const u8) void {
        const trimmed = std.mem.trim(u8, v, " \t\r\n");
        const n = cut(trimmed, cat_max);
        @memcpy(s.cat_buf[0..n], trimmed[0..n]);
        s.cat_len = @intCast(n);
    }

    /// Duração efetiva considerando o recorte (em ms).
    pub fn effectiveMs(s: *const Sound) u32 {
        if (s.ms == 0) return 0;
        const end = if (s.trim_end_ms > s.trim_start_ms and s.trim_end_ms <= s.ms) s.trim_end_ms else s.ms;
        return if (end > s.trim_start_ms) end - s.trim_start_ms else s.ms;
    }

    /// Quanto dura tocando: o recorte, com a velocidade dele e a cauda do efeito.
    pub fn tocaMs(s: *const Sound) u32 {
        return efeitos.duracaoMs(s.effectiveMs(), s.aj);
    }

    /// O ganho que vai para o mixer.
    pub fn gain(s: *const Sound) f32 {
        return @as(f32, @floatFromInt(@min(s.volume, 200))) / 100;
    }
};

/// Quantos bytes de `s` cabem em `max` sem partir um caractere UTF-8.
fn cut(s: []const u8, max: usize) usize {
    if (s.len <= max) return s.len;
    var k = max;
    while (k > 0 and (s[k] & 0xC0) == 0x80) k -= 1;
    return k;
}

pub const Config = struct {
    sounds: [max_sounds]Sound = undefined,
    n: usize = 0,
    pastas: [max_pastas]Pasta = undefined,
    n_pastas: usize = 0,
    /// Mudou desde a última gravação (quem grava zera).
    dirty: bool = false,

    pub fn slice(c: *Config) []Sound {
        return c.sounds[0..c.n];
    }

    pub fn constSlice(c: *const Config) []const Sound {
        return c.sounds[0..c.n];
    }

    pub fn listaPastas(c: *const Config) []const Pasta {
        return c.pastas[0..c.n_pastas];
    }

    /// A pasta com este nome (sem diferença de maiúsculas nem de acentos).
    pub fn acharPasta(c: *const Config, nome: []const u8) ?usize {
        if (nome.len == 0) return null;
        for (c.listaPastas(), 0..) |*p, i| if (mesmaCategoria(p.nome(), nome)) return i;
        return null;
    }

    /// A pasta com este nome, criada se não há. null: nome vazio, ou pastas demais.
    pub fn garantirPasta(c: *Config, nome_in: []const u8) ?usize {
        const nome = std.mem.trim(u8, nome_in, " \t\r\n");
        // Pelo nome já cortado: um comprido não cria uma pasta igual a cada vez.
        const curto = nome[0..cut(nome, cat_max)];
        if (curto.len == 0) return null;
        if (c.acharPasta(curto)) |i| return i;
        if (c.n_pastas == max_pastas) return null;
        c.pastas[c.n_pastas] = .{};
        c.pastas[c.n_pastas].setNome(curto);
        c.n_pastas += 1;
        c.dirty = true;
        return c.n_pastas - 1;
    }

    /// Troca o nome da pasta `i`, e os sons dela vão junto. false: nome vazio ou de outra.
    pub fn renomearPasta(c: *Config, i: usize, nome_in: []const u8) bool {
        if (i >= c.n_pastas) return false;
        const aparado = std.mem.trim(u8, nome_in, " \t\r\n");
        const nome = aparado[0..cut(aparado, cat_max)];
        if (nome.len == 0) return false;
        if (c.acharPasta(nome)) |o| if (o != i) return false;
        for (c.slice()) |*s| if (c.naPasta(s, i)) s.setCat(nome);
        c.pastas[i].setNome(nome);
        c.dirty = true;
        return true;
    }

    /// Tira a pasta; os sons dela ficam na mesa, sem pasta.
    pub fn removerPasta(c: *Config, i: usize) void {
        if (i >= c.n_pastas) return;
        for (c.slice()) |*s| if (c.naPasta(s, i)) s.setCat("");
        std.mem.copyForwards(Pasta, c.pastas[i .. c.n_pastas - 1], c.pastas[i + 1 .. c.n_pastas]);
        c.n_pastas -= 1;
        c.dirty = true;
    }

    pub fn naPasta(c: *const Config, s: *const Sound, i: usize) bool {
        return i < c.n_pastas and s.cat_len > 0 and mesmaCategoria(s.cat(), c.pastas[i].nome());
    }

    /// Põe os sons de `ids` na pasta `i` (null: em nenhuma).
    pub fn porNaPasta(c: *Config, ids: Mask, i: ?usize) void {
        const nome = if (i) |k| (if (k < c.n_pastas) c.pastas[k].nome() else return) else "";
        for (c.slice()) |*s| if (ids.has(s.id) and !std.mem.eql(u8, s.cat(), nome)) {
            s.setCat(nome);
            c.dirty = true;
        };
    }

    /// Um som novo no fim, com o primeiro lugar fixo livre. null: a lista está cheia.
    pub fn add(c: *Config, name_in: []const u8, file_in: []const u8) ?usize {
        if (c.n == max_sounds) return null;
        const id = c.freeId() orelse return null;
        c.sounds[c.n] = .{ .id = id };
        c.sounds[c.n].setName(name_in);
        c.sounds[c.n].setFile(file_in);
        c.n += 1;
        c.dirty = true;
        return c.n - 1;
    }

    /// O menor lugar fixo que nenhum som usa.
    pub fn freeId(c: *const Config) ?u8 {
        var used: Mask = .{};
        for (c.constSlice()) |*s| used.set(s.id);
        var id: u8 = 0;
        while (id < max_sounds) : (id += 1) if (!used.has(id)) return id;
        return null;
    }

    /// Onde está agora, na lista, o som de lugar fixo `id`.
    pub fn indexOf(c: *const Config, id: u8) ?usize {
        for (c.constSlice(), 0..) |*s, i| if (s.id == id) return i;
        return null;
    }

    /// O som que veio deste endereço de Buscar sons.
    pub fn findSrc(c: *const Config, url: []const u8) ?usize {
        if (url.len == 0) return null;
        for (c.constSlice(), 0..) |*s, i| if (std.mem.eql(u8, s.src(), url)) return i;
        return null;
    }

    /// O que o editor rápido do painel grava (nome, emoji e categoria) no som `id`: pelo
    /// lugar fixo, nunca pela posição, então tirar ou mover outro som com o editor aberto
    /// não leva o texto para o vizinho. Nome vazio fica como estava. false: o som saiu.
    pub fn editar(c: *Config, id: u8, nome: []const u8, emoji_in: []const u8, cat_in: []const u8) bool {
        const i = c.indexOf(id) orelse return false;
        const s = &c.sounds[i];
        const ws = " \t\r\n";
        const nm = std.mem.trim(u8, nome, ws);
        if (nm.len > 0 and !std.mem.eql(u8, nm, s.name())) {
            s.setName(nm);
            c.dirty = true;
        }
        const em = std.mem.trim(u8, emoji_in, ws);
        if (!std.mem.eql(u8, em, s.emoji())) {
            s.setEmoji(em);
            c.dirty = true;
        }
        const ct = std.mem.trim(u8, cat_in, ws);
        if (!std.mem.eql(u8, ct, s.cat())) {
            s.setCat(ct);
            _ = c.garantirPasta(s.cat());
            c.dirty = true;
        }
        return true;
    }

    pub fn remove(c: *Config, i: usize) void {
        if (i >= c.n) return;
        std.mem.copyForwards(Sound, c.sounds[i .. c.n - 1], c.sounds[i + 1 .. c.n]);
        c.n -= 1;
        c.dirty = true;
    }

    /// Troca de lugar com o vizinho (`dir` -1 sobe, 1 desce).
    pub fn move(c: *Config, i: usize, dir: i2) void {
        if (i >= c.n) return;
        const j: usize = if (dir < 0) (if (i == 0) return else i - 1) else (if (i + 1 >= c.n) return else i + 1);
        std.mem.swap(Sound, &c.sounds[i], &c.sounds[j]);
        c.dirty = true;
    }

    /// Move o som `from` para a posição `to` (drag-and-drop na grade).
    pub fn moveTo(c: *Config, from: usize, to: usize) void {
        if (from >= c.n or to >= c.n or from == to) return;
        const item = c.sounds[from];
        if (from < to) {
            std.mem.copyForwards(Sound, c.sounds[from..to], c.sounds[from + 1 .. to + 1]);
        } else {
            std.mem.copyBackwards(Sound, c.sounds[to + 1 .. from + 1], c.sounds[to..from]);
        }
        c.sounds[to] = item;
        c.dirty = true;
    }

    /// Leva os sons de `ids` para onde está o som `alvo` (soltar uma seleção na grade), juntos
    /// e na ordem em que estavam. Como em `moveTo`: descendo, ficam depois dele; subindo, antes.
    pub fn moverIds(c: *Config, ids: Mask, alvo: u8) void {
        if (ids.has(alvo)) return;
        var ordem: [max_sounds]u8 = undefined;
        var n: usize = 0;
        for (c.constSlice()) |*s| if (ids.has(s.id)) {
            ordem[n] = s.id;
            n += 1;
        };
        var antes: ?u8 = null;
        for (ordem[0..n]) |id| {
            const de = c.indexOf(id) orelse continue;
            const p = c.indexOf(antes orelse alvo) orelse return;
            // Depois do anterior: o lugar dele + 1, que é o próprio lugar dele quando quem
            // vem sai de cima (tudo desce um).
            c.moveTo(de, if (antes == null or de < p) p else p + 1);
            antes = id;
        }
    }

    /// O som pelo nome, para o `larpercord ctl sound-play`: o nome inteiro (sem
    /// diferença de maiúsculas) ou, se nenhum é igual, o único que começa assim.
    pub fn find(c: *const Config, query: []const u8) ?usize {
        const q = std.mem.trim(u8, query, " ");
        if (q.len == 0) return null;
        for (c.constSlice(), 0..) |*s, i| if (std.ascii.eqlIgnoreCase(s.name(), q)) return i;
        var found: ?usize = null;
        for (c.constSlice(), 0..) |*s, i| {
            const nm = s.name();
            if (nm.len >= q.len and std.ascii.eqlIgnoreCase(nm[0..q.len], q)) {
                if (found != null) return null;
                found = i;
            }
        }
        return found;
    }

    /// Qual som já usa este atalho (fora `except`).
    pub fn keyOwner(c: *const Config, cb: comb.Combinacao, except: ?usize) ?usize {
        for (c.constSlice(), 0..) |*s, i| {
            if (except != null and except.? == i) continue;
            if (s.key) |k| if (k.eql(cb)) return i;
        }
        return null;
    }

    /// Algum som usa este arquivo (a cópia só sai da pasta quando ninguém usa).
    pub fn usesFile(c: *const Config, file_name: []const u8) bool {
        for (c.constSlice()) |*s| if (std.mem.eql(u8, s.file(), file_name)) return true;
        return false;
    }

    /// As linhas do settings.kdl.
    pub fn write(c: *const Config, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        for (c.listaPastas()) |*p| {
            try out.appendSlice(gpa, "soundboard-folder ");
            try quoted(out, gpa, p.nome());
            if (p.cor != 0) try out.print(gpa, " color={d}", .{p.cor & 0xFFFFFF});
            try out.append(gpa, '\n');
        }
        for (c.constSlice()) |*s| {
            try out.appendSlice(gpa, "soundboard-sound ");
            try quoted(out, gpa, s.name());
            try out.appendSlice(gpa, " file=");
            try quoted(out, gpa, s.file());
            try out.print(gpa, " id={d} volume={d}", .{ s.id, s.volume });
            if (s.ms > 0) try out.print(gpa, " ms={d}", .{s.ms});
            if (s.favorite) try out.appendSlice(gpa, " fav=true");
            if (s.color != 0) try out.print(gpa, " color={d}", .{s.color & 0xFFFFFF});
            if (s.emoji_len > 0) {
                try out.appendSlice(gpa, " emoji=");
                try quoted(out, gpa, s.emoji());
            }
            if (s.cat_len > 0) {
                try out.appendSlice(gpa, " cat=");
                try quoted(out, gpa, s.cat());
            }
            if (s.trim_start_ms > 0) try out.print(gpa, " trim_start={d}", .{s.trim_start_ms});
            if (s.trim_end_ms > 0) try out.print(gpa, " trim_end={d}", .{s.trim_end_ms});
            if (s.loop) try out.appendSlice(gpa, " loop=true");
            if (s.aj.igualar) try out.appendSlice(gpa, " level=true");
            if (s.aj.vel != 100) try out.print(gpa, " speed={d}", .{s.aj.vel});
            if (s.aj.tom != 0) try out.print(gpa, " pitch={d}", .{s.aj.tom});
            if (s.aj.efeito != .nenhum) try out.print(gpa, " effect=\"{s}\"", .{s.aj.efeito.kdl()});
            if (s.aj.fade_in_ms > 0) try out.print(gpa, " fade_in={d}", .{s.aj.fade_in_ms});
            if (s.aj.fade_out_ms > 0) try out.print(gpa, " fade_out={d}", .{s.aj.fade_out_ms});
            if (s.toque != .mesa) try out.print(gpa, " press=\"{s}\"", .{s.toque.kdl()});
            if (s.vezes > 0) try out.print(gpa, " plays={d}", .{s.vezes});
            if (s.ultima > 0) try out.print(gpa, " last={d}", .{s.ultima});
            if (s.src_len > 0) {
                try out.appendSlice(gpa, " src=");
                try quoted(out, gpa, s.src());
            }
            if (s.key) |k| {
                var kb: [32]u8 = undefined;
                try out.appendSlice(gpa, " key=");
                try quoted(out, gpa, k.format(&kb));
            }
            try out.append(gpa, '\n');
        }
    }

    /// Um nó do settings.kdl. false: não é nosso. Arquivo com caminho (editado à mão)
    /// ou atalho que dispararia ao digitar ficam de fora.
    pub fn applyNode(c: *Config, n: *const kdl.Node) bool {
        if (std.mem.eql(u8, n.name, "soundboard-folder")) {
            const nome = if (n.arg(0)) |a| a.asString() orelse "" else "";
            if (c.garantirPasta(nome)) |i| if (n.num("color")) |v| {
                c.pastas[i].cor = @intFromFloat(limite(v, 0, 0xFFFFFF));
            };
            c.dirty = false;
            return true;
        }
        if (!std.mem.eql(u8, n.name, "soundboard-sound")) return false;
        const file_name = n.str("file") orelse return true;
        if (!safeName(file_name) or c.n == max_sounds) return true;
        const name_in = if (n.arg(0)) |a| a.asString() orelse "" else "";
        var nb: [name_max]u8 = undefined;
        const i = c.add(if (name_in.len > 0) name_in else displayName(&nb, file_name), file_name) orelse return true;
        const s = &c.sounds[i];
        // O lugar fixo do arquivo, se é válido e ninguém lido antes o tem; senão fica o
        // primeiro livre que `add` deu (listas de antes do `id`, linhas repetidas).
        if (n.num("id")) |v| if (@round(v) >= 0 and @round(v) < max_sounds) {
            const want: u8 = @intFromFloat(@round(v));
            if (c.indexOf(want) == null) s.id = want;
        };
        if (n.num("volume")) |v| s.volume = @intFromFloat(std.math.clamp(@round(v), 0, 200));
        if (n.num("ms")) |v| s.ms = @intFromFloat(std.math.clamp(@round(v), 0, max_ms));
        if (n.flag("fav")) |b| s.favorite = b;
        if (n.num("color")) |v| s.color = @as(u32, @intFromFloat(std.math.clamp(@round(v), 0, 0xFFFFFF))) & 0xFFFFFF;
        if (n.str("emoji")) |e| s.setEmoji(e);
        if (n.str("cat")) |ct| s.setCat(ct);
        if (n.flag("loop")) |b| s.loop = b;
        if (n.str("src")) |u| s.setSrc(u);
        if (n.num("trim_start")) |v| s.trim_start_ms = @intFromFloat(std.math.clamp(@round(v), 0, max_ms));
        if (n.num("trim_end")) |v| s.trim_end_ms = @intFromFloat(std.math.clamp(@round(v), 0, max_ms));
        if (s.trim_end_ms > 0 and s.trim_end_ms <= s.trim_start_ms) {
            s.trim_start_ms = 0;
            s.trim_end_ms = 0;
        }
        if (n.flag("level")) |b| s.aj.igualar = b;
        if (n.num("speed")) |v| s.aj.vel = @intFromFloat(limite(v, efeitos.vel_min, efeitos.vel_max));
        if (n.num("pitch")) |v| s.aj.tom = @intFromFloat(limite(v, -efeitos.tom_max, efeitos.tom_max));
        if (n.str("effect")) |v| s.aj.efeito = efeitos.Efeito.deKdl(v) orelse .nenhum;
        if (n.num("fade_in")) |v| s.aj.fade_in_ms = @intFromFloat(limite(v, 0, efeitos.fade_max));
        if (n.num("fade_out")) |v| s.aj.fade_out_ms = @intFromFloat(limite(v, 0, efeitos.fade_max));
        if (n.str("press")) |v| s.toque = Toque.deKdl(v) orelse .mesa;
        if (n.num("plays")) |v| s.vezes = @intFromFloat(limite(v, 0, 1_000_000));
        if (n.num("last")) |v| s.ultima = @intFromFloat(limite(v, 0, 1 << 40));
        // Listas de antes das pastas: a categoria do som vira uma.
        _ = c.garantirPasta(s.cat());
        if (n.str("key")) |k| if (comb.Combinacao.parse(k)) |cb| if (cb.usable() and c.keyOwner(cb, i) == null) {
            s.key = cb;
        };
        c.dirty = false;
        return true;
    }
};

/// Um número do settings.kdl (que a pessoa pode ter editado) dentro dos limites.
fn limite(v: f64, lo: f64, hi: f64) f64 {
    return if (std.math.isNan(v)) lo else std.math.clamp(@round(v), lo, hi);
}

/// As duas categorias são a mesma: sem diferença de maiúsculas nem de acentos, em qualquer
/// escrita (o mesmo dobrar da busca: "MÚSICA" e "musica", "МЕМЫ" e "мемы").
pub fn mesmaCategoria(a: []const u8, b: []const u8) bool {
    var ab: [64]u8 = undefined;
    var bb: [64]u8 = undefined;
    return std.mem.eql(u8, dobrar(&ab, null, a), dobrar(&bb, null, b));
}

/// Nome que dá para juntar à pasta da mesa sem sair dela.
pub fn safeName(name: []const u8) bool {
    if (name.len == 0 or name.len > file_max) return false;
    if (name[0] == '.') return false;
    for (name) |ch| if (ch < 0x20 or ch == '/' or ch == '\\' or ch == ':') return false;
    return true;
}

/// O nome que a pessoa vê, de um caminho ou nome de arquivo: sem a pasta e sem a
/// extensão ("/home/a/Buzina alta.mp3" → "Buzina alta").
pub fn displayName(buf: []u8, path: []const u8) []const u8 {
    const slash = std.mem.lastIndexOfAny(u8, path, "/\\");
    var base = if (slash) |i| path[i + 1 ..] else path;
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| if (dot > 0) {
        base = base[0..dot];
    };
    const n = cut(base, @min(buf.len, name_max));
    @memcpy(buf[0..n], base[0..n]);
    return buf[0..n];
}

/// O nome da cópia na pasta da mesa: o do arquivo, sem o que algum sistema recusa
/// (vira "_"), sem ponto no começo e curto; se `taken` (a lista, ou algo com
/// `usesFile(nome) bool` que também conta as cópias ainda sendo gravadas) já tem um
/// igual, ganha "-2", "-3"… antes da extensão.
pub fn copyName(buf: []u8, src_path: []const u8, taken: anytype) []const u8 {
    const slash = std.mem.lastIndexOfAny(u8, src_path, "/\\");
    var base = if (slash) |i| src_path[i + 1 ..] else src_path;
    while (base.len > 0 and base[0] == '.') base = base[1..];
    if (base.len == 0) base = "som";
    const dot = std.mem.lastIndexOfScalar(u8, base, '.');
    const ext = if (dot) |i| base[i..] else "";
    var stem = if (dot) |i| base[0..i] else base;
    // Espaço para "-99" e a extensão.
    const ext_n: usize = @min(ext.len, 12);
    const room: usize = file_max - ext_n - 4;
    stem = stem[0..cut(stem, room)];
    const e = ext[0..ext_n];
    var k: u32 = 1;
    while (k < 100) : (k += 1) {
        var tmp: [file_max + 8]u8 = undefined;
        const raw = if (k == 1)
            std.fmt.bufPrint(&tmp, "{s}{s}", .{ stem, e }) catch return ""
        else
            std.fmt.bufPrint(&tmp, "{s}-{d}{s}", .{ stem, k, e }) catch return "";
        if (raw.len > buf.len) return "";
        for (buf[0..raw.len], raw) |*o, ch| o.* = if (ch < 0x20 or std.mem.indexOfScalar(u8, "<>:\"/\\|?*", ch) != null) '_' else ch;
        const out = buf[0..raw.len];
        if (!taken.usesFile(out)) return out;
    }
    return "";
}

// --- Decodificar -----------------------------------------------------------------------

pub const Error = error{ TooBig, TooLong, Unsupported, Corrupt, Empty, OutOfMemory };

pub const Format = enum { wav, ogg, mp3 };

/// Pelo começo do arquivo (a extensão pode mentir). MP3: a marca ID3 ou um quadro
/// MPEG (11 bits de sincronia e a camada III).
pub fn sniff(b: []const u8) ?Format {
    if (arq.sniff(b)) |f| return switch (f) {
        .wav => .wav,
        .ogg => .ogg,
    };
    if (b.len >= 3 and std.mem.eql(u8, b[0..3], "ID3")) return .mp3;
    if (b.len >= 2 and b[0] == 0xFF and (b[1] & 0xE0) == 0xE0 and (b[1] & 0x06) == 0x02) return .mp3;
    return null;
}

/// Amostras float intercaladas com `ch` canais, vistas como estéreo (para
/// `som_arquivo.resample`): mono vai nos dois lados; com mais canais, os pares à
/// esquerda e os ímpares à direita.
const FloatSrc = struct {
    data: []const f32,
    ch: usize,

    pub fn stereo(s: *const FloatSrc, frame: usize) [2]f32 {
        const at = frame * s.ch;
        if (s.ch == 1) return .{ s.data[at], s.data[at] };
        if (s.ch == 2) return .{ s.data[at], s.data[at + 1] };
        var l: f32 = 0;
        var r: f32 = 0;
        for (0..s.ch) |k| {
            const v = s.data[at + k];
            if (k % 2 == 0) l += v else r += v;
        }
        return .{ l / @as(f32, @floatFromInt((s.ch + 1) / 2)), r / @as(f32, @floatFromInt(s.ch / 2)) };
    }
};

/// Float intercalado (`ch` canais a `src_rate`) para 48 kHz estéreo de 16 bits.
pub fn toStereo48(gpa: std.mem.Allocator, data: []const f32, ch: usize, src_rate: u32) Error![]i16 {
    if (ch == 0 or src_rate == 0) return error.Unsupported;
    const n = data.len / ch;
    if (n == 0) return error.Empty;
    const out = try gpa.alloc(i16, arq.outFrames(n, src_rate) * 2);
    const src: FloatSrc = .{ .data = data, .ch = ch };
    arq.resample(&src, n, src_rate, out);
    return out;
}

/// Lê tudo de um decodificador do dr_libs (Wav ou Mp3) e passa a 48 kHz estéreo.
fn readAll(gpa: std.mem.Allocator, dec: anytype, limit_ms: u32) Error![]i16 {
    const ch: usize = dec.channels;
    const total = dec.frames();
    if (total > 0 and total * 1000 > @as(u64, limit_ms) * dec.rate) return error.TooLong;
    var floats: std.ArrayList(f32) = .empty;
    defer floats.deinit(gpa);
    const max_frames = @as(u64, limit_ms) * dec.rate / 1000 + 1;
    var chunk: [4096 * 2]f32 = undefined;
    const per = (chunk.len / ch) * ch;
    while (true) {
        const got = dec.read(chunk[0..per]);
        if (got == 0) break;
        try floats.appendSlice(gpa, chunk[0 .. got * ch]);
        if (floats.items.len / ch > max_frames) return error.TooLong;
    }
    for (floats.items) |*v| if (!std.math.isFinite(v.*)) {
        v.* = 0;
    };
    return toStereo48(gpa, floats.items, ch, dec.rate);
}

/// O trecho [a, b) que toca de um som de `total` unidades (ms ou quadros), pedido como
/// [ini, fim) com `fim` 0 = até o fim. Um recorte que não cabe (começa depois do fim, ou
/// o fim antes do começo) vale o som inteiro, como `trimPcm` sempre fez.
pub const Faixa = struct { a: u64, b: u64 };

pub fn janela(total: u64, ini: u64, fim: u64) Faixa {
    const a = @min(ini, total);
    const b_raw = if (fim > 0) @min(fim, total) else total;
    const b = if (b_raw > a) b_raw else total;
    if (b <= a) return .{ .a = 0, .b = total };
    return .{ .a = a, .b = b };
}

/// O que tocar (só o trecho do recorte) e quanto o arquivo inteiro dura (para o cartão).
pub const Trecho = struct { pcm: []i16, total_ms: u32 };

/// Do decodificador do dr_libs, só o trecho de `ini_ms` a `fim_ms` (0 = até o fim): pula
/// até o começo e lê só até o fim. Sem o tamanho no cabeçalho, lê tudo e recorta.
fn readTrecho(gpa: std.mem.Allocator, dec: anytype, limit_ms: u32, ini_ms: u32, fim_ms: u32) Error!Trecho {
    const ch: usize = dec.channels;
    const total = dec.frames();
    if (total == 0) {
        const pcm = try readAll(gpa, dec, limit_ms);
        const ms: u32 = @intCast(pcm.len / channels * 1000 / rate);
        const cut_pcm = trimPcm(gpa, pcm, ini_ms, fim_ms) catch |e| {
            gpa.free(pcm);
            return e;
        };
        return .{ .pcm = cut_pcm, .total_ms = ms };
    }
    if (total * 1000 > @as(u64, limit_ms) * dec.rate) return error.TooLong;
    const r: u64 = dec.rate;
    const f = janela(total, @as(u64, ini_ms) * r / 1000, if (fim_ms > 0) @max(@as(u64, fim_ms) * r / 1000, 1) else 0);
    if (f.a > 0 and !dec.seek(f.a)) return error.Corrupt;
    const want: usize = @intCast(f.b - f.a);
    const floats = try gpa.alloc(f32, want * ch);
    defer gpa.free(floats);
    var got: usize = 0;
    while (got < want) {
        const k = dec.read(floats[got * ch .. want * ch]);
        if (k == 0) break;
        got += k;
    }
    if (got == 0) return error.Empty;
    for (floats[0 .. got * ch]) |*v| if (!std.math.isFinite(v.*)) {
        v.* = 0;
    };
    return .{ .pcm = try toStereo48(gpa, floats[0 .. got * ch], ch, dec.rate), .total_ms = @intCast(total * 1000 / r) };
}

/// O arquivo inteiro a 48 kHz estéreo. `Opus`: um tipo com `init(canais) ?Opus`,
/// `decode(pacote, pcm) ?usize` e `deinit()` (a libopus no app, um falso nos testes).
pub fn decodeBytes(gpa: std.mem.Allocator, b: []const u8, limit_ms: u32, comptime Opus: type) Error![]i16 {
    return (try decodeTrecho(gpa, b, limit_ms, 0, 0, Opus)).pcm;
}

/// Só o trecho de `ini_ms` a `fim_ms` (o recorte; 0 no fim = até o fim) a 48 kHz estéreo,
/// e a duração do arquivo inteiro: o resto nem é decodificado nem fica na memória. O teto
/// `limit_ms` vale para o arquivo inteiro.
pub fn decodeTrecho(gpa: std.mem.Allocator, b: []const u8, limit_ms: u32, ini_ms: u32, fim_ms: u32, comptime Opus: type) Error!Trecho {
    if (b.len > max_bytes) return error.TooBig;
    switch (sniff(b) orelse return error.Unsupported) {
        .wav => {
            var w = pcm_dec.Wav.open(b) orelse return error.Corrupt;
            defer w.close();
            return readTrecho(gpa, &w, limit_ms, ini_ms, fim_ms);
        },
        .mp3 => {
            var m = pcm_dec.Mp3.open(b) orelse return error.Corrupt;
            defer m.close();
            return readTrecho(gpa, &m, limit_ms, ini_ms, fim_ms);
        },
        .ogg => {
            var s = arq.openOggMax(gpa, b, limit_ms, max_bytes) catch |e| return switch (e) {
                error.TooBig => error.TooBig,
                error.TooLong => error.TooLong,
                error.Unsupported => error.Unsupported,
                error.Corrupt => error.Corrupt,
                error.Empty => error.Empty,
                error.OutOfMemory => error.OutOfMemory,
            };
            defer s.deinit(gpa);
            var dec = Opus.init(s.channels) orelse return error.Unsupported;
            defer dec.deinit();
            const pcm = arq.decodeOggTrecho(gpa, b, &s, &dec, ini_ms, fim_ms) catch |e| return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.Corrupt,
            };
            return .{ .pcm = pcm, .total_ms = s.durationMs() };
        },
    }
}

/// Confere um arquivo sem decodificar tudo (na hora de pôr na lista): o formato, o
/// cabeçalho e a duração, em ms.
pub fn check(gpa: std.mem.Allocator, b: []const u8, limit_ms: u32) Error!u32 {
    if (b.len > max_bytes) return error.TooBig;
    const ms: u64 = switch (sniff(b) orelse return error.Unsupported) {
        .wav => blk: {
            var w = pcm_dec.Wav.open(b) orelse return error.Corrupt;
            defer w.close();
            break :blk w.frames() * 1000 / w.rate;
        },
        .mp3 => blk: {
            var m = pcm_dec.Mp3.open(b) orelse return error.Corrupt;
            defer m.close();
            break :blk m.frames() * 1000 / m.rate;
        },
        .ogg => blk: {
            var s = arq.openOggMax(gpa, b, limit_ms, max_bytes) catch |e| return switch (e) {
                error.TooBig => error.TooBig,
                error.TooLong => error.TooLong,
                error.Unsupported => error.Unsupported,
                error.Corrupt => error.Corrupt,
                error.Empty => error.Empty,
                error.OutOfMemory => error.OutOfMemory,
            };
            defer s.deinit(gpa);
            break :blk s.durationMs();
        },
    };
    if (ms == 0) return error.Empty;
    if (ms > limit_ms) return error.TooLong;
    return @intCast(ms);
}

// --- O mixer -----------------------------------------------------------------------------

/// O "Parar tudo" entre as threads: a interface sobe um número (net/mesa_audio.zig
/// `stop_gen`) e quem mistura guarda o último que viu. Começa do número de agora: uma
/// thread que acabou de subir não tem nada a parar (começando do zero, depois de qualquer
/// "Parar tudo" da sessão o primeiro som dela parava no mesmo passo em que começou). Quem
/// mistura confere ANTES de começar os sons novos (`Mixer.parar`): o pedido que veio depois
/// do "Parar tudo" toca.
pub const Parada = struct {
    visto: u32,

    pub fn desde(gen: u32) Parada {
        return .{ .visto = gen };
    }

    /// Pediram para parar desde a última vez (e agora já está visto).
    pub fn pediu(p: *Parada, gen: u32) bool {
        if (gen == p.visto) return false;
        p.visto = gen;
        return true;
    }
};

/// O volume geral da mesa, de 0 a 1: o que vai para o microfone (o que os outros ouvem) e o
/// que você ouve (o "ouvir também" na call, o som fora da call e a prévia de Buscar sons).
pub const Ganhos = struct {
    mic: f32 = 1,
    ouvir: f32 = 1,

    /// Das Configurações (0 a 100%).
    pub fn dePct(mic_pct: u8, ouvir_pct: u8) Ganhos {
        return .{ .mic = pct(mic_pct), .ouvir = pct(ouvir_pct) };
    }
};

pub fn pct(v: u8) f32 {
    return @as(f32, @floatFromInt(@min(v, 100))) / 100;
}

/// Recorta um buffer PCM (48 kHz estéreo) entre `start_ms` e `end_ms` (0 = até o fim).
/// Se não recorta nada, devolve o mesmo buffer; senão aloca o trecho e libera `pcm`.
pub fn trimPcm(gpa: std.mem.Allocator, pcm: []i16, start_ms: u32, end_ms: u32) Error![]i16 {
    if (start_ms == 0 and end_ms == 0) return pcm;
    const total_frames = pcm.len / channels;
    if (total_frames == 0) return pcm;
    const fx = janela(total_frames, @as(u64, start_ms) * rate / 1000, @as(u64, end_ms) * rate / 1000);
    const f0: usize = @intCast(fx.a);
    const f1: usize = @intCast(fx.b);
    if (f0 == 0 and f1 == total_frames) return pcm;
    const out = try gpa.alloc(i16, (f1 - f0) * channels);
    @memcpy(out, pcm[f0 * channels .. f1 * channels]);
    gpa.free(pcm);
    return out;
}

/// O contorno do som para a forma de onda do editor: o pico de cada pedaço (0 a 255), com o
/// mais alto do som em 255 (um som baixo também se vê inteiro).
pub fn picos(pcm: []const i16, out: []u8) void {
    @memset(out, 0);
    const n = pcm.len / channels;
    if (n == 0 or out.len == 0) return;
    var maior: u32 = 1;
    for (pcm) |x| maior = @max(maior, @abs(x));
    for (out, 0..) |*o, i| {
        const a = i * n / out.len;
        const b = @max((i + 1) * n / out.len, a + 1);
        var p: u32 = 0;
        for (pcm[a * channels .. @min(b, n) * channels]) |x| p = @max(p, @abs(x));
        o.* = @intCast(p * 255 / maior);
    }
}

/// Um som tocando: o PCM (48 kHz estéreo, do mixer, que solta no fim), onde está, o
/// ganho, se segue a velocidade/pitch da mesa e se repete em loop.
pub const Voice = struct {
    pcm: []i16,
    /// Onde está, em quadros estéreo (com fração quando a velocidade não é 1).
    pos: f64 = 0,
    gain: f32 = 1,
    /// Segue `Mixer.rate` (a velocidade/pitch da mesa, que muda a qualquer momento). A
    /// prévia de Buscar sons não segue: toca como o arquivo é.
    fx: bool = false,
    loop: bool = false,
    slot: u8 = 0,
    seq: u32 = 0,
    /// Na fila: começa quando o que toca acabar (`Mixer.andarFila`).
    espera: bool = false,
};

/// Como um som entra no mixer (`Mixer.tocar`).
pub const Opcoes = struct {
    gain: f32 = 1,
    slot: u8 = 0,
    /// Junto com o que já toca (senão, corta).
    overlap: bool = false,
    loop: bool = false,
    fx: bool = false,
    /// Espera a vez em vez de cortar.
    fila: bool = false,
    /// O mesmo som já tocando recomeça (os outros seguem o `overlap`).
    recomeca: bool = false,
};

pub const Mixer = struct {
    gpa: std.mem.Allocator,
    voices: [max_voices]?Voice = @splat(null),
    seq: u32 = 0,
    /// A velocidade/pitch da mesa (0,5 a 2), que quem mistura lê a cada bloco
    /// (net/mesa_audio.zig `velocidade`): as vozes com `fx` mudam na hora, também no meio.
    rate: f32 = 1,
    /// Quanto do microfone fica enquanto um som toca (1 = todo), e o de agora, que chega lá
    /// aos poucos: de uma vez, a voz estalaria.
    duck: f32 = 1,
    mic_g: f32 = 1,

    pub fn init(gpa: std.mem.Allocator) Mixer {
        return .{ .gpa = gpa };
    }

    pub fn deinit(m: *Mixer) void {
        m.stopAll();
    }

    /// Começa a tocar `pcm` (o mixer fica com ele), como o arquivo é. Sem `overlap`, o que
    /// tocava para.
    pub fn start(m: *Mixer, pcm: []i16, gain: f32, slot: u8, overlap: bool) void {
        m.startEx(pcm, gain, slot, overlap, false, false);
    }

    /// Com repetição (`loop`) e seguindo a velocidade da mesa (`fx`). Um som em loop não se
    /// empilha com ele mesmo, nem com "um por cima do outro": pedido de novo, recomeça.
    pub fn startEx(m: *Mixer, pcm: []i16, gain: f32, slot: u8, overlap: bool, loop: bool, fx: bool) void {
        m.tocar(pcm, .{ .gain = gain, .slot = slot, .overlap = overlap, .loop = loop, .fx = fx });
    }

    pub fn tocar(m: *Mixer, pcm: []i16, o: Opcoes) void {
        const espera = o.fila and m.ocupado();
        if (!espera) {
            if (!o.overlap and !o.fila) m.stopAll();
            if (o.loop or o.recomeca) m.stopSlot(o.slot);
        } else if (m.livre() == null) {
            // Fila cheia: quem já esperava não perde a vez.
            m.gpa.free(pcm);
            return;
        }
        if (pcm.len < channels) {
            m.gpa.free(pcm);
            return;
        }
        var at: ?usize = null;
        var oldest: usize = 0;
        for (m.voices, 0..) |v, i| {
            if (v == null) {
                at = i;
                break;
            }
            if (v.?.seq < m.voices[oldest].?.seq) oldest = i;
        }
        const i = at orelse blk: {
            m.drop(oldest);
            break :blk oldest;
        };
        m.seq +%= 1;
        m.voices[i] = .{
            .pcm = pcm,
            .gain = std.math.clamp(o.gain, 0, 2),
            .fx = o.fx,
            .loop = o.loop,
            .slot = o.slot,
            .seq = m.seq,
            .espera = espera,
        };
    }

    fn livre(m: *const Mixer) ?usize {
        for (m.voices, 0..) |v, i| if (v == null) return i;
        return null;
    }

    /// Algum som da mesa toca ou espera (a prévia de Buscar sons não conta).
    fn ocupado(m: *const Mixer) bool {
        for (m.voices) |v| if (v) |x| if (x.slot != slot_previa) return true;
        return false;
    }

    /// Nada da mesa tocando: o primeiro da fila começa.
    fn andarFila(m: *Mixer) void {
        var prox: ?usize = null;
        for (m.voices, 0..) |v, i| if (v) |x| {
            if (x.slot == slot_previa) continue;
            if (!x.espera) return;
            if (prox == null or x.seq < m.voices[prox.?].?.seq) prox = i;
        };
        if (prox) |i| m.voices[i].?.espera = false;
    }

    /// Um bit por som esperando a vez.
    pub fn filaMask(m: *const Mixer) Mask {
        var mask: Mask = .{};
        for (m.voices) |v| if (v) |x| if (x.espera) mask.set(x.slot);
        return mask;
    }

    fn drop(m: *Mixer, i: usize) void {
        if (m.voices[i]) |v| m.gpa.free(v.pcm);
        m.voices[i] = null;
    }

    pub fn stopAll(m: *Mixer) void {
        for (0..max_voices) |i| m.drop(i);
    }

    /// O "Parar tudo" que veio desde o último passo (ver `Parada`). Chamado antes de
    /// começar os sons novos do passo. true: parou.
    pub fn parar(m: *Mixer, p: *Parada, gen: u32) bool {
        if (!p.pediu(gen)) return false;
        m.stopAll();
        return true;
    }

    /// Quanto do som no lugar `slot` já tocou (0 a 1); null: não está tocando. Com dois
    /// no mesmo lugar (um por cima do outro), o mais novo.
    pub fn progresso(m: *const Mixer, slot: u8) ?f32 {
        var best: ?Voice = null;
        for (m.voices) |v| if (v) |x| if (x.slot == slot and !x.espera) {
            if (best == null or x.seq > best.?.seq) best = x;
        };
        const b = best orelse return null;
        const total: f64 = @floatFromInt(b.pcm.len / channels);
        if (total <= 0) return 1;
        return @floatCast(std.math.clamp(b.pos / total, 0, 1));
    }

    /// Para só o que toca no lugar `slot` (a prévia de Buscar sons: ui/sons_busca_ui.zig).
    pub fn stopSlot(m: *Mixer, slot: u8) void {
        for (0..max_voices) |i| if (m.voices[i]) |v| if (v.slot == slot) m.drop(i);
    }

    /// Para o que toca nos lugares com o bit ligado em `mask` (o botão de parar de um som).
    pub fn stopMask(m: *Mixer, mask: Mask) void {
        if (!mask.any()) return;
        for (0..max_voices) |i| if (m.voices[i]) |v| if (mask.has(v.slot)) m.drop(i);
    }

    pub fn active(m: *const Mixer) bool {
        for (m.voices) |v| if (v != null) return true;
        return false;
    }

    /// Um bit por som tocando (o lugar fixo dele).
    pub fn playingMask(m: *const Mixer) Mask {
        var mask: Mask = .{};
        for (m.voices) |v| if (v) |x| if (!x.espera) mask.set(x.slot);
        return mask;
    }

    /// Um bit por som tocando em loop (o cartão, o botão da faixa de voz e o atalho do som,
    /// que para em vez de tocar de novo).
    pub fn loopingMask(m: *const Mixer) Mask {
        var mask: Mask = .{};
        for (m.voices) |v| if (v) |x| if (x.loop and !x.espera) mask.set(x.slot);
        return mask;
    }

    /// Soma o próximo pedaço de cada voz em `out` (zerado antes) e anda; quem acabou
    /// sai (a menos que esteja em loop). false: nada tocando (e `out` em silêncio).
    pub fn render(m: *Mixer, out: []f32) bool {
        @memset(out, 0);
        var any = false;
        const out_frames = out.len / channels;
        const speed: f64 = std.math.clamp(m.rate, 0.5, 2.0);
        m.andarFila();
        const tem_fila = m.filaMask().any();
        for (0..max_voices) |i| {
            const v = &(m.voices[i] orelse continue);
            any = true;
            if (v.espera) continue;
            // Com outro na fila, o que repete termina esta volta e dá a vez.
            const repete = v.loop and !(tem_fila and v.slot != slot_previa);
            const n_frames = v.pcm.len / channels;
            const step: f64 = if (v.fx) speed else 1;
            if (@abs(step - 1.0) <= 0.001) {
                // Na velocidade do arquivo: cópia direta, quadro a quadro.
                var f: usize = 0;
                while (f < out_frames) {
                    var idx: usize = @intFromFloat(v.pos);
                    if (idx >= n_frames) {
                        if (!repete) break;
                        idx = 0;
                    }
                    const k = @min(n_frames - idx, out_frames - f);
                    for (out[f * channels ..][0 .. k * channels], v.pcm[idx * channels ..][0 .. k * channels]) |*o, x| o.* += @as(f32, @floatFromInt(x)) * v.gain;
                    v.pos = @floatFromInt(idx + k);
                    f += k;
                }
            } else {
                const total: f64 = @floatFromInt(n_frames);
                for (0..out_frames) |f| {
                    if (v.pos >= total) {
                        if (!repete) break;
                        v.pos = @mod(v.pos, total);
                    }
                    const idx: usize = @min(@as(usize, @intFromFloat(v.pos)), n_frames - 1);
                    const frac: f32 = @floatCast(v.pos - @as(f64, @floatFromInt(idx)));
                    const next = if (idx + 1 < n_frames) idx + 1 else if (repete) 0 else idx;
                    const l0: f32 = @floatFromInt(v.pcm[idx * 2]);
                    const r0: f32 = @floatFromInt(v.pcm[idx * 2 + 1]);
                    const l1: f32 = @floatFromInt(v.pcm[next * 2]);
                    const r1: f32 = @floatFromInt(v.pcm[next * 2 + 1]);
                    out[f * 2] += (l0 + (l1 - l0) * frac) * v.gain;
                    out[f * 2 + 1] += (r0 + (r1 - r0) * frac) * v.gain;
                    v.pos += step;
                }
            }
            if (!repete and v.pos >= @as(f64, @floatFromInt(n_frames))) m.drop(i);
        }
        return any;
    }

    /// Leva o volume do microfone até `alvo` dentro do quadro: desce em uns 60 ms quando um som
    /// começa e volta em uns 300 ms depois do fim. Sem nada a mudar, não toca em `pcm`.
    pub fn ajustarMic(m: *Mixer, pcm: []i16, alvo_in: f32) void {
        const alvo = std.math.clamp(alvo_in, 0, 1);
        const de = m.mic_g;
        if (de == 1 and alvo == 1) return;
        const ate = if (alvo < de) @max(alvo, de - 0.34) else @min(alvo, de + 0.07);
        const n: f32 = @floatFromInt(@max(pcm.len / channels, 1));
        for (pcm, 0..) |*x, i| {
            const k = @as(f32, @floatFromInt(i / channels + 1)) / n;
            x.* = @intFromFloat(@round(@as(f32, @floatFromInt(x.*)) * (de + (ate - de) * k)));
        }
        m.mic_g = ate;
    }

    /// Um quadro da call. `pcm`: o microfone já tratado (supressor, filtros). `mic_on`:
    /// o microfone manda este quadro por conta própria (voz detectada ou a tecla
    /// apertada); se não, só o som sai. `blocked`: mudo, surdo ou mutado pelo servidor:
    /// os sons param e nada é misturado. `monitor`: recebe só o som (para você ouvir),
    /// se não for null. Devolve se havia som: o quadro vai para a call mesmo sem voz.
    /// `g`: o volume geral para o microfone e o do "ouvir também".
    pub fn mixFrame(m: *Mixer, pcm: []i16, mic_on: bool, blocked: bool, monitor: ?[]i16, g: Ganhos) bool {
        if (blocked) {
            m.stopAll();
            return false;
        }
        var snd: [frame_len]f32 = undefined;
        const n = @min(pcm.len, snd.len);
        if (!m.render(snd[0..n])) {
            m.ajustarMic(pcm, 1);
            return false;
        }
        if (!mic_on) @memset(pcm, 0);
        m.ajustarMic(pcm, m.duck);
        mixInto(pcm[0..n], snd[0..n], g.mic);
        if (monitor) |mon| toI16(mon[0..@min(mon.len, n)], snd[0..n], g.ouvir);
        return true;
    }
};

/// Acima disto, o limitador começa a dobrar o pico (75% da escala).
const knee: f32 = 24_576;
const full: f32 = 32_767;

/// Limitador suave: até o joelho, passa igual; acima, se aproxima de 32767 sem chegar
/// a passar (sem estalo de estouro nem volta ao contrário).
pub fn softLimit(v: f32) i16 {
    const a = @abs(v);
    if (a <= knee) return @intFromFloat(@round(v));
    const room = full - knee;
    const over = (a - knee) / room;
    const y = knee + room * std.math.tanh(over);
    const s: f32 = if (v < 0) -1 else 1;
    return @intFromFloat(std.math.clamp(@round(s * y), -full, full));
}

/// O som (`snd`, a soma em float) vezes `gain` por cima do microfone, com o limitador.
pub fn mixInto(pcm: []i16, snd: []const f32, gain: f32) void {
    const g = std.math.clamp(gain, 0, 1);
    for (pcm, snd) |*p, s| p.* = softLimit(@as(f32, @floatFromInt(p.*)) + s * g);
}

/// Só o som vezes `gain`, com o limitador (o "ouvir também" e o som fora da call).
pub fn toI16(out: []i16, snd: []const f32, gain: f32) void {
    const g = std.math.clamp(gain, 0, 1);
    for (out, snd[0..out.len]) |*o, s| o.* = softLimit(s * g);
}

// --- Testes ------------------------------------------------------------------------------

const t = std.testing;

fn clip(gpa: std.mem.Allocator, frames: usize, value: i16) ![]i16 {
    const p = try gpa.alloc(i16, frames * 2);
    @memset(p, value);
    return p;
}

test "mesa de som: o ganho de cada som e a soma por cima do microfone" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.start(try clip(gpa, 960, 8000), 0.5, 0, false);
    var pcm: [frame_len]i16 = @splat(1000);
    try t.expect(m.mixFrame(&pcm, true, false, null, .{}));
    // Microfone 1000 + som 8000 × 0,5.
    for (pcm) |x| try t.expectEqual(@as(i16, 5000), x);
    // Um quadro inteiro: o som acabou e saiu do mixer.
    try t.expect(!m.active());
    try t.expect(!m.mixFrame(&pcm, true, false, null, .{}));
    for (pcm) |x| try t.expectEqual(@as(i16, 5000), x);
    // Volume 200%: o dobro; o Sound dá o ganho certo.
    var s: Sound = .{ .volume = 200 };
    try t.expectEqual(@as(f32, 2), s.gain());
    s.volume = 250;
    try t.expectEqual(@as(f32, 2), s.gain());
}

test "mesa de som: o limitador não estoura nem inverte, e o que é baixo passa igual" {
    // Baixo: igual.
    try t.expectEqual(@as(i16, 1234), softLimit(1234));
    try t.expectEqual(@as(i16, -20000), softLimit(-20000));
    // Alto: perto do teto, nunca acima, e crescendo com a entrada.
    var last: i16 = 0;
    var v: f32 = 0;
    while (v < 200_000) : (v += 997) {
        const y = softLimit(v);
        try t.expect(y >= last);
        try t.expect(y <= 32767);
        try t.expect(softLimit(-v) == -y);
        last = y;
    }
    try t.expect(last > 32000);
    // Dois sons no máximo por cima de um microfone no máximo: nada passa de 32767.
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.start(try clip(gpa, 960, 32767), 2, 0, true);
    m.start(try clip(gpa, 960, 32767), 2, 1, true);
    var pcm: [frame_len]i16 = @splat(32767);
    try t.expect(m.mixFrame(&pcm, true, false, null, .{}));
    for (pcm) |x| try t.expect(x > 32000 and x <= 32767);
    // Negativos também.
    m.start(try clip(gpa, 960, -32768), 2, 0, true);
    @memset(&pcm, -32768);
    try t.expect(m.mixFrame(&pcm, true, false, null, .{}));
    for (pcm) |x| try t.expect(x < -32000 and x >= -32767);
}

test "mesa de som: um por vez ou por cima, o mais velho sai quando lota, parar tudo" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.start(try clip(gpa, 4800, 100), 1, 3, false);
    m.start(try clip(gpa, 4800, 100), 1, 5, false);
    // Sem "por cima": só o último.
    try t.expect(m.playingMask().eql(.{ .lo = 1 << 5 }));
    m.start(try clip(gpa, 4800, 100), 1, 7, true);
    try t.expect(m.playingMask().eql(.{ .lo = (1 << 5) | (1 << 7) }));
    var pcm: [frame_len]i16 = @splat(0);
    _ = m.mixFrame(&pcm, true, false, null, .{});
    try t.expectEqual(@as(i16, 200), pcm[0]);
    // Lotado: o primeiro a entrar sai.
    for (0..max_voices) |i| m.start(try clip(gpa, 4800, 1), 1, @intCast(10 + i), true);
    try t.expect(!m.playingMask().has(5));
    try t.expect(!m.playingMask().has(7));
    try t.expect(m.playingMask().has(10));
    m.stopAll();
    try t.expect(!m.active());
    var quiet: [4]f32 = @splat(1);
    try t.expect(!m.render(&quiet));
    try t.expectEqual(@as(f32, 0), quiet[0]);
}

test "mesa de som: parar um lugar só (a prévia) deixa os outros sons tocando" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.start(try clip(gpa, 4, 1000), 1, 2, false);
    m.start(try clip(gpa, 4, 500), 1, 127, true);
    try t.expect(m.playingMask().has(2) and m.playingMask().has(127));
    m.stopSlot(127);
    try t.expect(m.playingMask().eql(.{ .lo = 1 << 2 }));
    // Um lugar que não toca: nada muda.
    m.stopSlot(5);
    try t.expect(m.playingMask().eql(.{ .lo = 1 << 2 }));
    // Pelos bits: só os marcados param.
    m.start(try clip(gpa, 4, 300), 1, 9, true);
    m.stopMask(.{ .lo = (1 << 9) | (1 << 40) });
    try t.expect(m.playingMask().eql(.{ .lo = 1 << 2 }));
    m.stopMask(.zero);
    try t.expect(m.playingMask().eql(.{ .lo = 1 << 2 }));
    var out: [8]f32 = undefined;
    try t.expect(m.render(&out));
    try t.expectEqual(@as(f32, 1000), out[0]);
}

test "mesa de som: mudo para tudo e não mistura; sem voz, só o som sai" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.start(try clip(gpa, 960 * 5, 3000), 1, 0, false);
    // Mudo: o quadro fica como estava e os sons param.
    var pcm: [frame_len]i16 = @splat(777);
    try t.expect(!m.mixFrame(&pcm, true, true, null, .{}));
    for (pcm) |x| try t.expectEqual(@as(i16, 777), x);
    try t.expect(!m.active());
    // Sem voz (detecção de voz parada, tecla solta): o microfone não vai junto.
    m.start(try clip(gpa, 960 * 5, 3000), 1, 0, false);
    var mon: [frame_len]i16 = @splat(0);
    try t.expect(m.mixFrame(&pcm, false, false, &mon, .{}));
    for (pcm) |x| try t.expectEqual(@as(i16, 3000), x);
    // O "ouvir também" recebe só o som.
    for (mon) |x| try t.expectEqual(@as(i16, 3000), x);
    // Um som mais curto que o quadro: o resto é microfone puro.
    m.stopAll();
    m.start(try clip(gpa, 100, 500), 1, 0, false);
    @memset(&pcm, 10);
    try t.expect(m.mixFrame(&pcm, true, false, null, .{}));
    try t.expectEqual(@as(i16, 510), pcm[199]);
    try t.expectEqual(@as(i16, 10), pcm[200]);
}

test "mesa de som: o Parar tudo de antes não corta o primeiro som de uma thread nova" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    // A sessão já teve três "Parar tudo" e a thread dos sons acabou de subir: o primeiro
    // som dela toca (antes, a thread começava do zero e o cortava no mesmo passo).
    var p = Parada.desde(3);
    try t.expect(!m.parar(&p, 3));
    m.start(try clip(gpa, 4800, 100), 1, 4, false);
    try t.expect(!m.parar(&p, 3));
    try t.expect(m.playingMask().eql(.{ .lo = 1 << 4 }));
    // Um "Parar tudo" agora: para o que tocava; o som pedido depois dele toca.
    try t.expect(m.parar(&p, 4));
    try t.expect(!m.active());
    m.start(try clip(gpa, 4800, 100), 1, 5, false);
    try t.expect(!m.parar(&p, 4));
    try t.expect(m.playingMask().eql(.{ .lo = 1 << 5 }));
}

test "mesa de som: loop, velocidade/pitch, recorte, moveTo e metadados no KDL" {
    const gpa = t.allocator;
    // Recorte de PCM: 1 segundo (48000 quadros) cortado de 200ms a 700ms -> 500ms (24000 quadros).
    const full_pcm = try clip(gpa, 48_000, 1234);
    const cut_pcm = try trimPcm(gpa, full_pcm, 200, 700);
    defer gpa.free(cut_pcm);
    try t.expectEqual(@as(usize, 24_000 * channels), cut_pcm.len);

    // Loop: não acaba sozinho depois de passar do fim.
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.startEx(try clip(gpa, 100, 1000), 1, 80, false, true, true);
    var out: [frame_len]f32 = undefined;
    try t.expect(m.render(&out));
    try t.expect(m.active());
    try t.expect(m.playingMask().has(80));
    for (out) |x| try t.expectEqual(@as(f32, 1000), x);

    // Velocidade 2x: 960 quadros de som acabam em meio quadro de saída (480 quadros).
    m.stopAll();
    m.rate = 2.0;
    m.startEx(try clip(gpa, 960, 500), 1, 81, false, false, true);
    try t.expect(m.render(&out));
    try t.expect(!m.active());
    try t.expectEqual(@as(f32, 500), out[0]);
    try t.expectEqual(@as(f32, 0), out[frame_len - 1]);
    m.rate = 1;

    // moveTo e ida-e-volta dos campos novos no KDL.
    var cfg: Config = .{};
    const idx0 = cfg.add("Um", "um.mp3").?;
    _ = cfg.add("Dois", "dois.mp3").?;
    _ = cfg.add("Tres", "tres.mp3").?;
    cfg.sounds[idx0].favorite = true;
    cfg.sounds[idx0].color = 0xFF5588;
    cfg.sounds[idx0].setEmoji("🔥");
    cfg.sounds[idx0].setCat("Memes");
    cfg.sounds[idx0].ms = 5000;
    cfg.sounds[idx0].trim_start_ms = 500;
    cfg.sounds[idx0].trim_end_ms = 2500;
    try t.expectEqual(@as(u32, 2000), cfg.sounds[idx0].effectiveMs());
    cfg.moveTo(0, 2);
    try t.expectEqualStrings("Dois", cfg.sounds[0].name());
    try t.expectEqualStrings("Tres", cfg.sounds[1].name());
    try t.expectEqualStrings("Um", cfg.sounds[2].name());

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    try cfg.write(&buf, gpa);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), buf.items, null);
    var cfg2: Config = .{};
    for (nodes) |*n| _ = cfg2.applyNode(n);
    try t.expectEqual(@as(usize, 3), cfg2.n);
    const s2 = &cfg2.sounds[2];
    try t.expect(s2.favorite);
    try t.expectEqual(@as(u32, 0xFF5588), s2.color);
    try t.expectEqualStrings("🔥", s2.emoji());
    try t.expectEqualStrings("Memes", s2.cat());
    try t.expectEqual(@as(u32, 500), s2.trim_start_ms);
    try t.expectEqual(@as(u32, 2500), s2.trim_end_ms);
}

test "mesa de som: o volume para o microfone e o do ouvir também são separados" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.start(try clip(gpa, 960, 8000), 1, 0, false);
    var pcm: [frame_len]i16 = @splat(1000);
    var mon: [frame_len]i16 = @splat(0);
    try t.expect(m.mixFrame(&pcm, true, false, &mon, Ganhos.dePct(50, 25)));
    // Microfone 1000 + som 8000 × 50%; nos seus fones, só o som × 25%.
    for (pcm) |x| try t.expectEqual(@as(i16, 5000), x);
    for (mon) |x| try t.expectEqual(@as(i16, 2000), x);
    // Acima de 100% não passa (o reforço é o volume de cada som).
    try t.expectEqual(@as(f32, 1), pct(250));
    try t.expectEqual(@as(f32, 0), pct(0));
    var out: [2]i16 = undefined;
    toI16(&out, &.{ 30000, -30000 }, 0);
    try t.expectEqual(@as(i16, 0), out[0]);
}

test "mesa de som: quanto do som já tocou, pelo lugar dele" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    try t.expect(m.progresso(2) == null);
    m.start(try clip(gpa, 960 * 4, 100), 1, 2, false);
    try t.expectEqual(@as(f32, 0), m.progresso(2).?);
    var out: [frame_len]f32 = undefined;
    _ = m.render(&out);
    try t.expectApproxEqAbs(@as(f32, 0.25), m.progresso(2).?, 0.0001);
    // Um mais novo no mesmo lugar, por cima: vale o novo.
    m.start(try clip(gpa, 960 * 2, 100), 1, 2, true);
    try t.expectEqual(@as(f32, 0), m.progresso(2).?);
    _ = m.render(&out);
    try t.expectApproxEqAbs(@as(f32, 0.5), m.progresso(2).?, 0.0001);
    try t.expect(m.progresso(3) == null);
}

test "mesa de som: passa para 48 kHz estéreo (mono, estéreo, 6 canais, 44,1 e 22,05 kHz)" {
    const gpa = t.allocator;
    // 0,5 s de 440 Hz mono a 44,1 kHz: 24 000 quadros a 48 kHz, a mesma frequência.
    const n = 22050;
    const mono = try gpa.alloc(f32, n);
    defer gpa.free(mono);
    for (mono, 0..) |*x, i| x.* = 0.5 * @sin(2 * std.math.pi * 440 * @as(f32, @floatFromInt(i)) / 44100);
    const out = try toStereo48(gpa, mono, 1, 44100);
    defer gpa.free(out);
    try t.expectEqual(@as(usize, 24000 * 2), out.len);
    var zc: usize = 0;
    var i: usize = 2;
    while (i < out.len) : (i += 2) {
        if ((out[i - 2] < 0) != (out[i] < 0)) zc += 1;
        try t.expectEqual(out[i], out[i + 1]);
    }
    try t.expect(zc >= 430 and zc <= 450);
    // Estéreo continua estéreo, já a 48 kHz passa igual.
    const st = [_]f32{ 0.25, -0.25, 0.25, -0.25 };
    const o2 = try toStereo48(gpa, &st, 2, 48000);
    defer gpa.free(o2);
    try t.expectEqual(@as(usize, 4), o2.len);
    try t.expect(o2[0] > 8000 and o2[1] < -8000);
    // 6 canais: os pares à esquerda, os ímpares à direita.
    var six: [60]f32 = undefined;
    for (&six, 0..) |*x, k| x.* = if (k % 2 == 0) 0.5 else -0.5;
    const o6 = try toStereo48(gpa, &six, 6, 24000);
    defer gpa.free(o6);
    try t.expectEqual(@as(usize, 20 * 2), o6.len);
    try t.expect(o6[0] > 16000 and o6[1] < -16000);
    try t.expectError(error.Empty, toStereo48(gpa, &.{}, 2, 48000));
}

test "mesa de som: a velocidade vale na hora, também para o som que já toca; a prévia não segue" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    // 4 quadros de 20 ms de som; o primeiro bloco a 1x anda um quadro (25%).
    m.startEx(try clip(gpa, 960 * 4, 100), 1, 3, true, false, true);
    // A prévia (sem `fx`) no mesmo mixer.
    m.start(try clip(gpa, 960 * 4, 100), 1, 127, true);
    var out: [frame_len]f32 = undefined;
    _ = m.render(&out);
    try t.expectApproxEqAbs(@as(f32, 0.25), m.progresso(3).?, 0.0001);
    // A pessoa mexe na velocidade com o som tocando: o próximo bloco já anda o dobro.
    m.rate = 2;
    _ = m.render(&out);
    try t.expectApproxEqAbs(@as(f32, 0.75), m.progresso(3).?, 0.0001);
    try t.expectApproxEqAbs(@as(f32, 0.5), m.progresso(127).?, 0.0001);
    // E volta para 1x no meio (a posição com fração vira cópia direta sem pular nada).
    m.rate = 1;
    _ = m.render(&out);
    try t.expect(!m.playingMask().has(3));
    try t.expectApproxEqAbs(@as(f32, 0.75), m.progresso(127).?, 0.0001);
    // Fora da faixa: preso entre 0,5 e 2.
    m.rate = 9;
    m.startEx(try clip(gpa, 960 * 4, 100), 1, 4, true, false, true);
    _ = m.render(&out);
    try t.expectApproxEqAbs(@as(f32, 0.5), m.progresso(4).?, 0.0001);
}

test "mesa de som: um loop não se empilha com ele mesmo, nem com um por cima do outro" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    // O mesmo som em loop pedido oito vezes, com "um por cima do outro": uma voz só.
    for (0..max_voices) |_| m.startEx(try clip(gpa, 480, 1000), 1, 7, true, true, true);
    var n: usize = 0;
    for (m.voices) |v| if (v != null) {
        n += 1;
    };
    try t.expectEqual(@as(usize, 1), n);
    try t.expect(m.loopingMask().eql(.{ .lo = 1 << 7 }));
    // Outro som por cima, sem loop: toca junto, e não aparece como loop.
    m.startEx(try clip(gpa, 480, 1000), 1, 9, true, false, true);
    try t.expect(m.playingMask().eql(.{ .lo = (1 << 7) | (1 << 9) }));
    try t.expect(m.loopingMask().eql(.{ .lo = 1 << 7 }));
    // O mesmo som sem loop, de novo: esse sim se empilha (como sempre foi).
    m.startEx(try clip(gpa, 480, 1000), 1, 9, true, false, true);
    var out: [frame_len]f32 = undefined;
    _ = m.render(&out);
    // 1000 do loop + 2 × 1000 do outro, nos primeiros 480 quadros.
    try t.expectEqual(@as(f32, 3000), out[0]);
    // Depois do fim dos dois curtos, só o loop continua (ele volta ao começo).
    try t.expectEqual(@as(f32, 1000), out[frame_len - 1]);
    try t.expect(m.loopingMask().eql(.{ .lo = 1 << 7 }));
    try t.expect(!m.playingMask().has(9));
}

test "mesa de som: o trecho que toca (recorte) e a duração do arquivo inteiro" {
    // A janela: o pedido, o fim 0 (até o fim) e o recorte que não cabe (o som inteiro).
    try t.expectEqual(Faixa{ .a = 200, .b = 700 }, janela(1000, 200, 700));
    try t.expectEqual(Faixa{ .a = 200, .b = 1000 }, janela(1000, 200, 0));
    try t.expectEqual(Faixa{ .a = 200, .b = 1000 }, janela(1000, 200, 5000));
    try t.expectEqual(Faixa{ .a = 0, .b = 1000 }, janela(1000, 1500, 0));
    try t.expectEqual(Faixa{ .a = 600, .b = 1000 }, janela(1000, 600, 300));
    const gpa = t.allocator;
    // WAV mono de 8 kHz, 0,25 s: os 2000 valores 0..1999. O trecho de 100 a 200 ms são as
    // amostras 800..1599, a 48 kHz (6 vezes mais quadros), e a duração continua 250 ms.
    var src: [2000]i16 = undefined;
    for (&src, 0..) |*x, i| x.* = @intCast(i);
    const wav = try arq.writeWav16(gpa, 1, 8000, &src);
    defer gpa.free(wav);
    const tr = try decodeTrecho(gpa, wav, max_ms, 100, 200, NoOpus);
    defer gpa.free(tr.pcm);
    try t.expectEqual(@as(u32, 250), tr.total_ms);
    try t.expectEqual(@as(usize, 4800 * 2), tr.pcm.len);
    // O primeiro quadro é a amostra 800 (16 bits → float → 16 bits: igual ou ±1).
    try t.expect(@abs(@as(i32, tr.pcm[0]) - 800) <= 1);
    try t.expectEqual(tr.pcm[0], tr.pcm[1]);
    // O MP3 da demonstração (4 s): o trecho de 1 a 1,5 s, e a duração do arquivo inteiro.
    const mp = try decodeTrecho(gpa, pcm_dec.demo_mp3, max_ms, 1000, 1500, NoOpus);
    defer gpa.free(mp.pcm);
    try t.expect(mp.total_ms > 3900 and mp.total_ms < 4100);
    try t.expect(mp.pcm.len >= 23_900 * 2 and mp.pcm.len <= 24_100 * 2);
    // O teto continua sendo do arquivo inteiro, mesmo pedindo só um pedaço.
    try t.expectError(error.TooLong, decodeTrecho(gpa, pcm_dec.demo_mp3, 1000, 0, 500, NoOpus));
}

test "mesa de som: o lugar fixo de cada som não muda ao tirar ou mover, e o editor acha o som por ele" {
    var c: Config = .{};
    _ = c.add("A", "a.mp3").?;
    _ = c.add("B", "b.mp3").?;
    _ = c.add("C", "c.mp3").?;
    try t.expectEqual(@as(u8, 0), c.sounds[0].id);
    try t.expectEqual(@as(u8, 2), c.sounds[2].id);
    const b_id = c.sounds[1].id;
    // O editor estava aberto em B (lugar 1); tirar A (antes dele) leva B para a posição 0,
    // e a posição 1 passa a ser C: gravar vai para B, não para C.
    c.remove(0);
    try t.expect(c.editar(b_id, " Bê ", "🔥", "Memes"));
    try t.expectEqualStrings("Bê", c.sounds[0].name());
    try t.expectEqualStrings("C", c.sounds[1].name());
    try t.expectEqual(@as(usize, 0), c.sounds[1].emoji_len);
    try t.expectEqual(@as(usize, 0), c.sounds[1].cat_len);
    // Mover também não muda o lugar fixo.
    c.moveTo(1, 0);
    try t.expectEqualStrings("C", c.sounds[0].name());
    try t.expectEqual(@as(?usize, 1), c.indexOf(b_id));
    try t.expect(c.editar(b_id, "B3", "", ""));
    try t.expectEqualStrings("B3", c.sounds[1].name());
    try t.expectEqualStrings("C", c.sounds[0].name());
    // O som do editor saiu: nada é gravado em ninguém.
    c.remove(c.indexOf(b_id).?);
    try t.expect(!c.editar(b_id, "Outro", "", ""));
    try t.expectEqualStrings("C", c.sounds[0].name());
    // Um som novo pega o primeiro lugar livre (o de A, que saiu).
    const d = c.add("D", "d.mp3").?;
    try t.expectEqual(@as(u8, 0), c.sounds[d].id);
    try t.expectEqual(@as(?usize, d), c.indexOf(0));
    try t.expect(c.indexOf(99) == null);
}

test "mesa de som: lugar fixo, loop e endereço da busca no settings.kdl; listas de antes ganham lugar" {
    const gpa = t.allocator;
    var c: Config = .{};
    _ = c.add("A", "a.mp3").?;
    _ = c.add("B", "b.mp3").?;
    _ = c.add("C", "c.mp3").?;
    c.remove(0);
    c.sounds[1].loop = true;
    c.sounds[0].setSrc("https://www.myinstants.com/media/sounds/b.mp3");
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try c.write(&out, gpa);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Config = .{};
    for (nodes) |*n| _ = back.applyNode(n);
    try t.expectEqual(@as(usize, 2), back.n);
    // Os lugares de antes (1 e 2), não os primeiros livres.
    try t.expectEqual(@as(u8, 1), back.sounds[0].id);
    try t.expectEqual(@as(u8, 2), back.sounds[1].id);
    try t.expect(back.sounds[1].loop and !back.sounds[0].loop);
    try t.expectEqual(@as(?usize, 0), back.findSrc("https://www.myinstants.com/media/sounds/b.mp3"));
    try t.expect(back.findSrc("https://www.myinstants.com/media/sounds/x.mp3") == null);
    try t.expect(back.findSrc("") == null);
    // Uma lista de antes do `id`: os lugares na ordem; um repetido ou fora da faixa ganha
    // o primeiro livre.
    const old = try kdl.parse(arena.allocator(),
        \\soundboard-sound "x" file="x.wav"
        \\soundboard-sound "y" file="y.wav"
        \\soundboard-sound "z" file="z.wav" id=0
        \\soundboard-sound "w" file="w.wav" id=500
        \\soundboard-sound "v" file="v.wav" id=7
        \\
    , null);
    var mig: Config = .{};
    for (old) |*n| _ = mig.applyNode(n);
    try t.expectEqual(@as(u8, 0), mig.sounds[0].id);
    try t.expectEqual(@as(u8, 1), mig.sounds[1].id);
    try t.expectEqual(@as(u8, 2), mig.sounds[2].id);
    try t.expectEqual(@as(u8, 3), mig.sounds[3].id);
    try t.expectEqual(@as(u8, 7), mig.sounds[4].id);
    // Um endereço longo demais não fica pela metade.
    var s: Sound = .{};
    const long: [src_max + 1]u8 = @splat('a');
    s.setSrc(&long);
    try t.expectEqual(@as(u16, 0), s.src_len);
}

test "mesa de som: a mesma categoria sem diferença de maiúsculas e acentos, em qualquer escrita" {
    try t.expect(mesmaCategoria("Memes", "memes"));
    try t.expect(mesmaCategoria("MÚSICA", "musica"));
    try t.expect(mesmaCategoria("ÁUDIOS", "áudios"));
    try t.expect(mesmaCategoria("МЕМЫ", "мемы"));
    try t.expect(!mesmaCategoria("Memes", "Games"));
    try t.expect(!mesmaCategoria("Meme", "Memes"));
}

const NoOpus = struct {
    fn init(_: u8) ?NoOpus {
        return null;
    }
    pub fn decode(_: *NoOpus, _: []const u8, _: []i16) ?usize {
        return null;
    }
    fn deinit(_: *NoOpus) void {}
};

test "mesa de som: WAV e MP3 decodificam para 48 kHz estéreo; o resto é recusado com o motivo" {
    const gpa = t.allocator;
    // WAV mono de 8 kHz, 0,25 s.
    var src: [2000]i16 = undefined;
    for (&src, 0..) |*x, i| x.* = @intCast(@as(i32, @intCast(i % 200)) * 50 - 5000);
    const wav = try arq.writeWav16(gpa, 1, 8000, &src);
    defer gpa.free(wav);
    try t.expectEqual(Format.wav, sniff(wav).?);
    const w = try decodeBytes(gpa, wav, max_ms, NoOpus);
    defer gpa.free(w);
    try t.expectEqual(@as(usize, 12000 * 2), w.len);
    // O MP3 da demonstração: 4 s mono a 22 050 Hz.
    try t.expectEqual(Format.mp3, sniff(pcm_dec.demo_mp3).?);
    const mp3 = try decodeBytes(gpa, pcm_dec.demo_mp3, max_ms, NoOpus);
    defer gpa.free(mp3);
    try t.expect(mp3.len > 48000 * 2 * 39 / 10 and mp3.len < 48000 * 2 * 41 / 10);
    // Longo demais para o teto pedido.
    try t.expectError(error.TooLong, decodeBytes(gpa, pcm_dec.demo_mp3, 1000, NoOpus));
    // A conferência de quando entra na lista: a duração, sem decodificar tudo.
    try t.expectEqual(@as(u32, 250), try check(gpa, wav, max_ms));
    const mp3_ms = try check(gpa, pcm_dec.demo_mp3, max_ms);
    try t.expect(mp3_ms > 3900 and mp3_ms < 4100);
    try t.expectError(error.TooLong, check(gpa, pcm_dec.demo_mp3, 1000));
    try t.expectError(error.Unsupported, check(gpa, "texto", max_ms));
    // Texto, vazio, cortado.
    try t.expectError(error.Unsupported, decodeBytes(gpa, "isto não é som", max_ms, NoOpus));
    try t.expectError(error.Unsupported, decodeBytes(gpa, "", max_ms, NoOpus));
    try t.expectError(error.Corrupt, decodeBytes(gpa, wav[0..20], max_ms, NoOpus));
    // Grande demais: recusado antes de olhar dentro.
    const big = try gpa.alloc(u8, max_bytes + 1);
    defer gpa.free(big);
    @memset(big, 0);
    @memcpy(big[0..wav.len], wav);
    try t.expectError(error.TooBig, decodeBytes(gpa, big, max_ms, NoOpus));
}

test "mesa de som: a lista vai e volta pelo settings.kdl, com nome, volume e atalho" {
    const gpa = t.allocator;
    var c: Config = .{};
    _ = c.add("Buzina \"alta\"", "buzina.mp3").?;
    const b = c.add("  Risada  ", "risada.ogg").?;
    c.sounds[b].volume = 35;
    c.sounds[b].key = comb.Combinacao.parse("Ctrl+Shift+1");
    c.sounds[b].ms = 2345;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try c.write(&out, gpa);
    // Linhas de outras versões ou editadas à mão: caminho no arquivo, atalho que
    // dispara ao digitar, atalho repetido, volume fora da faixa e sem nome.
    try out.appendSlice(gpa,
        \\soundboard-sound "fora" file="../../etc/passwd"
        \\soundboard-sound "letra" file="x.wav" key="Q" volume=900 ms=999999
        \\soundboard-sound "repetido" file="y.wav" key="Ctrl+Shift+1"
        \\soundboard-sound file="Sem nome.wav"
        \\
    );
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Config = .{};
    for (nodes) |*n| try t.expect(back.applyNode(n));
    try t.expectEqual(@as(usize, 5), back.n);
    try t.expectEqualStrings("Buzina \"alta\"", back.sounds[0].name());
    try t.expectEqualStrings("buzina.mp3", back.sounds[0].file());
    try t.expectEqual(@as(u8, 100), back.sounds[0].volume);
    try t.expect(back.sounds[0].key == null);
    try t.expectEqualStrings("Risada", back.sounds[1].name());
    try t.expectEqual(@as(u8, 35), back.sounds[1].volume);
    try t.expectEqual(@as(u32, 2345), back.sounds[1].ms);
    try t.expectEqual(@as(u32, 0), back.sounds[0].ms);
    try t.expect(back.sounds[1].key.?.eql(comb.Combinacao.parse("Ctrl+Shift+1").?));
    try t.expectEqualStrings("letra", back.sounds[2].name());
    try t.expect(back.sounds[2].key == null);
    try t.expectEqual(@as(u8, 200), back.sounds[2].volume);
    try t.expectEqual(max_ms, back.sounds[2].ms);
    try t.expect(back.sounds[3].key == null);
    try t.expectEqualStrings("Sem nome", back.sounds[4].name());
    try t.expect(!back.dirty);
    // Não é nosso.
    const other = try kdl.parse(arena.allocator(), "voice-volume \"1\" 0.5", null);
    try t.expect(!back.applyNode(&other[0]));
}

test "mesa de som: achar pelo nome, nomes de cópia e de exibição" {
    var c: Config = .{};
    _ = c.add("Buzina", "buzina.mp3");
    _ = c.add("Buzina longa", "buzina-2.mp3");
    _ = c.add("Risada", "risada.ogg");
    try t.expectEqual(@as(?usize, 0), c.find("buzina"));
    try t.expectEqual(@as(?usize, 1), c.find("BUZINA LONGA"));
    try t.expectEqual(@as(?usize, 2), c.find("ris"));
    // Dois começam com "b" e nenhum se chama "b".
    try t.expect(c.find("b") == null);
    try t.expect(c.find("") == null);
    try t.expect(c.find("tambor") == null);
    var buf: [file_max]u8 = undefined;
    try t.expectEqualStrings("buzina-3.mp3", copyName(&buf, "/home/x/buzina.mp3", &c));
    try t.expectEqualStrings("risada-2.ogg", copyName(&buf, "C:\\Sons\\risada.ogg", &c));
    try t.expectEqualStrings("a_b_.wav", copyName(&buf, "/x/a:b?.wav", &c));
    try t.expectEqualStrings("oculto", copyName(&buf, "/x/..oculto", &c));
    try t.expect(safeName("buzina.mp3"));
    try t.expect(!safeName("../x.mp3"));
    try t.expect(!safeName("a/b.mp3"));
    try t.expect(!safeName(".x"));
    var nb: [name_max]u8 = undefined;
    try t.expectEqualStrings("Buzina alta", displayName(&nb, "/home/a/Buzina alta.mp3"));
    try t.expectEqualStrings(".bashrc", displayName(&nb, ".bashrc"));
    // Mover e tirar.
    c.move(0, 1);
    try t.expectEqualStrings("Buzina longa", c.sounds[0].name());
    c.move(0, -1);
    try t.expectEqualStrings("Buzina longa", c.sounds[0].name());
    c.remove(0);
    try t.expectEqual(@as(usize, 2), c.n);
    try t.expectEqualStrings("Buzina", c.sounds[0].name());
}

test "mesa de som: pastas com cor, vazias também, vão e voltam; as categorias de antes viram pastas" {
    const gpa = t.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var c: Config = .{};
    _ = c.add("A", "a.mp3").?;
    _ = c.add("B", "b.mp3").?;
    _ = c.add("C", "c.mp3").?;
    const memes = c.garantirPasta("  Memes ").?;
    try t.expectEqual(memes, c.garantirPasta("MEMES").?);
    try t.expect(c.garantirPasta("   ") == null);
    c.pastas[memes].cor = 0x3498DB;
    _ = c.garantirPasta("Vazia").?;
    var ids: Mask = .{};
    ids.set(0);
    ids.set(2);
    c.porNaPasta(ids, memes);
    try t.expectEqualStrings("Memes", c.sounds[0].cat());
    try t.expectEqualStrings("", c.sounds[1].cat());
    // Nome de outra pasta não; o novo leva os sons junto.
    try t.expect(!c.renomearPasta(memes, "vazia"));
    try t.expect(c.renomearPasta(memes, "Zoeira"));
    try t.expectEqualStrings("Zoeira", c.sounds[2].cat());

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try c.write(&out, gpa);
    var back: Config = .{};
    for (try kdl.parse(arena.allocator(), out.items, null)) |*n| try t.expect(back.applyNode(n));
    try t.expect(!back.dirty);
    try t.expectEqual(@as(usize, 2), back.n_pastas);
    try t.expectEqual(@as(u32, 0x3498DB), back.pastas[0].cor);
    try t.expectEqualStrings("Vazia", back.pastas[1].nome());
    back.removerPasta(0);
    try t.expectEqual(@as(usize, 3), back.n);
    try t.expectEqualStrings("", back.sounds[0].cat());

    // Uma lista de antes: só `cat=` no som.
    var velha: Config = .{};
    for (try kdl.parse(arena.allocator(), "soundboard-sound \"x\" file=\"x.mp3\" cat=\"Música\"\nsoundboard-sound \"y\" file=\"y.mp3\" cat=\"musica\"\n", null)) |*n| _ = velha.applyNode(n);
    try t.expectEqual(@as(usize, 1), velha.n_pastas);
    try t.expectEqualStrings("Música", velha.pastas[0].nome());
    try t.expect(velha.naPasta(&velha.sounds[1], 0));
}

test "mesa de som: os ajustes, o modo e o uso de cada som vão e voltam; número absurdo fica no limite" {
    const gpa = t.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var c: Config = .{};
    _ = c.add("A", "a.mp3").?;
    const aj: efeitos.Ajustes = .{ .igualar = true, .vel = 130, .tom = -4, .efeito = .caverna, .fade_in_ms = 200, .fade_out_ms = 900 };
    c.sounds[0].aj = aj;
    c.sounds[0].toque = .segurar;
    c.sounds[0].vezes = 12;
    c.sounds[0].ultima = 1_790_000_000;
    c.sounds[0].ms = 2600;
    try t.expectEqual(@as(u32, 2000 + 1600), c.sounds[0].tocaMs());
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try c.write(&out, gpa);
    var back: Config = .{};
    for (try kdl.parse(arena.allocator(), out.items, null)) |*n| _ = back.applyNode(n);
    try t.expectEqual(aj, back.sounds[0].aj);
    try t.expectEqual(Toque.segurar, back.sounds[0].toque);
    try t.expectEqual(@as(u32, 12), back.sounds[0].vezes);
    try t.expectEqual(@as(i64, 1_790_000_000), back.sounds[0].ultima);
    // Um som sem nada disso não ganha nenhuma propriedade nova na linha.
    out.clearRetainingCapacity();
    var simples: Config = .{};
    _ = simples.add("A", "a.mp3").?;
    try simples.write(&out, gpa);
    try t.expectEqualStrings("soundboard-sound \"A\" file=\"a.mp3\" id=0 volume=100\n", out.items);

    var mau: Config = .{};
    for (try kdl.parse(arena.allocator(), "soundboard-sound \"x\" file=\"x.mp3\" speed=99999 pitch=-300 effect=\"nada\" fade_in=1e30 press=\"?\" plays=-5 last=1e300\n", null)) |*n| _ = mau.applyNode(n);
    const s = &mau.sounds[0];
    try t.expectEqual(efeitos.vel_max, s.aj.vel);
    try t.expectEqual(-efeitos.tom_max, s.aj.tom);
    try t.expectEqual(efeitos.Efeito.nenhum, s.aj.efeito);
    try t.expectEqual(efeitos.fade_max, s.aj.fade_in_ms);
    try t.expectEqual(Toque.mesa, s.toque);
    try t.expectEqual(@as(u32, 0), s.vezes);
}

test "mesa de som: na fila, um som espera o outro acabar, na ordem; o que repete dá a vez" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    var q: [frame_len]f32 = undefined;
    m.tocar(try clip(gpa, 960 * 2, 100), .{ .slot = 1, .fila = true, .loop = true });
    // A prévia toca à parte: não segura a fila nem é cortada por ela.
    m.tocar(try clip(gpa, 960 * 40, 7), .{ .slot = slot_previa, .overlap = true });
    try t.expect(m.render(&q));
    try t.expectEqual(@as(f32, 107), q[0]);
    m.tocar(try clip(gpa, 960, 200), .{ .slot = 2, .fila = true });
    m.tocar(try clip(gpa, 960, 300), .{ .slot = 3, .fila = true });
    try t.expect(m.filaMask().has(2) and m.filaMask().has(3));
    try t.expect(!m.playingMask().has(2) and m.progresso(2) == null);
    // O loop acaba a volta (mais um quadro) e sai.
    const quer = [_]f32{ 107, 207, 307, 7 };
    for (quer) |v| {
        try t.expect(m.render(&q));
        try t.expectEqual(v, q[0]);
        try t.expectEqual(v, q[frame_len - 1]);
    }
    try t.expect(!m.filaMask().any());
    // Cheia: o novo é que não entra.
    for (0..max_voices + 3) |i| m.tocar(try clip(gpa, 960 * 3, 1), .{ .slot = @intCast(i), .fila = true });
    try t.expect(m.playingMask().any() or m.filaMask().has(0));
    try t.expect(!m.filaMask().has(max_voices));
    // Parar um que espera tira ele da fila.
    var um: Mask = .{};
    um.set(4);
    m.stopMask(um);
    try t.expect(!m.filaMask().has(4));
}

test "mesa de som: recomeçar só corta o mesmo som" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    var q: [frame_len]f32 = undefined;
    m.tocar(try clip(gpa, 9600, 100), .{ .slot = 1, .overlap = true });
    m.tocar(try clip(gpa, 9600, 10), .{ .slot = 2, .overlap = true });
    _ = m.render(&q);
    m.tocar(try clip(gpa, 9600, 100), .{ .slot = 1, .overlap = true, .recomeca = true });
    try t.expectEqual(@as(f32, 0), m.progresso(1).?);
    try t.expect(m.progresso(2).? > 0);
    _ = m.render(&q);
    try t.expectEqual(@as(f32, 110), q[0]);
}

test "mesa de som: o microfone abaixa enquanto o som toca e volta sem degrau" {
    const gpa = t.allocator;
    var m = Mixer.init(gpa);
    defer m.deinit();
    m.duck = 0.25;
    m.start(try clip(gpa, 960 * 10, 0), 1, 0, false);
    var antes: i32 = 10_000;
    var maior: i32 = 0;
    for (0..30) |k| {
        var pcm: [frame_len]i16 = @splat(10_000);
        const som = m.mixFrame(&pcm, true, false, null, .{});
        try t.expectEqual(k < 10, som);
        for (0..960) |i| {
            maior = @max(maior, @as(i32, @intCast(@abs(@as(i32, pcm[i * 2]) - antes))));
            antes = pcm[i * 2];
        }
        if (k == 5) try t.expectEqual(@as(i32, 2500), antes);
    }
    try t.expect(maior <= 4);
    try t.expectEqual(@as(i32, 10_000), antes);
    try t.expectEqual(@as(f32, 1), m.mic_g);
    // Sem a opção, nada muda.
    m.duck = 1;
    m.start(try clip(gpa, 960, 0), 1, 0, false);
    var pcm: [frame_len]i16 = @splat(123);
    _ = m.mixFrame(&pcm, true, false, null, .{});
    for (pcm) |x| try t.expectEqual(@as(i16, 123), x);
}

test "mesa de som: a forma de onda acompanha o som, também num curto e num mudo" {
    const gpa = t.allocator;
    const p = try clip(gpa, 1000, 0);
    defer gpa.free(p);
    for (500..1000) |i| p[i * 2] = -2000;
    p[999 * 2] = -32768;
    var o: [100]u8 = undefined;
    picos(p, &o);
    try t.expectEqual(@as(u8, 0), o[49]);
    try t.expectEqual(@as(u8, 15), o[50]);
    try t.expectEqual(@as(u8, 255), o[99]);
    picos(p[0..6], &o);
    try t.expectEqual(@as(u8, 0), o[0]);
    picos(&.{}, &o);
    var curto = [_]i16{ 5, 5, 0, 0 };
    picos(&curto, &o);
    try t.expectEqual(@as(u8, 255), o[0]);
    try t.expectEqual(@as(u8, 0), o[99]);
}

test "mesa de som: uma seleção solta em cima de um som vai junta e na ordem" {
    var c: Config = .{};
    for ("ABCDEF") |ch| _ = c.add(&.{ch}, "a.mp3").?;
    var ids: Mask = .{};
    ids.set(0); // A
    ids.set(2); // C
    const Ver = struct {
        fn f(cfg: *const Config, quer: []const u8) !void {
            for (quer, cfg.constSlice()) |q, *s| try t.expectEqual(q, s.name()[0]);
        }
    };
    c.moverIds(ids, 4); // em E: descendo, depois dele
    try Ver.f(&c, "BDEACF");
    c.moverIds(ids, 1); // em B: subindo, antes dele
    try Ver.f(&c, "ACBDEF");
    c.moverIds(ids, 2); // em cima de um deles mesmo: nada
    try Ver.f(&c, "ACBDEF");
}
