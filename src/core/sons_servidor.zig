//! Os sons da mesa de som do servidor (Soundboard), nas configurações do servidor:
//! listar (GET /guilds/{id}/soundboard-sounds), enviar (POST, com o som como `data:`
//! URI), renomear, mudar o volume e o emoji (PATCH) e excluir (DELETE). Os limites do
//! Discord (docs.discord.food, Soundboard): nome de 2 a 32, volume de 0 a 1, MP3 ou
//! Ogg de até 512 KiB e 5,2 s, e um número de vagas que cresce com o impulso. A
//! duração é conferida aqui, lendo o arquivo (MP3: o cabeçalho Xing/Info/VBRI ou os
//! quadros; Ogg Vorbis ou Opus: a última página), antes de mandar. Tocar os sons numa
//! call é outra coisa (ui/mesa_som.zig é a mesa local).
const std = @import("std");
const types = @import("types.zig");
const conta = @import("conta.zig");
const Id = types.Id;

pub const max_bytes: u64 = 512 * 1024;
pub const max_ms: u32 = 5200;
pub const min_nome = 2;
pub const max_nome = 32;

/// Um som do servidor. Textos com o c_allocator.
pub const Som = struct {
    id: Id,
    nome: []const u8 = "",
    /// 0 a 1.
    volume: f32 = 1,
    /// Emoji do servidor (0 = nenhum) ou um emoji comum (o caractere).
    emoji_id: Id = 0,
    emoji: []const u8 = "",
    /// Quem enviou (só vem para quem pode criar ou gerenciar expressões).
    autor: Id = 0,
    /// false: o servidor perdeu o impulso que dava a vaga.
    disponivel: bool = true,

    pub fn deinit(s: Som, gpa: std.mem.Allocator) void {
        if (s.nome.len > 0) gpa.free(s.nome);
        if (s.emoji.len > 0) gpa.free(s.emoji);
    }
};

pub fn freeSons(gpa: std.mem.Allocator, list: []Som) void {
    for (list) |s| s.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

/// Quantos sons o servidor guarda: 8, e 24, 36 e 48 nos níveis de impulso (96 com o
/// recurso MORE_SOUNDBOARD).
pub fn vagas(nivel: u8, mais: bool) u8 {
    if (mais) return 96;
    return switch (nivel) {
        0 => 8,
        1 => 24,
        2 => 36,
        else => 48,
    };
}

pub fn nomeValido(nome: []const u8) bool {
    const n = std.unicode.utf8CountCodepoints(std.mem.trim(u8, nome, " \t\r\n")) catch return false;
    return n >= min_nome and n <= max_nome;
}

/// O tipo do arquivo pela extensão: só MP3 e Ogg.
pub fn tipo(path: []const u8) ?[]const u8 {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".mp3")) return "audio/mpeg";
    if (std.ascii.eqlIgnoreCase(ext, ".ogg") or std.ascii.eqlIgnoreCase(ext, ".oga") or std.ascii.eqlIgnoreCase(ext, ".opus")) return "audio/ogg";
    return null;
}

/// O emoji de um som: um emoji comum (`nome`), um do servidor (`id`) ou nenhum.
pub const Emoji = struct { id: Id = 0, nome: []const u8 = "" };

/// Corpo do POST (com `som`, o `data:` URI) e do PATCH /guilds/{id}/soundboard-sounds:
/// nome, volume e emoji (`null` quando não há).
pub fn corpo(gpa: std.mem.Allocator, nome: []const u8, volume: f32, emoji: Emoji, som: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"name\":");
    try conta.writeString(&out, gpa, std.mem.trim(u8, nome, " \t\r\n"));
    // Duas casas: 0,05 em 0,05 como o controle desliza.
    const v = std.math.clamp(volume, 0, 1);
    const centesimos: u32 = @intFromFloat(@round(v * 100));
    try out.print(gpa, ",\"volume\":{d}.{d:0>2}", .{ centesimos / 100, centesimos % 100 });
    if (emoji.id != 0) {
        try out.print(gpa, ",\"emoji_id\":\"{d}\",\"emoji_name\":null", .{emoji.id});
    } else if (std.mem.trim(u8, emoji.nome, " \t\r\n").len > 0) {
        try out.appendSlice(gpa, ",\"emoji_id\":null,\"emoji_name\":");
        try conta.writeString(&out, gpa, std.mem.trim(u8, emoji.nome, " \t\r\n"));
    } else try out.appendSlice(gpa, ",\"emoji_id\":null,\"emoji_name\":null");
    if (som) |s| {
        try out.appendSlice(gpa, ",\"sound\":");
        try conta.writeString(&out, gpa, s);
    }
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// --- Duração ----------------------------------------------------------------------------------

