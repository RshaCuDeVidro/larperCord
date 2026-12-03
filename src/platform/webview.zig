//! A janelinha web, num processo à parte: `larpercord --webview-captcha -` (o hCaptcha
//! que o Discord pediu) e `larpercord --webview-login -` (a página de entrada do próprio
//! Discord, com e-mail, senha, captcha e código de dois fatores). O app abre o processo,
//! manda o pedido numa linha JSON pela entrada padrão e lê uma linha JSON da saída
//! (platform/webview_proto.zig). O GTK e o WebKit (Linux, carregados na hora com
//! SDL_LoadObject, sem dependência de build) ou o WebView2 (Windows) nunca entram na
//! memória nem no laço do app: o processo sai assim que entrega.
//!
//! O que a janelinha pode: só o discord.com e o hcaptcha.com, em https; nenhuma janela
//! nova, download, permissão (câmera, microfone, notificação, arquivo), menu de contexto
//! ou ferramenta de desenvolvedor; a sessão é efêmera (nada vai para o disco); o
//! User-Agent é o do app (net/web_client.zig); o proxy das Configurações → Rede, quando
//! vale para o Discord. A página do captcha é local (um HTML nosso, com uma CSP que só
//! deixa o hcaptcha.com) e nunca vê o token da conta.
//!
//! A página guarda o resultado numa função de nome sorteado (a capacidade, 32 bytes) que
//! só existe no documento de cima; o lado nativo chama essa função de tempos em tempos
//! no quadro principal e confere tudo de novo (proto.Entrega). Na entrada, o token também
//! é lido do Authorization dos pedidos que a própria página faz à API do Discord.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const proto = @import("webview_proto.zig");
const sys = @import("sys.zig");

/// A CSP da página do captcha (no `<meta>` e, no Windows, também no cabeçalho da resposta).
pub const csp = "default-src 'none'; script-src https://hcaptcha.com https://*.hcaptcha.com; " ++
    "frame-src https://hcaptcha.com https://*.hcaptcha.com; connect-src https://hcaptcha.com https://*.hcaptcha.com; " ++
    "style-src 'unsafe-inline' https://hcaptcha.com https://*.hcaptcha.com; img-src data: https://hcaptcha.com https://*.hcaptcha.com; " ++
    "base-uri 'none'; form-action 'none'";

/// A página do captcha, com a CSP no lugar.
pub const html_captcha = blk: {
    @setEvalBranchQuota(100_000);
    const raw = @embedFile("webview/captcha.html");
    const at = std.mem.indexOf(u8, raw, "__CSP__") orelse @compileError("captcha.html sem __CSP__");
    break :blk raw[0..at] ++ csp ++ raw[at + "__CSP__".len ..];
};
const js_captcha = @embedFile("webview/captcha.js");
const js_login = @embedFile("webview/login.js");

extern fn RAND_bytes(buf: [*]u8, num: c_int) c_int;

