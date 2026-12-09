//! O relatório de desempenho: Configurações → Desempenho → "Copiar relatório" (texto, para
//! colar numa issue) e `larpercord ctl stats` (o mesmo em JSON). Aqui só o formato, sem
//! ler nada do sistema (testável); quem junta os números é o app_relatorio.zig.
//!
//! Só números e nomes técnicos: a versão, o sistema, o renderizador e a placa, a RAM por
//! partes, o tempo de cada quadro, a CPU de cada thread, o FFmpeg e o tamanho dos caches.
//! Nunca o token, nomes de pessoas, servidores ou canais, nem o texto de mensagens: o que
//! vem do Store entra só como contagem. Os rótulos ficam em inglês, para quem lê a issue.
const std = @import("std");
const mem_partes = @import("mem_partes.zig");
const Parte = mem_partes.Parte;

pub const max_threads = 32;

/// Uma thread do processo: o nome que ela tem no sistema e a CPU que já usou.
pub const Thread = struct {
    nome: [16]u8 = @splat(0),
    nome_len: u8 = 0,
    cpu_ms: u64 = 0,

    pub fn slice(t: *const Thread) []const u8 {
        return t.nome[0..t.nome_len];
    }
};

pub const Ffmpeg = enum { nao_tentou, ausente, solto, carregado };

pub const Dados = struct {
    versao: []const u8,
    so: []const u8,
    arquitetura: []const u8,
    renderizador: []const u8,
    /// O nome da placa de vídeo, quando o renderizador diz (vazio: não se sabe).
    gpu: []const u8 = "",
    /// O total é o PSS (Linux) ou a memória privada (Windows).
    pss: bool = true,
    partes: mem_partes.Partes = .{},
    quadro_us: u32 = 0,
    quadros_feitos: u64 = 0,
    quadros_pulados: u64 = 0,
    /// A CPU do processo inteiro desde que abriu (null: não se sabe aqui).
    cpu_processo_ms: ?u64 = null,
    threads: []const Thread = &.{},
    ffmpeg: Ffmpeg = .nao_tentou,
    ffmpeg_versao: u32 = 0,
    imagens: usize = 0,
    imagens_kb: u64 = 0,
    mensagens: usize = 0,
    pessoas: usize = 0,
    servidores: usize = 0,
    canais: usize = 0,
    limite_imagens_mb: u32 = 0,
    limite_gif_mb: u32 = 0,
    limite_mensagens: u32 = 0,
    escala_ui: f32 = 1,
    em_call: bool = false,
};

/// O nome de cada parte da RAM no relatório: a chave do JSON e o rótulo do texto.
fn nomeParte(x: Parte) struct { chave: []const u8, rotulo: []const u8 } {
    return switch (x) {
        .programa => .{ .chave = "program", .rotulo = "program (the executable)" },
        .bibliotecas => .{ .chave = "system_libraries", .rotulo = "system libraries" },
        .fontes => .{ .chave = "fonts", .rotulo = "fonts" },
        .driver => .{ .chave = "video_driver", .rotulo = "video driver" },
        .arquivos => .{ .chave = "other_files", .rotulo = "other files" },
        .pilhas => .{ .chave = "thread_stacks", .rotulo = "thread stacks" },
        .sdl => .{ .chave = "sdl", .rotulo = "window and textures (SDL)" },
        .imgui => .{ .chave = "imgui", .rotulo = "interface (Dear ImGui)" },
        .atlas => .{ .chave = "glyph_atlas", .rotulo = "glyph atlas" },
        .freetype => .{ .chave = "freetype", .rotulo = "glyphs (FreeType)" },
        .curl => .{ .chave = "curl", .rotulo = "connections (curl)" },
        .openssl => .{ .chave = "openssl", .rotulo = "encryption (OpenSSL)" },
        .lua => .{ .chave = "lua", .rotulo = "plugins (Lua)" },
        .mensagens => .{ .chave = "messages", .rotulo = "messages (estimate)" },
        .pessoas => .{ .chave = "people", .rotulo = "people (estimate)" },
        .lugares => .{ .chave = "servers_and_channels", .rotulo = "servers and channels (estimate)" },
        .resto_heap => .{ .chave = "heap_rest", .rotulo = "rest of the heap" },
        .heap_livre => .{ .chave = "heap_free", .rotulo = "free heap, not returned yet" },
        .anonima => .{ .chave = "anonymous", .rotulo = "outside malloc (driver, libraries)" },
    };
}