/// Quanto o som dura (ms), pelos bytes; null = não deu para saber.
pub fn duracaoMs(bytes: []const u8) ?u32 {
    if (bytes.len >= 4 and std.mem.eql(u8, bytes[0..4], "OggS")) return duracaoOgg(bytes);
    return duracaoMp3(bytes);
}

fn le16(b: []const u8) u16 {
    return std.mem.readInt(u16, b[0..2], .little);
}

fn le32(b: []const u8) u32 {
    return std.mem.readInt(u32, b[0..4], .little);
}

/// Ogg: o primeiro pacote diz o codec (Vorbis: a taxa; Opus: 48 kHz e o pre-skip) e a
/// última página diz até que amostra vai (granule position).
fn duracaoOgg(b: []const u8) ?u32 {
    if (b.len < 28) return null;
    const nseg = b[26];
    const dados = 27 + @as(usize, nseg);
    if (b.len < dados + 19) return null;
    const pac = b[dados..];
    var taxa: u64 = 0;
    var pre: u64 = 0;
    if (pac.len >= 16 and pac[0] == 1 and std.mem.eql(u8, pac[1..7], "vorbis")) {
        taxa = le32(pac[12..16]);
    } else if (std.mem.eql(u8, pac[0..8], "OpusHead")) {
        taxa = 48_000;
        pre = le16(pac[10..12]);
    } else return null;
    if (taxa == 0) return null;
    // A última página: o último "OggS" com cabeçalho inteiro.
    var i: usize = b.len - 27;
    while (true) : (i -= 1) {
        if (std.mem.eql(u8, b[i .. i + 4], "OggS") and b[i + 4] == 0) {
            const g = std.mem.readInt(u64, b[i + 6 ..][0..8], .little);
            if (g != std.math.maxInt(u64)) {
                const amostras = if (g > pre) g - pre else 0;
                return @intCast(@min(amostras * 1000 / taxa, std.math.maxInt(u32)));
            }
        }
        if (i == 0) return null;
    }
}

const Quadro = struct { tamanho: usize, amostras: u32, taxa: u32, mpeg1: bool, mono: bool };

/// Um cabeçalho de quadro MPEG de áudio (camadas II e III).
fn quadro(h: []const u8) ?Quadro {
    if (h.len < 4 or h[0] != 0xFF or h[1] & 0xE0 != 0xE0) return null;
    const versao = (h[1] >> 3) & 3; // 0: 2.5, 2: 2, 3: 1
    const camada = (h[1] >> 1) & 3; // 1: III, 2: II
    if (versao == 1 or (camada != 1 and camada != 2)) return null;
    const bi = h[2] >> 4;
    const ti = (h[2] >> 2) & 3;
    if (bi == 0 or bi == 15 or ti == 3) return null;
    const pad: usize = (h[2] >> 1) & 1;
    const mpeg1 = versao == 3;
    const taxas = [_]u32{ 44_100, 48_000, 32_000 };
    const taxa = taxas[ti] >> (if (mpeg1) @as(u5, 0) else if (versao == 2) @as(u5, 1) else @as(u5, 2));
    const k1_l3 = [_]u32{ 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 };
    const k1_l2 = [_]u32{ 0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384 };
    const k2 = [_]u32{ 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 };
    const kbps = if (mpeg1) (if (camada == 1) k1_l3[bi] else k1_l2[bi]) else k2[bi];
    const amostras: u32 = if (camada == 2 or mpeg1) 1152 else 576;
    const tamanho = @as(usize, amostras / 8) * kbps * 1000 / taxa + pad;
    if (tamanho < 4) return null;
    return .{ .tamanho = tamanho, .amostras = amostras, .taxa = taxa, .mpeg1 = mpeg1, .mono = (h[3] >> 6) == 3 };
}