/// O que a implementação de cada sistema recebe e devolve.
pub const Ctx = struct {
    tipo: proto.Tipo,
    pedido: proto.Pedido,
    entrega: proto.Entrega,
    /// O script do documento de cima (com a configuração ou a capacidade dentro).
    script: [:0]const u8,
    /// O que o lado nativo roda no quadro principal para pegar o resultado.
    pegar: [:0]const u8,
    /// Na entrada: o mesmo, pedindo também onde o documento de cima está e o que a página
    /// guardou (o lado nativo viu uma rota do app do Discord).
    pegar_agora: [:0]const u8,
    /// LARPER_WEBVIEW_DEBUG, na entrada: quantos pedidos e rotas os ganchos da página viram.
    sonda: [:0]const u8,
    /// O pedido veio pela entrada padrão: fechada, o app desistiu.
    vigiar_entrada: bool,
    /// LARPER_WEBVIEW_DEBUG: o que foi barrado vai para a saída de erro (sem consulta).
    debug: bool,
    resultado: ?proto.Resultado = null,
    /// A linha já foi para o app.
    escrito: bool = false,
    /// A saída, por qualquer caminho: uma vez, esperando o processo da página acabar.
    desmonte: proto.Desmonte = .{},
    /// O texto do resultado (copiado: o de onde veio é solto logo depois).
    buf: [proto.max_linha]u8 = undefined,

    pub fn agora() i64 {
        return @intCast(c.SDL_GetTicks());
    }

    /// Guarda o resultado (uma vez) e já manda a linha para o app: ele não espera a
    /// janelinha terminar de fechar. Quem chama começa o desmonte em seguida.
    pub fn entregar(ctx: *Ctx, r: proto.Resultado) void {
        if (ctx.resultado != null) return;
        ctx.resultado = switch (r) {
            .captcha => |k| .{ .captcha = ctx.copia(k) },
            .token => |t| .{ .token = ctx.copia(t) },
            .nao => r,
        };
        ctx.entrega.fechar();
        // Só o tipo do resultado (nunca o token nem a resposta).
        if (ctx.debug) std.debug.print("webview: resultado {s} {s}\n", .{ @tagName(ctx.resultado.?), if (ctx.resultado.? == .nao) @tagName(ctx.resultado.?.nao) else "" });
        escreverResultado(ctx.resultado.?);
        ctx.escrito = true;
    }

    fn copia(ctx: *Ctx, s: []const u8) []const u8 {
        const n = @min(s.len, ctx.buf.len);
        @memcpy(ctx.buf[0..n], s[0..n]);
        return ctx.buf[0..n];
    }

    /// Um endereço no registro de depuração: só esquema, host e caminho.
    pub fn log(ctx: *const Ctx, what: []const u8, url: []const u8) void {
        if (!ctx.debug) return;
        const cut = std.mem.indexOfAny(u8, url, "?#") orelse url.len;
        std.debug.print("webview: {s} {s}\n", .{ what, url[0..@min(cut, 200)] });
    }

    /// A entrada padrão fechou (o app cancelou ou saiu)? Só olha, nunca espera.
    pub fn entradaFechou(ctx: *const Ctx) bool {
        if (!ctx.vigiar_entrada) return false;
        if (comptime builtin.os.tag == .windows) {
            const h = c.GetStdHandle(c.STD_INPUT_HANDLE);
            if (h == null or h == c.INVALID_HANDLE_VALUE) return true;
            var avail: c.DWORD = 0;
            // Num pipe fechado do outro lado, PeekNamedPipe falha (ERROR_BROKEN_PIPE).
            if (c.PeekNamedPipe(h, null, 0, null, &avail, null) == 0) return true;
            if (avail > 0) {
                var lixo: [256]u8 = undefined;
                var got: c.DWORD = 0;
                _ = c.ReadFile(h, &lixo, @min(avail, lixo.len), &got, null);
            }
            return false;
        } else {
            var fds = [1]std.posix.pollfd{.{ .fd = 0, .events = std.posix.POLL.IN, .revents = 0 }};
            const n = std.posix.poll(&fds, 0) catch return false;
            if (n == 0) return false;
            if (fds[0].revents & (std.posix.POLL.HUP | std.posix.POLL.ERR | std.posix.POLL.NVAL) != 0 and fds[0].revents & std.posix.POLL.IN == 0) return true;
            var lixo: [256]u8 = undefined;
            const got = std.posix.read(0, &lixo) catch return true;
            return got == 0;
        }
    }
};

