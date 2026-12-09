//! O relatório de desempenho (core/relatorio.zig): junta os números do app aberto, na
//! thread da interface. Configurações → Desempenho copia em texto; `larpercord ctl stats`
//! responde em JSON. A RAM é medida na hora (o mapa de memória leva milissegundos, só num
//! pedido), a CPU de cada thread vem do /proc (só no Linux).
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const relatorio = @import("core/relatorio.zig");
const mem_use = @import("core/mem_use.zig");
const window = @import("platform/window.zig");
const ffmpeg = @import("platform/ffmpeg.zig");
const voz_audio = @import("net/voz_audio.zig");
const app_memoria = @import("app_memoria.zig");
const Stats = @import("ui/draw.zig").Stats;

/// O que o relatório lê, da interface (`ctx`) ou do app: o Store, o cache das imagens, os
/// números do laço e as configurações.
pub fn texto(gpa: std.mem.Allocator, store: anytype, images: anytype, stats: *const Stats, s: anytype) ![]u8 {
    var buf: Buffers = .{};
    const d = coletar(&buf, store, images, stats, s);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try relatorio.texto(&out, gpa, &d);
    return out.toOwnedSlice(gpa);
}

pub fn json(out: *std.ArrayList(u8), gpa: std.mem.Allocator, store: anytype, images: anytype, stats: *const Stats, s: anytype) !void {
    var buf: Buffers = .{};
    const d = coletar(&buf, store, images, stats, s);
    try relatorio.json(out, gpa, &d);
}

/// Onde os textos do relatório ficam enquanto ele é montado.
const Buffers = struct {
    so: [160]u8 = undefined,
    gpu: [128]u8 = undefined,
    threads: [relatorio.max_threads]relatorio.Thread = undefined,
};

fn coletar(b: *Buffers, store: anytype, images: anytype, stats: *const Stats, s: anytype) relatorio.Dados {
    const em_call = voz_audio.in_call.load(.acquire);
    const conta = mem_use.of(store);
    var n_threads: usize = 0;
    threads(&b.threads, &n_threads);
    const ff: relatorio.Ffmpeg = if (ffmpeg.known()) |tem| (if (!tem) .ausente else if (ffmpeg.carregado()) .carregado else .solto) else .nao_tentou;
    return .{
        .versao = @import("build_options").version,
        .so = sistema(&b.so),
        .arquitetura = @tagName(builtin.cpu.arch),
        .renderizador = std.mem.sliceTo(&window.active_renderer, 0),
        .gpu = placa(&b.gpu),
        .pss = builtin.os.tag == .linux,
        .partes = app_memoria.agora(store, em_call),
        .quadro_us = stats.frame_us,
        .quadros_feitos = stats.frames_built,
        .quadros_pulados = stats.frames_skipped,
        .cpu_processo_ms = cpuProcessoMs(),
        .threads = b.threads[0..n_threads],
        .ffmpeg = ff,
        .ffmpeg_versao = if (ff == .carregado) ffmpeg.loadedVersion() else 0,
        .imagens = images.readyCount(),
        .imagens_kb = images.bytes / 1024,
        .mensagens = conta.n_messages,
        .pessoas = conta.n_people,
        .servidores = conta.n_guilds,
        .canais = conta.n_channels,
        .limite_imagens_mb = @intFromFloat(@max(s.image_cache_mb, 0)),
        .limite_gif_mb = @intFromFloat(@max(s.gif_limit_mb, 0)),
        .limite_mensagens = @intFromFloat(@max(s.message_budget, 0)),
        .escala_ui = s.ui_scale,
        .em_call = em_call,
    };
}

/// O sistema: no Linux, o nome e a versão do kernel (uname); no Windows, só o nome.
fn sistema(buf: []u8) []const u8 {
    if (comptime builtin.os.tag == .linux) {
        const u = std.posix.uname();
        const nome = std.mem.sliceTo(&u.sysname, 0);
        const versao = std.mem.sliceTo(&u.release, 0);
        return std.fmt.bufPrint(buf, "{s} {s}", .{ nome, versao }) catch "Linux";
    }
    return @tagName(builtin.os.tag);
}

/// O nome da placa de vídeo, quando o renderizador é o OpenGL (o contexto dele é o da
/// thread da interface): o GL_RENDERER. Nos outros, não se sabe daqui.
fn placa(buf: []u8) []const u8 {
    const r = std.mem.sliceTo(&window.active_renderer, 0);
    if (!std.mem.startsWith(u8, r, "opengl")) return "";
    const f = c.SDL_GL_GetProcAddress("glGetString") orelse return "";
    const get: *const fn (c_uint) callconv(.c) ?[*:0]const u8 = @ptrCast(f);
    const nome = get(0x1F01) orelse return "";
    const s = std.mem.sliceTo(nome, 0);
    const n = @min(s.len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

/// A CPU do processo inteiro desde que abriu, em ms.
fn cpuProcessoMs() ?u64 {
    if (comptime builtin.os.tag != .linux and builtin.os.tag != .windows) return null;
    return @import("inspect/aba_desempenho.zig").processCpuUs() / 1000;
}

/// A CPU de cada thread desde que abriu (Linux: /proc/self/task/<id>/stat), as que mais
/// gastaram primeiro.
fn threads(lista: []relatorio.Thread, n: *usize) void {
    if (comptime builtin.os.tag != .linux) return;
    const dir = c.opendir("/proc/self/task") orelse return;
    defer _ = c.closedir(dir);
    const hz: u64 = @intCast(@max(c.sysconf(c._SC_CLK_TCK), 1));
    while (c.readdir(dir)) |e| {
        const nome = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&e.*.d_name)), 0);
        _ = std.fmt.parseInt(u32, nome, 10) catch continue;
        var pb: [64]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pb, "/proc/self/task/{s}/stat", .{nome}, 0) catch continue;
        const fd = c.open(path.ptr, c.O_RDONLY);
        if (fd < 0) continue;
        defer _ = c.close(fd);
        var buf: [512]u8 = undefined;
        const lido = c.read(fd, &buf, buf.len);
        if (lido <= 0) continue;
        const st = relatorio.lerStat(buf[0..@intCast(lido)]) orelse continue;
        relatorio.poeThread(lista, n, st.nome, st.tiques * 1000 / hz);
    }
}