fn ffmpegTexto(f: Ffmpeg) []const u8 {
    return switch (f) {
        .nao_tentou => "not tried yet",
        .ausente => "not found",
        .solto => "found, unloaded (not in use)",
        .carregado => "loaded",
    };
}

fn ffmpegChave(f: Ffmpeg) []const u8 {
    return switch (f) {
        .nao_tentou => "not_tried",
        .ausente => "missing",
        .solto => "unloaded",
        .carregado => "loaded",
    };
}

fn mb(kb: u64) f64 {
    return @as(f64, @floatFromInt(kb)) / 1024;
}

/// O relatório em texto puro, para colar numa issue.
pub fn texto(out: *std.ArrayList(u8), gpa: std.mem.Allocator, d: *const Dados) !void {
    try out.print(gpa, "larperCord {s} performance report\n", .{d.versao});
    try out.print(gpa, "OS: {s} ({s})\n", .{ d.so, d.arquitetura });
    try out.print(gpa, "Renderer: {s}\n", .{d.renderizador});
    try out.print(gpa, "GPU: {s}\n", .{if (d.gpu.len > 0) d.gpu else "unknown"});
    try out.print(gpa, "UI scale: {d:.2}\n", .{d.escala_ui});
    try out.print(gpa, "In a call: {s}\n", .{if (d.em_call) "yes" else "no"});
    try out.print(gpa, "\nRAM ({s}): {d:.1} MB\n", .{ if (d.pss) "PSS" else "private memory", mb(d.partes.soma()) });
    for (std.enums.values(Parte)) |x| if (d.partes.tem[@intFromEnum(x)]) {
        try out.print(gpa, "  {s}{s}: {d:.1} MB\n", .{ if (x.doHeap()) "  " else "", nomeParte(x).rotulo, mb(d.partes.get(x)) });
    };
    try out.print(gpa, "\nCPU time per frame: {d}.{d:0>2} ms\n", .{ d.quadro_us / 1000, (d.quadro_us % 1000) / 10 });
    try out.print(gpa, "Frames: {d} built, {d} unchanged and not drawn\n", .{ d.quadros_feitos, d.quadros_pulados });
    if (d.cpu_processo_ms) |ms| try out.print(gpa, "Process CPU since start: {d:.1} s\n", .{@as(f64, @floatFromInt(ms)) / 1000});
    if (d.threads.len > 0) {
        try out.print(gpa, "CPU per thread since start:\n", .{});
        for (d.threads) |*t| try out.print(gpa, "  {s}: {d:.2} s\n", .{ t.slice(), @as(f64, @floatFromInt(t.cpu_ms)) / 1000 });
    } else try out.print(gpa, "CPU per thread: not available on this system\n", .{});
    try out.print(gpa, "\nFFmpeg: {s}", .{ffmpegTexto(d.ffmpeg)});
    if (d.ffmpeg != .nao_tentou and d.ffmpeg != .ausente and d.ffmpeg_versao > 0) try out.print(gpa, " (version {d})", .{d.ffmpeg_versao});
    try out.print(gpa, "\nImages in memory: {d} ({d:.1} MB, limit {d} MB, each GIF up to {d} MB)\n", .{ d.imagens, mb(d.imagens_kb), d.limite_imagens_mb, d.limite_gif_mb });
    try out.print(gpa, "Messages in memory: {d} (limit {d})\n", .{ d.mensagens, d.limite_mensagens });
    try out.print(gpa, "People known: {d}; servers: {d}; channels: {d}\n", .{ d.pessoas, d.servidores, d.canais });
}

fn jsonTexto(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
    try out.print(gpa, "{f}", .{std.json.fmt(s, .{})});
}