/// O processo da janelinha (chamado por main.zig). `arg`: o pedido em JSON, ou "-" para
/// ler da entrada padrão (o que o app faz, para o rqdata e o proxy não aparecerem na
/// lista de processos). Escreve uma linha e sai.
pub fn main(tipo: proto.Tipo, arg: []const u8) noreturn {
    const gpa = std.heap.c_allocator;
    saida = Saida.abrir();
    // Um grupo de processos só nosso (o WebKit e o bwrap dele ficam nele): no fim, e se o
    // app precisar matar, vai tudo junto e nada fica rodando sozinho.
    if (comptime builtin.os.tag == .linux) grupo_proprio = std.c.setsid() != -1;
    var linha_buf: [16 * 1024 + 1]u8 = undefined;
    const do_stdin = std.mem.eql(u8, arg, "-");
    const linha = if (do_stdin) lerLinha(&linha_buf) else arg;
    var arena = std.heap.ArenaAllocator.init(gpa);
    const pedido = proto.lerPedido(arena.allocator(), linha) orelse return saida.fim(.{ .nao = .pedido }, 2);
    if (pedido.tipo != tipo) return saida.fim(.{ .nao = .pedido }, 2);

    var raw: [32]u8 = undefined;
    if (RAND_bytes(&raw, raw.len) != 1) return saida.fim(.{ .nao = .falhou }, 1);
    var cap: [proto.cap_len]u8 = undefined;
    proto.capacidade(&raw, &cap);
    std.crypto.secureZero(u8, &raw);

    const ar = arena.allocator();
    const script = montarScript(ar, &pedido, &cap) catch return saida.fim(.{ .nao = .falhou }, 1);
    const teto: usize = if (tipo == .login) proto.max_lote else proto.max_linha;
    const pegar = scriptPegar(ar, &cap, teto, false) catch return saida.fim(.{ .nao = .falhou }, 1);
    const pegar_agora = scriptPegar(ar, &cap, teto, true) catch return saida.fim(.{ .nao = .falhou }, 1);
    const sonda = std.fmt.allocPrintSentinel(ar,
        \\(() => {{ const f = window["__larper_sonda_{s}"]; return typeof f === "function" ? f() : "sem ganchos"; }})()
    , .{&cap}, 0) catch return saida.fim(.{ .nao = .falhou }, 1);

    const ctx = gpa.create(Ctx) catch return saida.fim(.{ .nao = .falhou }, 1);
    ctx.* = .{
        .tipo = tipo,
        .pedido = pedido,
        .entrega = proto.Entrega.init(tipo, &cap, Ctx.agora()),
        .script = script,
        .pegar = pegar,
        .pegar_agora = pegar_agora,
        .sonda = sonda,
        .vigiar_entrada = do_stdin,
        .debug = c.SDL_getenv("LARPER_WEBVIEW_DEBUG") != null,
    };
    const ok = if (comptime builtin.os.tag == .windows)
        @import("webview_win.zig").run(ctx)
    else if (comptime builtin.os.tag == .linux)
        @import("webview_gtk.zig").run(ctx)
    else
        false;
    if (!ok and ctx.resultado == null) ctx.entregar(.{ .nao = .sem_webview });
    // Sem resultado: o app fechou a entrada (desistiu), ou um sinal. Sai calado.
    if (ctx.resultado) |r| if (!ctx.escrito) escreverResultado(r);
    std.crypto.secureZero(u8, &ctx.buf);
    saida.sair(0);
}

var saida: Saida = undefined;
/// O `setsid` deu certo: o grupo de processos é só nosso (e dos filhos do WebKit).
var grupo_proprio = false;

fn escreverResultado(r: proto.Resultado) void {
    var buf: [proto.max_linha]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    saida.escrever(proto.escreverResultado(&buf, r));
}

/// O que o lado nativo roda no quadro principal: a fila da página (`agora`: com o endereço de
/// agora e o que ela guardou). `false`: a função da página não está lá (ainda).
fn scriptPegar(ar: std.mem.Allocator, cap: *const [proto.cap_len]u8, teto: usize, agora: bool) ![:0]const u8 {
    return std.fmt.allocPrintSentinel(ar,
        \\(() => {{ if (window !== window.top) return null; const f = window["__larper_take_{s}"]; if (typeof f !== "function") return false; const v = f({s}); return typeof v === "string" && v.length <= {d} ? v : null; }})()
    , .{ cap, if (agora) "true" else "false", teto }, 0);
}