/// MP3: pula a etiqueta ID3v2, acha o primeiro quadro e usa o total de quadros do
/// cabeçalho Xing/Info ou VBRI; sem ele, soma os quadros até o fim.
fn duracaoMp3(b: []const u8) ?u32 {
    var i: usize = 0;
    if (b.len >= 10 and std.mem.eql(u8, b[0..3], "ID3")) {
        const sz = (@as(usize, b[6] & 0x7f) << 21) | (@as(usize, b[7] & 0x7f) << 14) | (@as(usize, b[8] & 0x7f) << 7) | (b[9] & 0x7f);
        i = 10 + sz + (if (b[5] & 0x10 != 0) @as(usize, 10) else 0);
    }
    // O primeiro quadro (com o seguinte confirmando, para não pegar um 0xFF solto).
    const fim_busca = @min(b.len, i + 64 * 1024);
    const q0 = while (i + 4 <= fim_busca) : (i += 1) {
        if (quadro(b[i..])) |q| {
            const prox = i + q.tamanho;
            if (prox + 4 > b.len or quadro(b[prox..]) != null) break q;
        }
    } else return null;
    // Xing/Info logo depois das informações laterais; VBRI 32 bytes depois do cabeçalho.
    const lado: usize = if (q0.mpeg1) (if (q0.mono) 17 else 32) else (if (q0.mono) 9 else 17);
    const xi = i + 4 + lado;
    if (xi + 12 <= b.len and (std.mem.eql(u8, b[xi .. xi + 4], "Xing") or std.mem.eql(u8, b[xi .. xi + 4], "Info"))) {
        const flags = std.mem.readInt(u32, b[xi + 4 ..][0..4], .big);
        if (flags & 1 != 0) {
            const n = std.mem.readInt(u32, b[xi + 8 ..][0..4], .big);
            return @intCast(@min(@as(u64, n) * q0.amostras * 1000 / q0.taxa, std.math.maxInt(u32)));
        }
    }
    const vi = i + 4 + 32;
    if (vi + 18 <= b.len and std.mem.eql(u8, b[vi .. vi + 4], "VBRI")) {
        const n = std.mem.readInt(u32, b[vi + 14 ..][0..4], .big);
        return @intCast(@min(@as(u64, n) * q0.amostras * 1000 / q0.taxa, std.math.maxInt(u32)));
    }
    // Sem cabeçalho: soma os quadros.
    var amostras: u64 = 0;
    var n_quadros: usize = 0;
    while (i + 4 <= b.len) {
        const q = quadro(b[i..]) orelse break;
        amostras += q.amostras;
        n_quadros += 1;
        i += q.tamanho;
    }
    if (n_quadros == 0) return null;
    return @intCast(@min(amostras * 1000 / q0.taxa, std.math.maxInt(u32)));
}

// --- Testes ---------------------------------------------------------------------------------

const t = std.testing;

test "sons do servidor: vagas, nome e tipo" {
    try t.expectEqual(@as(u8, 8), vagas(0, false));
    try t.expectEqual(@as(u8, 36), vagas(2, false));
    try t.expectEqual(@as(u8, 48), vagas(3, false));
    try t.expectEqual(@as(u8, 96), vagas(0, true));
    try t.expect(nomeValido("oi") and nomeValido("  buzina do caminhão ") and !nomeValido("x") and !nomeValido(&(@as([33]u8, @splat('a')))));
    try t.expectEqualStrings("audio/mpeg", tipo("/tmp/Buzina.MP3").?);
    try t.expectEqualStrings("audio/ogg", tipo("a.ogg").?);
    try t.expect(tipo("a.wav") == null and tipo("a") == null);
}

test "sons do servidor: corpo" {
    const a = t.allocator;
    const c1 = try corpo(a, " Buzina ", 0.5, .{ .nome = "📯" }, null);
    defer a.free(c1);
    try t.expectEqualStrings("{\"name\":\"Buzina\",\"volume\":0.50,\"emoji_id\":null,\"emoji_name\":\"📯\"}", c1);
    const c2 = try corpo(a, "oi", 3, .{ .id = 77 }, "data:audio/mpeg;base64,AA==");
    defer a.free(c2);
    try t.expectEqualStrings("{\"name\":\"oi\",\"volume\":1.00,\"emoji_id\":\"77\",\"emoji_name\":null,\"sound\":\"data:audio/mpeg;base64,AA==\"}", c2);
    const c3 = try corpo(a, "oi", 0.05, .{}, null);
    defer a.free(c3);
    try t.expectEqualStrings("{\"name\":\"oi\",\"volume\":0.05,\"emoji_id\":null,\"emoji_name\":null}", c3);
}

