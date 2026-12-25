//! Páginas de um PDF como imagem, sem o larperCord interpretar um byte dele: o app se executa
//! de novo (--pdf-caixa), o filho entra na jaula de platform/pdf_caixa.c e só então vira o
//! pdftoppm, o pdfinfo ou o pdftotext do sistema (poppler). O PDF vai pela entrada (nada é
//! gravado em disco) e o que volta são pixels crus, o número de páginas ou as palavras de uma
//! página (conferidas em core/pdf_texto.zig), lidos com teto e prazo.
//! No Windows o caminho é o mesmo, com outra jaula (platform/pdf_caixa_win.c: AppContainer sem
//! capacidades e Job) e o leitor de PDF do próprio sistema (Windows.Data.Pdf); ele não dá o
//! texto, que sai do leitor de texto em imagens do Windows, dentro da mesma jaula. Sem a jaula, não
//! abre: o cartão continua abrindo no navegador, que tem a dele.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const sys = @import("sys.zig");
const ppm = @import("../core/ppm.zig");
pub const pdf_texto = @import("../core/pdf_texto.zig");

pub const disponivel = sys.windows or (builtin.os.tag == .linux and !sys.web and !builtin.abi.isAndroid());

const pastas = [_][]const u8{ "/usr/bin/", "/usr/local/bin/" };
/// O lado maior da página, em pixels.
pub const lado = 1800;
pub const max_paginas = 20_000;
const prazo_ms = 15_000;

pub const Erro = error{
    /// O sistema não tem o isolamento (Landlock, seccomp, AppContainer): não abre sem ele.
    SemJaula,
    /// O poppler não está instalado.
    SemPrograma,
    /// O leitor recusou o arquivo, ou passou do tempo ou da memória.
    NaoAbriu,
    /// A janela fechou no meio.
    Parado,
    OutOfMemory,
};

extern fn larper_pdf_win_filho(pedido: [*:0]const u8, lado: c_int) c_int;
extern fn larper_pdf_win_rodar(pedido: [*:0]const u8, pdf: [*]const u8, n: usize, recebe: *const fn (*anyopaque, [*]const u8, usize) callconv(.c) c_int, parar: *const fn (*anyopaque) callconv(.c) c_int, ud: *anyopaque, prazo_ms: c_uint) c_int;
extern fn larper_pdf_caixa(programa: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) void;

/// O lado do filho (src/main.zig): "info", o número da página, ou "texto:" e o número. Não volta.
pub fn filho(pedido: [:0]const u8) noreturn {
    if (comptime !disponivel) std.process.exit(125);
    // (A conferência de que está na jaula é a primeira coisa de lá.)
    if (comptime sys.windows) std.process.exit(@truncate(@as(c_uint, @bitCast(larper_pdf_win_filho(pedido.ptr, lado)))));
    var nb: [16]u8 = undefined;
    const info = std.mem.eql(u8, pedido, "info");
    const so_texto = std.mem.startsWith(u8, pedido, "texto:");
    const prog: []const u8 = if (info) "pdfinfo" else if (so_texto) "pdftotext" else "pdftoppm";
    // O número é lido e escrito de novo: nada do que chega vira opção do programa.
    const pag = if (info) 1 else std.fmt.parseInt(u32, if (so_texto) pedido["texto:".len..] else pedido, 10) catch std.process.exit(125);
    const n = std.fmt.bufPrintSentinel(&nb, "{d}", .{pag}, 0) catch unreachable;
    for (pastas) |p| {
        var b: [64]u8 = undefined;
        const cam = std.fmt.bufPrintSentinel(&b, "{s}{s}", .{ p, prog }, 0) catch unreachable;
        if (std.c.access(cam.ptr, 1) != 0) continue;
        const escala = std.fmt.comptimePrint("{d}", .{lado});
        if (info) {
            larper_pdf_caixa(cam.ptr, &[_:null]?[*:0]const u8{ cam.ptr, "-" });
        } else if (so_texto) {
            larper_pdf_caixa(cam.ptr, &[_:null]?[*:0]const u8{ cam.ptr, "-bbox-layout", "-enc", "UTF-8", "-f", n.ptr, "-l", n.ptr, "-", "-" });
        } else larper_pdf_caixa(cam.ptr, &[_:null]?[*:0]const u8{ cam.ptr, "-f", n.ptr, "-l", n.ptr, "-scale-to", escala, "-" });
    }
    std.process.exit(124);
}