/// O script do documento de cima: a configuração (captcha) ou a capacidade (entrada).
fn montarScript(ar: std.mem.Allocator, p: *const proto.Pedido, cap: *const [proto.cap_len]u8) ![:0]const u8 {
    switch (p.tipo) {
        .captcha => {
            var cfg: std.Io.Writer.Allocating = .init(ar);
            try std.json.Stringify.value(.{
                .cap = cap,
                .sitekey = p.sitekey,
                .rqdata = p.rqdata,
                .invisivel = p.invisivel,
                .escuro = p.escuro,
                .textos = p.textos,
            }, .{}, &cfg.writer);
            const s = try std.mem.replaceOwned(u8, ar, js_captcha, "__LARPER_CFG__", cfg.written());
            return try ar.dupeSentinel(u8, s, 0);
        },
        .login => {
            const s = try std.mem.replaceOwned(u8, ar, js_login, "__LARPER_CAP__", cap);
            return try ar.dupeSentinel(u8, s, 0);
        },
    }
}

/// Uma linha da entrada padrão (sem o `\n`), até o tamanho do buffer.
fn lerLinha(buf: []u8) []const u8 {
    var n: usize = 0;
    while (n < buf.len) {
        const got = lerEntrada(buf[n..]) orelse break;
        if (got == 0) break;
        if (std.mem.indexOfScalar(u8, buf[n .. n + got], '\n')) |nl| return buf[0 .. n + nl];
        n += got;
    }
    return buf[0..n];
}

fn lerEntrada(buf: []u8) ?usize {
    if (comptime builtin.os.tag == .windows) {
        var got: c.DWORD = 0;
        const h = c.GetStdHandle(c.STD_INPUT_HANDLE);
        if (c.ReadFile(h, buf.ptr, @intCast(@min(buf.len, 1 << 20)), &got, null) == 0) return null;
        return got;
    }
    return std.posix.read(0, buf) catch null;
}

/// Onde vai a linha do resultado. No Linux, a saída padrão de verdade fica guardada num
/// descritor só nosso, e a 1 passa a ser a de erro: um aviso do GTK ou um console.log que
/// escapasse nunca entra no meio do protocolo.
const Saida = struct {
    fd: if (builtin.os.tag == .windows) ?*anyopaque else c_int,

    fn abrir() Saida {
        if (comptime builtin.os.tag == .windows) return .{ .fd = c.GetStdHandle(c.STD_OUTPUT_HANDLE) };
        const fd = std.c.dup(1);
        if (fd >= 0) _ = std.c.dup2(2, 1);
        return .{ .fd = if (fd >= 0) fd else 1 };
    }

    fn escrever(s: Saida, bytes: []const u8) void {
        if (comptime builtin.os.tag == .windows) {
            var off: usize = 0;
            while (off < bytes.len) {
                var put: c.DWORD = 0;
                if (c.WriteFile(s.fd, bytes.ptr + off, @intCast(bytes.len - off), &put, null) == 0 or put == 0) return;
                off += put;
            }
            return;
        }
        var off: usize = 0;
        while (off < bytes.len) {
            const n = std.c.write(s.fd, bytes.ptr + off, bytes.len - off);
            if (n <= 0) return;
            off += @intCast(n);
        }
    }

    fn fim(s: Saida, r: proto.Resultado, code: u8) noreturn {
        var buf: [proto.max_linha]u8 = undefined;
        const line = proto.escreverResultado(&buf, r);
        s.escrever(line);
        std.crypto.secureZero(u8, &buf);
        s.sair(code);
    }

    /// Sai na hora. No Linux, antes, o resto do grupo (o WebKit, o bwrap) recebe um SIGTERM:
    /// o desmonte já terminou o processo da página, isto pega o que sobrou.
    fn sair(_: Saida, code: u8) noreturn {
        if (comptime builtin.os.tag == .windows) std.process.exit(code);
        if (comptime builtin.os.tag == .linux) if (grupo_proprio) {
            _ = c.signal(c.SIGTERM, c.SIG_IGN);
            _ = std.c.kill(0, .TERM);
        };
        std.c._exit(code);
    }
};

test {
    _ = proto;
}