/// Um MP3 de teste: MPEG-1 camada III, 128 kbps, 44,1 kHz, estéreo (quadros de 417 bytes, 1152 amostras).
fn mp3Teste(buf: []u8, quadros: usize, xing: ?u32) []u8 {
    const tam = 417;
    @memset(buf[0 .. quadros * tam], 0);
    for (0..quadros) |k| {
        const h = buf[k * tam ..];
        h[0] = 0xFF;
        h[1] = 0xFB;
        h[2] = 0x90;
        h[3] = 0x00;
    }
    if (xing) |n| {
        const x = buf[4 + 32 ..];
        @memcpy(x[0..4], "Xing");
        std.mem.writeInt(u32, x[4..8], 1, .big);
        std.mem.writeInt(u32, x[8..12], n, .big);
    }
    return buf[0 .. quadros * tam];
}

test "sons do servidor: duração de um MP3" {
    var buf: [417 * 200]u8 = undefined;
    // 200 quadros sem cabeçalho: 200 × 1152 / 44100 = 5,224 s.
    try t.expectEqual(@as(?u32, 5224), duracaoMs(mp3Teste(&buf, 200, null)));
    // O cabeçalho Xing manda: 100 quadros = 2,612 s, mesmo com o arquivo cortado.
    try t.expectEqual(@as(?u32, 2612), duracaoMs(mp3Teste(&buf, 3, 100)));
    // Com uma etiqueta ID3v2 na frente.
    var tag: [10 + 20 + 417 * 3]u8 = undefined;
    @memset(&tag, 0);
    @memcpy(tag[0..3], "ID3");
    tag[9] = 20;
    var q: [417 * 3]u8 = undefined;
    @memcpy(tag[30..], mp3Teste(&q, 3, null));
    try t.expectEqual(@as(?u32, 78), duracaoMs(&tag));
    try t.expect(duracaoMs("não é áudio nenhum") == null);
}

fn oggPagina(buf: []u8, granule: u64, corpo_pag: []const u8) usize {
    @memset(buf[0..27], 0);
    @memcpy(buf[0..4], "OggS");
    std.mem.writeInt(u64, buf[6..14], granule, .little);
    buf[26] = 1;
    buf[27] = @intCast(corpo_pag.len);
    @memcpy(buf[28..][0..corpo_pag.len], corpo_pag);
    return 28 + corpo_pag.len;
}

test "sons do servidor: duração de um Ogg" {
    var buf: [256]u8 = undefined;
    // Opus: 48 kHz, pre-skip 312; até a amostra 312 + 96000: 2 s.
    var head: [19]u8 = @splat(0);
    @memcpy(head[0..8], "OpusHead");
    head[8] = 1;
    head[9] = 2;
    std.mem.writeInt(u16, head[10..12], 312, .little);
    var n = oggPagina(&buf, 0, &head);
    n += oggPagina(buf[n..], 312 + 96_000, "abc");
    try t.expectEqual(@as(?u32, 2000), duracaoMs(buf[0..n]));
    // Vorbis: a taxa vem do cabeçalho (22050), 5,2 s = 114660 amostras.
    var vh: [30]u8 = @splat(0);
    vh[0] = 1;
    @memcpy(vh[1..7], "vorbis");
    std.mem.writeInt(u32, vh[12..16], 22_050, .little);
    n = oggPagina(&buf, 0, &vh);
    n += oggPagina(buf[n..], 114_660, "x");
    try t.expectEqual(@as(?u32, 5200), duracaoMs(buf[0..n]));
    // Codec que não é nenhum dos dois.
    n = oggPagina(&buf, 0, "FLAC-qualquer-coisa-aqui");
    try t.expect(duracaoMs(buf[0..n]) == null);
}
