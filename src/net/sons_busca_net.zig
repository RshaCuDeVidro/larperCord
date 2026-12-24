//! Buscar sons na rede (core/sons_busca.zig tem os endereços e a leitura): o MyInstants e
//! o SoundButtonsWorld, pedidos só depois que a pessoa abre a aba "Buscar sons" da mesa
//! de som.
//!
//!   interface (ui/sons_busca_ui.zig) ── pedido ──▶ uma thread só dele: o curl (o proxy das
//!   configurações, o TLS do app, só HTTPS, redirecionamento seguido à mão e só para os
//!   dois sites) e a leitura (a página de resultados, ou o som conferido com os limites da
//!   mesa) ── resultado ──▶ a interface, que pega a cada quadro.
//!
//! A thread só existe enquanto o pedido dura: parado, nada daqui roda. Trocar de busca ou
//! fechar a aba sobe a geração, e o que estava no ar com a velha para no próximo pedaço
//! que chega (o "Adicionar" não para: o som que a pessoa pôs termina de chegar). Nenhum
//! cookie e nada da conta do Discord vão junto. Na demonstração e no QA nada sai do
//! computador: as respostas guardadas em core/sons_busca_amostras/ e o MP3 da
//! demonstração fazem o papel dos sites.
const std = @import("std");
const c = @import("c");
const core = @import("../core/sons_busca.zig");
const pcm_dec = @import("../core/audio_pcm.zig");
const proxy = @import("proxy.zig");
const sys = @import("../platform/sys.zig");
const platform = @import("../platform/window.zig");
const images = @import("../ui/images.zig");
const insp = @import("../inspect/registros.zig");
const insp_curl = @import("../inspect/curl_insp.zig");
const build_options = @import("build_options");

const alloc = std.heap.c_allocator;
const Atomic = std.atomic.Value;

pub const Tarefa = enum(u8) { lista, categorias, previa, adicionar };

pub const Pedido = struct {
    tarefa: Tarefa,
    /// A geração quando foi pedido (`gen_lista` ou `gen_previa`, conforme a tarefa).
    gen: u32 = 0,
    /// As respostas guardadas no lugar da rede (demonstração e QA).
    falso: bool = false,
    /// Onde anotar o andamento do download (`andamento`; null: ninguém mostra).
    vaga: ?u8 = null,
    /// A busca (lista).
    busca: core.Pedido = .{},
    /// O som (prévia e adicionar) e o nome dele no site (adicionar).
    url_buf: [core.url_max]u8 = undefined,
    url_len: u16 = 0,
    nome_buf: [core.nome_max]u8 = undefined,
    nome_len: u8 = 0,

    pub fn url(p: *const Pedido) []const u8 {
        return p.url_buf[0..p.url_len];
    }

    pub fn setUrl(p: *Pedido, v: []const u8) bool {
        if (v.len > p.url_buf.len) return false;
        @memcpy(p.url_buf[0..v.len], v);
        p.url_len = @intCast(v.len);
        return true;
    }

    pub fn nome(p: *const Pedido) []const u8 {
        return p.nome_buf[0..p.nome_len];
    }

    pub fn setNome(p: *Pedido, v: []const u8) void {
        const n = @min(v.len, p.nome_buf.len);
        @memcpy(p.nome_buf[0..n], v[0..n]);
        p.nome_len = @intCast(n);
    }
};

pub const Falha = enum(u8) { rede, site, mudou, grande, longo, formato, estragado, vazio, proibido, memoria };

/// O que voltou de um pedido (a interface fica dona e solta com `deinit`).
pub const Resultado = struct {
    pedido: Pedido,
    falha: ?Falha = null,
    pagina: core.Pagina = .{},
    categorias: std.ArrayList([]u8) = .empty,
    /// O som conferido (c_allocator) e a duração dele.
    som: []u8 = &.{},
    ms: u32 = 0,

    pub fn deinit(r: *Resultado) void {
        r.pagina.deinit(alloc);
        for (r.categorias.items) |s| alloc.free(s);
        r.categorias.deinit(alloc);
        if (r.som.len > 0) alloc.free(r.som);
        r.som = &.{};
    }
};

/// Quanto de cada download já chegou, em milésimos (0: ainda não se sabe o tamanho).
pub const max_vagas = 4;
pub var andamento: [max_vagas]Atomic(u16) = @splat(.init(0));

pub const max_prontos = 16;
/// Pedidos no ar ao mesmo tempo (a interface pede bem menos: uma lista, uma prévia e
/// uns poucos "Adicionar").
const max_threads = 8;