/// Quantas páginas tem.
pub fn paginas(pdf: []const u8, stop: *std.atomic.Value(bool)) Erro!u32 {
    const gpa = std.heap.c_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try rodar("info", pdf, &out, 64 * 1024, stop);
    return paginasDe(out.items) orelse error.NaoAbriu;
}

/// "Pages:           3" do pdfinfo. (O título do PDF também sai ali, mas nunca no começo de
/// uma linha com outro nome: o pdfinfo troca as quebras de linha.) Vale a última.
fn paginasDe(s: []const u8) ?u32 {
    var r: ?u32 = null;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l| if (std.mem.startsWith(u8, l, "Pages:")) {
        const n = std.fmt.parseInt(u32, std.mem.trim(u8, l[6..], " \r"), 10) catch continue;
        if (n > 0) r = @min(n, max_paginas);
    };
    return r;
}

/// A página `n` (a partir de 1) em RGBA, no c_allocator.
pub const Pagina = struct { w: u32, h: u32, rgba: []u8 };

pub fn pagina(pdf: []const u8, n: u32, stop: *std.atomic.Value(bool)) Erro!Pagina {
    const gpa = std.heap.c_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var nb: [16]u8 = undefined;
    try rodar(std.fmt.bufPrintSentinel(&nb, "{d}", .{n}, 0) catch unreachable, pdf, &out, (lado + 8) * (lado + 8) * 3 + 32, stop);
    const im = ppm.ler(out.items) orelse return error.NaoAbriu;
    const rgba = try gpa.alloc(u8, @as(usize, im.w) * im.h * 4);
    for (0..@as(usize, im.w) * im.h) |i| {
        rgba[i * 4 ..][0..3].* = im.rgb[i * 3 ..][0..3].*;
        rgba[i * 4 + 3] = 255;
    }
    return .{ .w = im.w, .h = im.h, .rgba = rgba };
}

/// As palavras da página `n`, no c_allocator. `iw` × `ih`: a imagem dela (`pagina`). Sem palavra
/// nenhuma: a página é só imagem.
pub fn texto(pdf: []const u8, n: u32, iw: u32, ih: u32, stop: *std.atomic.Value(bool)) Erro!pdf_texto.Texto {
    const gpa = std.heap.c_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var nb: [24]u8 = undefined;
    try rodar(std.fmt.bufPrintSentinel(&nb, "texto:{d}", .{n}, 0) catch unreachable, pdf, &out, pdf_texto.max_bytes, stop);
    return pdf_texto.ler(gpa, out.items, iw, ih);
}