/// O mesmo em JSON (`larpercord ctl stats`): os tamanhos em KB, os tempos em µs ou ms.
pub fn json(out: *std.ArrayList(u8), gpa: std.mem.Allocator, d: *const Dados) !void {
    try out.appendSlice(gpa, "{\"version\":");
    try jsonTexto(out, gpa, d.versao);
    try out.appendSlice(gpa, ",\"os\":");
    try jsonTexto(out, gpa, d.so);
    try out.appendSlice(gpa, ",\"arch\":");
    try jsonTexto(out, gpa, d.arquitetura);
    try out.appendSlice(gpa, ",\"renderer\":");
    try jsonTexto(out, gpa, d.renderizador);
    try out.appendSlice(gpa, ",\"gpu\":");
    if (d.gpu.len > 0) try jsonTexto(out, gpa, d.gpu) else try out.appendSlice(gpa, "null");
    try out.print(gpa, ",\"ui_scale\":{d:.2},\"in_call\":{s}", .{ d.escala_ui, if (d.em_call) "true" else "false" });
    try out.print(gpa, ",\"ram\":{{\"kind\":\"{s}\",\"total_kb\":{d},\"parts_kb\":{{", .{ if (d.pss) "pss" else "private", d.partes.soma() });
    var primeira = true;
    for (std.enums.values(Parte)) |x| if (d.partes.tem[@intFromEnum(x)]) {
        try out.print(gpa, "{s}\"{s}\":{d}", .{ if (primeira) "" else ",", nomeParte(x).chave, d.partes.get(x) });
        primeira = false;
    };
    try out.print(gpa, "}}}},\"frame\":{{\"cpu_us\":{d},\"built\":{d},\"skipped\":{d}}}", .{ d.quadro_us, d.quadros_feitos, d.quadros_pulados });
    if (d.cpu_processo_ms) |ms| try out.print(gpa, ",\"process_cpu_ms\":{d}", .{ms}) else try out.appendSlice(gpa, ",\"process_cpu_ms\":null");
    try out.appendSlice(gpa, ",\"threads\":[");
    for (d.threads, 0..) |*t, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.appendSlice(gpa, "{\"name\":");
        try jsonTexto(out, gpa, t.slice());
        try out.print(gpa, ",\"cpu_ms\":{d}}}", .{t.cpu_ms});
    }
    try out.print(gpa, "],\"ffmpeg\":{{\"state\":\"{s}\",\"version\":", .{ffmpegChave(d.ffmpeg)});
    if (d.ffmpeg_versao > 0 and d.ffmpeg != .nao_tentou and d.ffmpeg != .ausente) try out.print(gpa, "{d}", .{d.ffmpeg_versao}) else try out.appendSlice(gpa, "null");
    try out.print(gpa, "}},\"caches\":{{\"images\":{d},\"images_kb\":{d},\"images_limit_mb\":{d},\"gif_limit_mb\":{d},\"messages\":{d},\"messages_limit\":{d},\"people\":{d},\"servers\":{d},\"channels\":{d}}}}}", .{
        d.imagens, d.imagens_kb, d.limite_imagens_mb, d.limite_gif_mb, d.mensagens, d.limite_mensagens, d.pessoas, d.servidores, d.canais,
    });
}

/// Uma linha de /proc/self/task/<id>/stat: o nome (entre parênteses, pode ter espaço e
/// parêntese) e os tiques de CPU (utime + stime, os campos 14 e 15).
pub fn lerStat(linha: []const u8) ?struct { nome: []const u8, tiques: u64 } {
    const abre = std.mem.indexOfScalar(u8, linha, '(') orelse return null;
    const fecha = std.mem.lastIndexOfScalar(u8, linha, ')') orelse return null;
    if (fecha <= abre) return null;
    var it = std.mem.tokenizeScalar(u8, linha[fecha + 1 ..], ' ');
    var campo: usize = 3;
    var utime: ?u64 = null;
    while (it.next()) |tok| : (campo += 1) {
        if (campo == 14) utime = std.fmt.parseInt(u64, tok, 10) catch return null;
        if (campo == 15) {
            const stime = std.fmt.parseInt(u64, tok, 10) catch return null;
            return .{ .nome = linha[abre + 1 .. fecha], .tiques = (utime orelse return null) + stime };
        }
    }
    return null;
}

/// Põe a thread na lista (até `max_threads`; as que mais gastaram ficam, em ordem).
pub fn poeThread(lista: []Thread, n: *usize, nome: []const u8, cpu_ms: u64) void {
    var t: Thread = .{ .cpu_ms = cpu_ms };
    t.nome_len = @intCast(@min(nome.len, t.nome.len));
    // O nome é o que o programa deu à thread; nada além de letras visíveis entra.
    for (nome[0..t.nome_len], 0..) |ch, i| t.nome[i] = if (ch >= 0x20 and ch < 0x7f) ch else '?';
    var i: usize = n.*;
    if (i == lista.len) {
        if (lista[lista.len - 1].cpu_ms >= cpu_ms) return;
        i -= 1;
    } else n.* += 1;
    while (i > 0 and lista[i - 1].cpu_ms < cpu_ms) : (i -= 1) lista[i] = lista[i - 1];
    lista[i] = t;
}

// --- Testes ------------------------------------------------------------------------

const t_ = std.testing;

