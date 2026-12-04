//! Mesa de som: os sons da pessoa, tocados para dentro do microfone na call. Aqui
//! só o que não depende de SDL nem de rede (testado em `zig build test`):
//!
//!   - a lista (nome, arquivo copiado, volume e atalho de cada som) e como ela vai e
//!     volta pelo settings.kdl: `soundboard-sound "buzina" file="buzina.mp3" volume=80
//!     key="Ctrl+1"`. É da pessoa, não da conta: vale para todas as contas;
//!   - a decodificação (WAV e MP3 pelo dr_libs de core/audio_pcm.zig, Ogg Opus por
//!     core/som_arquivo.zig com a libopus de quem chama) para 48 kHz estéreo de 16 bits,
//!     sempre fora da thread de áudio;
//!   - o mixer: cada som tocando é uma voz com o seu ganho; a cada quadro de 20 ms ele
//!     soma as vozes e põe por cima do microfone já tratado (o supressor de ruído não
//!     come o som), com um limitador suave em vez de estourar. Um som por vez, ou vários
//!     juntos com a opção. Mudo (por você ou pelo servidor) para tudo: nada sai.
//!
//! Quem usa: net/mesa_audio.zig (a fila e a decodificação), net/voice.zig (o quadro da
//! call), net/voz_audio.zig (fora da call, só para você ouvir) e ui/mesa_som.zig.
const std = @import("std");
const kdl = @import("../theme/kdl.zig");
const comb = @import("combinacao.zig");
const arq = @import("som_arquivo.zig");
const pcm_dec = @import("audio_pcm.zig");
const quoted = @import("filtros.zig").quoted;

pub const rate: u32 = 48_000;
pub const channels = 2;
/// Um quadro da call: 20 ms, intercalado.
pub const frame_len = 960 * channels;
/// Sons na lista.
pub const max_sounds = 48;
/// Teto do arquivo e da duração (decodificado: 60 s ocupam uns 11 MB enquanto tocam).
pub const max_bytes: usize = 10 << 20;
pub const max_ms: u32 = 60_000;
/// Sons tocando ao mesmo tempo (com "tocar por cima"); passou, o mais velho para.
pub const max_voices = 8;
pub const name_max = 64;
pub const file_max = 96;

// --- A lista -------------------------------------------------------------------------