fn rodar(pedido: [*:0]const u8, pdf: []const u8, out: *std.ArrayList(u8), max: usize, stop: *std.atomic.Value(bool)) Erro!void {
    if (comptime !disponivel) return error.SemJaula;
    if (comptime sys.windows) return rodarWin(pedido, pdf, out, max, stop);
    const gpa = std.heap.c_allocator;
    sys.closeOnExec();
    var raw: [1024]u8 = undefined;
    var eb: [1100]u8 = undefined;
    const exe: [*:0]const u8 = blk: {
        const e = sys.selfExe(&raw) orelse break :blk "/proc/self/exe";
        // Trocado com o app aberto (atualização): o do kernel ainda roda.
        if (std.mem.endsWith(u8, e, " (deleted)")) break :blk "/proc/self/exe";
        break :blk (std.fmt.bufPrintSentinel(&eb, "{s}", .{e}, 0) catch break :blk "/proc/self/exe").ptr;
    };
    var args = [_:null]?[*:0]const u8{ exe, "--pdf-caixa", pedido };
    const props = c.SDL_CreateProperties();
    if (props == 0) return error.OutOfMemory;
    defer c.SDL_DestroyProperties(props);
    // Ambiente vazio: nem o token de teste nem nada da sessão chega perto do PDF.
    const env = c.SDL_CreateEnvironment(false) orelse return error.OutOfMemory;
    defer c.SDL_DestroyEnvironment(env);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(&args));
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ENVIRONMENT_POINTER, env);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDIN_NUMBER, c.SDL_PROCESS_STDIO_APP);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER, c.SDL_PROCESS_STDIO_APP);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDERR_NUMBER, c.SDL_PROCESS_STDIO_NULL);
    const p = c.SDL_CreateProcessWithProperties(props) orelse return error.NaoAbriu;
    defer c.SDL_DestroyProcess(p);
    var vivo = true;
    // Saiu cedo por qualquer motivo: o filho não fica para trás.
    defer if (vivo) {
        _ = c.SDL_KillProcess(p, true);
        _ = c.SDL_WaitProcess(p, true, null);
    };
    var in: ?*c.SDL_IOStream = c.SDL_GetProcessInput(p) orelse return error.NaoAbriu;
    const sai = c.SDL_GetProcessOutput(p) orelse return error.NaoAbriu;
    const fim = c.SDL_GetTicks() + prazo_ms;
    var off: usize = 0;
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        if (stop.load(.acquire)) return error.Parado;
        if (c.SDL_GetTicks() > fim) return error.NaoAbriu;
        var andou = false;
        if (in) |w| {
            const n = c.SDL_WriteIO(w, pdf.ptr + off, @min(pdf.len - off, buf.len));
            off += n;
            andou = n > 0;
            // Entregou tudo, ou o filho fechou a entrada (o código de saída diz por quê).
            if (off == pdf.len or (n == 0 and c.SDL_GetIOStatus(w) != c.SDL_IO_STATUS_NOT_READY)) {
                _ = c.SDL_CloseIO(w);
                in = null;
            }
        }
        const n = c.SDL_ReadIO(sai, &buf, buf.len);
        if (n > 0) {
            if (out.items.len + n > max) return error.NaoAbriu;
            try out.appendSlice(gpa, buf[0..n]);
            andou = true;
        } else if (c.SDL_GetIOStatus(sai) != c.SDL_IO_STATUS_NOT_READY) break;
        if (!andou) c.SDL_Delay(2);
    }
    // Fechou a saída: já devia ter acabado.
    var codigo: c_int = -1;
    while (!c.SDL_WaitProcess(p, false, &codigo)) {
        if (stop.load(.acquire)) return error.Parado;
        if (c.SDL_GetTicks() > fim) return error.NaoAbriu;
        c.SDL_Delay(2);
    }
    vivo = false;
    return switch (codigo) {
        0 => {},
        125 => error.SemJaula,
        124 => error.SemPrograma,
        else => error.NaoAbriu,
    };
}

const Junta = struct {
    out: *std.ArrayList(u8),
    max: usize,
    stop: *std.atomic.Value(bool),

    fn recebe(ud: *anyopaque, p: [*]const u8, n: usize) callconv(.c) c_int {
        const j: *Junta = @ptrCast(@alignCast(ud));
        if (j.out.items.len + n > j.max) return 0;
        j.out.appendSlice(std.heap.c_allocator, p[0..n]) catch return 0;
        return 1;
    }
    fn parar(ud: *anyopaque) callconv(.c) c_int {
        const j: *Junta = @ptrCast(@alignCast(ud));
        return @intFromBool(j.stop.load(.acquire));
    }
};

fn rodarWin(pedido: [*:0]const u8, pdf: []const u8, out: *std.ArrayList(u8), max: usize, stop: *std.atomic.Value(bool)) Erro!void {
    var j: Junta = .{ .out = out, .max = max, .stop = stop };
    return switch (larper_pdf_win_rodar(pedido, pdf.ptr, pdf.len, Junta.recebe, Junta.parar, &j, prazo_ms)) {
        0 => {},
        125 => error.SemJaula,
        else => if (stop.load(.acquire)) error.Parado else error.NaoAbriu,
    };
}

/// QA no Windows: um programa hostil dentro da jaula tenta ler e gravar `arquivo`, usar a rede,
/// abrir outro programa… A lista do que conseguiu ou não (no Linux: tools/qa_pdf_caixa.sh).
pub fn qaAtaque(arquivo: []const u8, out: *std.ArrayList(u8)) Erro!void {
    var b: [1100]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "ataque:{s}", .{arquivo}, 0) catch return error.NaoAbriu;
    var stop: std.atomic.Value(bool) = .init(false);
    return rodar(p.ptr, "x", out, 64 * 1024, &stop);
}

test "pdf: o número de páginas do pdfinfo" {
    try std.testing.expectEqual(@as(?u32, 3), paginasDe("Title: Pages: 9\nPages:           3\nEncrypted: no\n"));
    try std.testing.expectEqual(@as(?u32, max_paginas), paginasDe("Pages: 4000000000\n"));
    for ([_][]const u8{ "", "Pages:", "Pages: 0\n", "Pages: -1", "Pages: 1e3", " Pages: 3" }) |s| try std.testing.expect(paginasDe(s) == null);
}