var lock: c.SDL_SpinLock = 0;
var prontos: [max_prontos]Resultado = undefined;
var n_prontos: usize = 0;
var tem_pronto: Atomic(bool) = .init(false);
var flying: Atomic(u32) = .init(0);
var stopping: Atomic(bool) = .init(false);
var wake_type: u32 = 0;

/// Subiram: a lista (ou a prévia) que estava no ar com a geração velha para.
pub var gen_lista: Atomic(u32) = .init(1);
pub var gen_previa: Atomic(u32) = .init(1);
/// Pedidos que foram para a rede de verdade (na demonstração e no QA fica em 0).
pub var pedidos_reais: Atomic(u32) = .init(0);

pub fn init(wake: u32) void {
    wake_type = wake;
}

/// Começa um pedido (thread da interface). false: não deu (no navegador, fechando o app,
/// pedidos demais no ar).
pub fn pedir(p: Pedido) bool {
    if (sys.web or stopping.load(.acquire)) return false;
    if (flying.fetchAdd(1, .acq_rel) >= max_threads) {
        _ = flying.fetchSub(1, .acq_rel);
        return false;
    }
    const job = alloc.create(Pedido) catch {
        _ = flying.fetchSub(1, .acq_rel);
        return false;
    };
    job.* = p;
    const th = c.SDL_CreateThread(trabalho, "sons-busca", job) orelse {
        alloc.destroy(job);
        _ = flying.fetchSub(1, .acq_rel);
        return false;
    };
    c.SDL_DetachThread(th);
    return true;
}

/// Há resultado esperando a interface (uma leitura atômica).
pub fn pronto() bool {
    return tem_pronto.load(.acquire);
}

/// A interface pega o que ficou pronto (e fica dona de cada um).
pub fn colher(out: *[max_prontos]Resultado) usize {
    if (!pronto()) return 0;
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const n = n_prontos;
    @memcpy(out[0..n], prontos[0..n]);
    n_prontos = 0;
    tem_pronto.store(false, .release);
    return n;
}

/// Ao fechar o app (antes do curl sair): cancela o que está no ar e espera um pouco; um
/// DNS preso não segura o encerramento (o resultado dele é descartado).
pub fn shutdown() void {
    stopping.store(true, .release);
    var waited: u32 = 0;
    while (flying.load(.acquire) > 0 and waited < 2000) : (waited += 10) c.SDL_Delay(10);
    c.SDL_LockSpinlock(&lock);
    for (prontos[0..n_prontos]) |*r| r.deinit();
    n_prontos = 0;
    tem_pronto.store(false, .release);
    c.SDL_UnlockSpinlock(&lock);
}

fn obsoleto(p: *const Pedido) bool {
    if (stopping.load(.acquire)) return true;
    return switch (p.tarefa) {
        .lista => p.gen != gen_lista.load(.acquire),
        .previa => p.gen != gen_previa.load(.acquire),
        // A lista de categorias é pequena e vale para depois; o som posto termina de chegar.
        .categorias, .adicionar => false,
    };
}

fn entregar(r: Resultado) bool {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (n_prontos == max_prontos) return false;
    prontos[n_prontos] = r;
    n_prontos += 1;
    tem_pronto.store(true, .release);
    return true;
}

fn trabalho(raw: ?*anyopaque) callconv(.c) c_int {
    const p: *Pedido = @ptrCast(@alignCast(raw.?));
    defer _ = flying.fetchSub(1, .acq_rel);
    defer alloc.destroy(p);
    // Nunca disputa a CPU com a interface.
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    var r: Resultado = .{ .pedido = p.* };
    if (p.falso) {
        var f: Falsa = .{};
        fazer(&r, &f);
    } else {
        var real: Real = .{ .pedido = p };
        fazer(&r, &real);
    }
    if (obsoleto(p) or !entregar(r)) {
        r.deinit();
        return 0;
    }
    if (wake_type != 0) platform.Window.wake(wake_type, .media);
    return 0;
}

fn fazer(r: *Resultado, rede: anytype) void {
    const p = &r.pedido;
    switch (p.tarefa) {
        .lista => r.pagina = core.buscar(alloc, rede, &p.busca) catch |e| blk: {
            r.falha = falhaBusca(e);
            break :blk .{};
        },
        .categorias => core.buscarCategorias(alloc, rede, &r.categorias) catch |e| {
            r.falha = falhaBusca(e);
        },
        .previa, .adicionar => {
            const b = core.baixarSom(alloc, rede, p.url()) catch |e| {
                r.falha = falhaSom(e);
                return;
            };
            r.som = b.bytes;
            r.ms = b.ms;
        },
    }
}

fn falhaBusca(e: core.Erro) Falha {
    return switch (e) {
        error.Rede => .rede,
        error.Site => .site,
        error.Mudou => .mudou,
        error.OutOfMemory => .memoria,
    };
}