pub const Sound = struct {
    name_buf: [name_max]u8 = undefined,
    name_len: u8 = 0,
    file_buf: [file_max]u8 = undefined,
    file_len: u8 = 0,
    /// 0..200 (%; 100 = como o arquivo é).
    volume: u8 = 100,
    /// Atalho dentro da janela (com Ctrl ou Alt, ou uma tecla F: ver `comb.usable`).
    key: ?comb.Combinacao = null,
    /// A duração, em ms (0: ainda não se sabe; quem toca descobre e a interface guarda).
    ms: u32 = 0,

    pub fn name(s: *const Sound) []const u8 {
        return s.name_buf[0..s.name_len];
    }

    pub fn file(s: *const Sound) []const u8 {
        return s.file_buf[0..s.file_len];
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
    /// Mudou desde a última gravação (quem grava zera).
    dirty: bool = false,

    pub fn slice(c: *Config) []Sound {
        return c.sounds[0..c.n];
    }

    pub fn constSlice(c: *const Config) []const Sound {
        return c.sounds[0..c.n];
    }

    /// Um som novo no fim. null: a lista está cheia.
    pub fn add(c: *Config, name_in: []const u8, file_in: []const u8) ?usize {
        if (c.n == max_sounds) return null;
        c.sounds[c.n] = .{};
        c.sounds[c.n].setName(name_in);
        c.sounds[c.n].setFile(file_in);
        c.n += 1;
        c.dirty = true;
        return c.n - 1;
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
        for (c.constSlice()) |*s| {
            try out.appendSlice(gpa, "soundboard-sound ");
            try quoted(out, gpa, s.name());
            try out.appendSlice(gpa, " file=");
            try quoted(out, gpa, s.file());
            try out.print(gpa, " volume={d}", .{s.volume});
            if (s.ms > 0) try out.print(gpa, " ms={d}", .{s.ms});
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
        if (!std.mem.eql(u8, n.name, "soundboard-sound")) return false;
        const file_name = n.str("file") orelse return true;
        if (!safeName(file_name) or c.n == max_sounds) return true;
        const name_in = if (n.arg(0)) |a| a.asString() orelse "" else "";
        var nb: [name_max]u8 = undefined;
        const i = c.add(if (name_in.len > 0) name_in else displayName(&nb, file_name), file_name) orelse return true;
        const s = &c.sounds[i];
        if (n.num("volume")) |v| s.volume = @intFromFloat(std.math.clamp(@round(v), 0, 200));
        if (n.num("ms")) |v| s.ms = @intFromFloat(std.math.clamp(@round(v), 0, max_ms));
        if (n.str("key")) |k| if (comb.Combinacao.parse(k)) |cb| if (cb.usable() and c.keyOwner(cb, i) == null) {
            s.key = cb;
        };
        c.dirty = false;
        return true;
    }
};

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
/// (vira "_"), sem ponto no começo e curto; se `taken` já tem um igual, ganha "-2",
/// "-3"… antes da extensão.
pub fn copyName(buf: []u8, src_path: []const u8, taken: *const Config) []const u8 {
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

/// O arquivo inteiro a 48 kHz estéreo. `Opus`: um tipo com `init(canais) ?Opus`,
/// `decode(pacote, pcm) ?usize` e `deinit()` (a libopus no app, um falso nos testes).
pub fn decodeBytes(gpa: std.mem.Allocator, b: []const u8, limit_ms: u32, comptime Opus: type) Error![]i16 {
    if (b.len > max_bytes) return error.TooBig;
    switch (sniff(b) orelse return error.Unsupported) {
        .wav => {
            var w = pcm_dec.Wav.open(b) orelse return error.Corrupt;
            defer w.close();
            return readAll(gpa, &w, limit_ms);
        },
        .mp3 => {
            var m = pcm_dec.Mp3.open(b) orelse return error.Corrupt;
            defer m.close();
            return readAll(gpa, &m, limit_ms);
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
            return arq.decodeOgg(gpa, b, &s, &dec) catch |e| switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.Corrupt,
            };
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

/// Um som tocando: o PCM (48 kHz estéreo, do mixer, que solta no fim), onde está e o
/// ganho. `slot` é o lugar dele na lista quando começou (a interface acende o botão).
pub const Voice = struct {
    pcm: []i16,
    pos: usize = 0,
    gain: f32 = 1,
    slot: u8 = 0,
    seq: u32 = 0,
};

pub const Mixer = struct {
    gpa: std.mem.Allocator,
    voices: [max_voices]?Voice = @splat(null),
    seq: u32 = 0,

    pub fn init(gpa: std.mem.Allocator) Mixer {
        return .{ .gpa = gpa };
    }

    pub fn deinit(m: *Mixer) void {
        m.stopAll();
    }

    /// Começa a tocar `pcm` (o mixer fica com ele). Sem `overlap`, o que tocava para.
    pub fn start(m: *Mixer, pcm: []i16, gain: f32, slot: u8, overlap: bool) void {
        if (!overlap) m.stopAll();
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
        m.voices[i] = .{ .pcm = pcm, .gain = std.math.clamp(gain, 0, 2), .slot = slot, .seq = m.seq };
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
        for (m.voices) |v| if (v) |x| if (x.slot == slot) {
            if (best == null or x.seq > best.?.seq) best = x;
        };
        const b = best orelse return null;
        if (b.pcm.len == 0) return 1;
        return @as(f32, @floatFromInt(b.pos)) / @as(f32, @floatFromInt(b.pcm.len));
    }

    /// Para só o que toca no lugar `slot` (a prévia de Buscar sons: ui/sons_busca_ui.zig).
    pub fn stopSlot(m: *Mixer, slot: u8) void {
        for (0..max_voices) |i| if (m.voices[i]) |v| if (v.slot == slot) m.drop(i);
    }

    /// Para o que toca nos lugares com o bit ligado em `mask` (o botão de parar de um som).
    pub fn stopMask(m: *Mixer, mask: u64) void {
        if (mask == 0) return;
        for (0..max_voices) |i| if (m.voices[i]) |v| if (v.slot < 64 and mask & (@as(u64, 1) << @intCast(v.slot)) != 0) m.drop(i);
    }

    pub fn active(m: *const Mixer) bool {
        for (m.voices) |v| if (v != null) return true;
        return false;
    }

    /// Um bit por som tocando (o lugar dele na lista).
    pub fn playingMask(m: *const Mixer) u64 {
        var mask: u64 = 0;
        for (m.voices) |v| if (v) |x| if (x.slot < 64) {
            mask |= @as(u64, 1) << @intCast(x.slot);
        };
        return mask;
    }

    /// Soma o próximo pedaço de cada voz em `out` (zerado antes) e anda; quem acabou
    /// sai. false: nada tocando (e `out` em silêncio).
    pub fn render(m: *Mixer, out: []f32) bool {
        @memset(out, 0);
        var any = false;
        for (0..max_voices) |i| {
            const v = &(m.voices[i] orelse continue);
            any = true;
            const left = v.pcm.len - v.pos;
            const k = @min(left, out.len);
            for (out[0..k], v.pcm[v.pos..][0..k]) |*o, x| o.* += @as(f32, @floatFromInt(x)) * v.gain;
            v.pos += k;
            if (v.pos >= v.pcm.len) m.drop(i);
        }
        return any;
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
        if (!m.render(snd[0..n])) return false;
        if (!mic_on) @memset(pcm, 0);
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
    try t.expectEqual(@as(u64, 1 << 5), m.playingMask());
    m.start(try clip(gpa, 4800, 100), 1, 7, true);
    try t.expectEqual(@as(u64, (1 << 5) | (1 << 7)), m.playingMask());
    var pcm: [frame_len]i16 = @splat(0);
    _ = m.mixFrame(&pcm, true, false, null, .{});
    try t.expectEqual(@as(i16, 200), pcm[0]);
    // Lotado: o primeiro a entrar sai.
    for (0..max_voices) |i| m.start(try clip(gpa, 4800, 1), 1, @intCast(10 + i), true);
    try t.expect(m.playingMask() & (1 << 5) == 0);
    try t.expect(m.playingMask() & (1 << 7) == 0);
    try t.expect(m.playingMask() & (1 << 10) != 0);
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
    m.start(try clip(gpa, 4, 500), 1, 63, true);
    try t.expectEqual(@as(u64, (1 << 2) | (1 << 63)), m.playingMask());
    m.stopSlot(63);
    try t.expectEqual(@as(u64, 1 << 2), m.playingMask());
    // Um lugar que não toca: nada muda.
    m.stopSlot(5);
    try t.expectEqual(@as(u64, 1 << 2), m.playingMask());
    // Pelos bits: só os marcados param.
    m.start(try clip(gpa, 4, 300), 1, 9, true);
    m.stopMask(1 << 9 | 1 << 40);
    try t.expectEqual(@as(u64, 1 << 2), m.playingMask());
    m.stopMask(0);
    try t.expectEqual(@as(u64, 1 << 2), m.playingMask());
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
    try t.expectEqual(@as(u64, 1 << 4), m.playingMask());
    // Um "Parar tudo" agora: para o que tocava; o som pedido depois dele toca.
    try t.expect(m.parar(&p, 4));
    try t.expect(!m.active());
    m.start(try clip(gpa, 4800, 100), 1, 5, false);
    try t.expect(!m.parar(&p, 4));
    try t.expectEqual(@as(u64, 1 << 5), m.playingMask());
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