test "relatório de desempenho: texto e JSON com as partes, sem nada além de números" {
    var partes: mem_partes.Partes = .{ .total_kb = 3072 };
    partes.kb[@intFromEnum(Parte.programa)] = 1024;
    partes.tem[@intFromEnum(Parte.programa)] = true;
    partes.kb[@intFromEnum(Parte.sdl)] = 2048;
    partes.tem[@intFromEnum(Parte.sdl)] = true;
    const threads = [_]Thread{ blk: {
        var x: Thread = .{ .cpu_ms = 1500 };
        @memcpy(x.nome[0..4], "tela");
        x.nome_len = 4;
        break :blk x;
    }};
    const d: Dados = .{
        .versao = "0.8.1",
        .so = "Linux 7.2 \"teste\"",
        .arquitetura = "x86_64",
        .renderizador = "opengl",
        .partes = partes,
        .quadro_us = 1234,
        .quadros_feitos = 10,
        .quadros_pulados = 4,
        .cpu_processo_ms = 2500,
        .threads = &threads,
        .ffmpeg = .solto,
        .ffmpeg_versao = 7,
        .imagens = 3,
        .imagens_kb = 2048,
        .mensagens = 120,
        .limite_imagens_mb = 64,
        .limite_gif_mb = 16,
        .limite_mensagens = 2000,
    };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t_.allocator);
    try texto(&out, t_.allocator, &d);
    try t_.expect(std.mem.indexOf(u8, out.items, "larperCord 0.8.1 performance report") != null);
    try t_.expect(std.mem.indexOf(u8, out.items, "RAM (PSS): 3.0 MB") != null);
    try t_.expect(std.mem.indexOf(u8, out.items, "    window and textures (SDL): 2.0 MB") != null);
    try t_.expect(std.mem.indexOf(u8, out.items, "CPU time per frame: 1.23 ms") != null);
    try t_.expect(std.mem.indexOf(u8, out.items, "  tela: 1.50 s") != null);
    try t_.expect(std.mem.indexOf(u8, out.items, "FFmpeg: found, unloaded (not in use) (version 7)") != null);
    try t_.expect(std.mem.indexOf(u8, out.items, "GPU: unknown") != null);
    out.clearRetainingCapacity();
    try json(&out, t_.allocator, &d);
    // JSON de verdade, com as aspas do nome do sistema escapadas.
    const v = try std.json.parseFromSlice(std.json.Value, t_.allocator, out.items, .{});
    defer v.deinit();
    const o = v.value.object;
    try t_.expectEqualStrings("Linux 7.2 \"teste\"", o.get("os").?.string);
    try t_.expect(o.get("gpu").? == .null);
    const ram = o.get("ram").?.object;
    try t_.expectEqual(@as(i64, 3072), ram.get("total_kb").?.integer);
    try t_.expectEqual(@as(i64, 2048), ram.get("parts_kb").?.object.get("sdl").?.integer);
    try t_.expectEqual(@as(i64, 1234), o.get("frame").?.object.get("cpu_us").?.integer);
    try t_.expectEqualStrings("tela", o.get("threads").?.array.items[0].object.get("name").?.string);
    try t_.expectEqualStrings("unloaded", o.get("ffmpeg").?.object.get("state").?.string);
    try t_.expectEqual(@as(i64, 120), o.get("caches").?.object.get("messages").?.integer);
}

test "relatório de desempenho: a linha do /proc com espaço e parêntese no nome, e a lista das threads" {
    const l = lerStat("123 (SDL Audio (x)) S 1 2 3 4 5 6 7 8 9 10 50 7 0 0 20 0").?;
    try t_.expectEqualStrings("SDL Audio (x)", l.nome);
    try t_.expectEqual(@as(u64, 57), l.tiques);
    try t_.expect(lerStat("123 nome S 1 2") == null);
    try t_.expect(lerStat("1 (x) S 1 2 3") == null);
    var lista: [3]Thread = undefined;
    var n: usize = 0;
    poeThread(&lista, &n, "a", 10);
    poeThread(&lista, &n, "b", 30);
    poeThread(&lista, &n, "c\x01", 20);
    // Cheia: a que gastou menos sai, a que gastou ainda menos nem entra.
    poeThread(&lista, &n, "d", 25);
    poeThread(&lista, &n, "e", 1);
    try t_.expectEqual(@as(usize, 3), n);
    try t_.expectEqualStrings("b", lista[0].slice());
    try t_.expectEqualStrings("d", lista[1].slice());
    try t_.expectEqualStrings("c?", lista[2].slice());
}