fn falhaSom(e: core.ErroBaixar) Falha {
    return switch (e) {
        error.Rede => .rede,
        error.Site => .site,
        error.Proibido => .proibido,
        error.TooBig => .grande,
        error.TooLong => .longo,
        error.Unsupported => .formato,
        error.Corrupt => .estragado,
        error.Empty => .vazio,
        error.OutOfMemory => .memoria,
    };
}

// --- A rede de verdade ---------------------------------------------------------------------

const Real = struct {
    pedido: *const Pedido,

    /// GET `url` até `max` bytes, seguindo até 4 redirecionamentos, cada um conferido.
    pub fn get(r: *Real, gpa: std.mem.Allocator, url: []const u8, max: usize, out: *std.ArrayList(u8)) core.GetErro!u16 {
        var atual_buf: [core.url_max]u8 = undefined;
        if (url.len > atual_buf.len) return error.Rede;
        @memcpy(atual_buf[0..url.len], url);
        var atual: []const u8 = atual_buf[0..url.len];
        var pulos: u8 = 0;
        while (true) : (pulos += 1) {
            if (!core.hostPermitido(atual)) return error.Rede;
            out.clearRetainingCapacity();
            var loc_buf: [core.url_max]u8 = undefined;
            var loc_len: usize = 0;
            const status = try r.uma(gpa, atual, max, out, &loc_buf, &loc_len);
            if (status < 300 or status >= 400 or status == 304) return status;
            if (pulos >= 4 or loc_len == 0) return error.Rede;
            var nb: [core.url_max]u8 = undefined;
            const prox = core.destino(&nb, atual, loc_buf[0..loc_len]) orelse return error.Rede;
            @memcpy(atual_buf[0..prox.len], prox);
            atual = atual_buf[0..prox.len];
        }
    }

    /// Um pedido só, sem seguir nada. Devolve o status (e o destino, num 3xx).
    fn uma(r: *Real, gpa: std.mem.Allocator, url: []const u8, max: usize, out: *std.ArrayList(u8), loc: *[core.url_max]u8, loc_len: *usize) core.GetErro!u16 {
        if (r.cancelado()) return error.Cancelado;
        images.curlGlobalInit();
        const h = c.curl_easy_init() orelse return error.Rede;
        defer c.curl_easy_cleanup(h);
        var zb: [core.url_max + 1]u8 = undefined;
        const uz = std.fmt.bufPrintSentinel(&zb, "{s}", .{url}, 0) catch return error.Rede;
        var ua_buf: [80]u8 = undefined;
        const ua = std.fmt.bufPrintSentinel(&ua_buf, "Mozilla/5.0 (X11; Linux x86_64) larperCord/{s}", .{build_options.version}, 0) catch "larperCord";
        var sink: Sink = .{ .gpa = gpa, .out = out, .max = max };
        _ = c.curl_easy_setopt(h, c.CURLOPT_URL, uz.ptr);
        _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, ua.ptr);
        // Só HTTPS, e o curl nunca segue sozinho: quem segue (e confere) é `get`.
        _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, @as([*:0]const u8, "https"));
        _ = c.curl_easy_setopt(h, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 0));
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
        _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 15));
        _ = c.curl_easy_setopt(h, c.CURLOPT_TIMEOUT, @as(c_long, 60));
        _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_LIMIT, @as(c_long, 512));
        _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_TIME, @as(c_long, 20));
        _ = c.curl_easy_setopt(h, c.CURLOPT_MAXFILESIZE_LARGE, @as(c.curl_off_t, @intCast(max)));
        _ = c.curl_easy_setopt(h, c.CURLOPT_ACCEPT_ENCODING, sys.acceptEncoding());
        _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, Sink.write);
        _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &sink);
        // Trocou de busca, fechou a aba ou o app: para no próximo pedaço.
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOPROGRESS, @as(c_long, 0));
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFOFUNCTION, progresso);
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFODATA, @as(?*anyopaque, @ptrCast(@constCast(r.pedido))));
        sys.curlTls(h);
        var pb: proxy.Buf = undefined;
        if (proxy.forUrl(&pb, uz)) |px| _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, px.ptr);
        // A aba Rede do Inspetor (só gravando).
        var insp_h: std.ArrayList(u8) = .empty;
        defer insp_h.deinit(std.heap.c_allocator);
        const insp_id = if (insp.gravando()) blk: {
            var ua_line: [128]u8 = undefined;
            _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERFUNCTION, inspHeader);
            _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERDATA, &insp_h);
            break :blk insp.net.begin(.other, "GET", url, std.fmt.bufPrint(&ua_line, "User-Agent: {s}\n", .{ua}) catch "", null, "sons");
        } else 0;
        _ = pedidos_reais.fetchAdd(1, .monotonic);
        const rc = c.curl_easy_perform(h);
        if (insp_id != 0) {
            var e: insp.NetLog.End = .{ .resp_headers = insp_h.items, .resp_len = out.items.len };
            insp_curl.endInfo(h, &e);
            if (rc != c.CURLE_OK) {
                e.failed = true;
                e.note = if (rc == c.CURLE_ABORTED_BY_CALLBACK) "cancelado" else if (sink.grande) "grande demais" else std.mem.span(c.curl_easy_strerror(rc));
            }
            insp.net.end(insp_id, e);
        }
        if (sink.grande or rc == c.CURLE_FILESIZE_EXCEEDED) return error.TooBig;
        if (rc == c.CURLE_ABORTED_BY_CALLBACK) return error.Cancelado;
        if (rc != c.CURLE_OK) return error.Rede;
        var code: c_long = 0;
        _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &code);
        if (code >= 300 and code < 400) {
            var lp: [*c]u8 = null;
            _ = c.curl_easy_getinfo(h, c.CURLINFO_REDIRECT_URL, &lp);
            if (lp != null) {
                const l = std.mem.span(lp);
                if (l.len <= loc.len) {
                    @memcpy(loc[0..l.len], l);
                    loc_len.* = l.len;
                }
            }
        }
        return @intCast(std.math.clamp(code, 0, 65535));
    }

    fn cancelado(r: *const Real) bool {
        return obsoleto(r.pedido);
    }
};

const Sink = struct {
    gpa: std.mem.Allocator,
    out: *std.ArrayList(u8),
    max: usize,
    grande: bool = false,

    fn write(ptr: [*c]u8, size: usize, n: usize, ud: ?*anyopaque) callconv(.c) usize {
        const s: *Sink = @ptrCast(@alignCast(ud.?));
        const total = size * n;
        if (s.out.items.len + total > s.max) {
            s.grande = true;
            return 0;
        }
        s.out.appendSlice(s.gpa, ptr[0..total]) catch return 0;
        return total;
    }
};

fn progresso(ud: ?*anyopaque, total: c.curl_off_t, veio: c.curl_off_t, _: c.curl_off_t, _: c.curl_off_t) callconv(.c) c_int {
    const p: *const Pedido = @ptrCast(@alignCast(ud.?));
    if (p.vaga) |v| if (total > 0 and v < max_vagas) {
        andamento[v].store(@intCast(std.math.clamp(@divTrunc(@min(veio, total) * 1000, total), 0, 1000)), .monotonic);
    };
    return if (obsoleto(p)) 1 else 0;
}

fn inspHeader(ptr: [*c]u8, size: usize, n: usize, ud: ?*anyopaque) callconv(.c) usize {
    const out: *std.ArrayList(u8) = @ptrCast(@alignCast(ud.?));
    insp_curl.responseHeader(out, ptr[0 .. size * n]);
    return size * n;
}

// --- A rede de mentira (demonstração e QA) ------------------------------------------------

const amostra_mi = @embedFile("../core/sons_busca_amostras/myinstants_br.html");
const amostra_sbw = @embedFile("../core/sons_busca_amostras/sbw_trends.json");
const amostra_cats = @embedFile("../core/sons_busca_amostras/sbw_categorias.json");

/// As respostas guardadas: a página do MyInstants e a dos do momento do SoundButtonsWorld
/// para qualquer lista (a segunda página em diante não existe: 404), as categorias e o MP3
/// da demonstração para qualquer som. Nada sai do computador.
const Falsa = struct {
    pub fn get(_: *Falsa, gpa: std.mem.Allocator, url: []const u8, max: usize, out: *std.ArrayList(u8)) core.GetErro!u16 {
        if (!core.hostPermitido(url)) return error.Rede;
        const corpo: []const u8 = if (std.mem.indexOf(u8, url, "/media/sounds/") != null or std.mem.indexOf(u8, url, "/uploads/") != null)
            pcm_dec.demo_mp3
        else if (std.mem.eql(u8, url, core.sbw_categorias_url))
            amostra_cats
        else if (paginaDe(url) > 1)
            return 404
        else if (std.mem.indexOf(u8, url, "myinstants.com") != null)
            amostra_mi
        else
            amostra_sbw;
        if (corpo.len > max) return error.TooBig;
        try out.appendSlice(gpa, corpo);
        return 200;
    }

    fn paginaDe(url: []const u8) u32 {
        const i = std.mem.indexOf(u8, url, "page=") orelse return 1;
        var j = i + 5;
        while (j < url.len and std.ascii.isDigit(url[j])) j += 1;
        return std.fmt.parseInt(u32, url[i + 5 .. j], 10) catch 1;
    }
};
