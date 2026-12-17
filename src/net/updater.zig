//! Atualização: pergunta ao github.com qual é a última versão (o redirecionamento do
//! `releases/latest`, sem a API: core/version.zig `latest_url`), baixa os arquivos
//! desta plataforma, confere o SHA256SUMS (assinado) e troca o executável que
//! está rodando (no caminho e com o nome dele) e as DLLs ao lado. Quem pede o
//! reinício é a interface. Roda numa thread só dela, e nada aqui existe enquanto
//! ninguém pede. Nenhum dado da conta vai junto.
const std = @import("std");
const c = @import("c");
const build_options = @import("build_options");
const version = @import("../core/version.zig");
const at = @import("../core/atualizacao.zig");
const sys = @import("../platform/sys.zig");
const proxy = @import("proxy.zig");
const token_env = @import("../platform/token_env.zig");

const alloc = std.heap.c_allocator;

pub const current: []const u8 = build_options.version;
pub const releases_page = version.repo_url ++ "/releases";

/// Arquivos publicados desta plataforma e onde cada um fica (core/atualizacao.zig).
const files = at.files(sys.windows, build_options.single_exe);

/// O executável que está rodando, num caminho que existe: depois da troca, o
/// nome dele já é o da versão nova. null se o sistema não disser.
fn selfPath(buf: []u8) ?[]const u8 {
    const raw = sys.selfExe(buf) orelse return null;
    const p = at.liveExe(raw);
    return if (p.len == 0) null else p;
}

pub const Phase = enum { idle, checking, up_to_date, available, downloading, ready, failed };
pub const Error = enum { none, network, no_release, bad_signature, bad_version, bad_hash, read_only, disk };

pub const Status = struct {
    phase: Phase = .idle,
    err: Error = .none,
    /// De 0 a 100, enquanto baixa.
    percent: u8 = 0,
    latest_buf: [version.max_tag]u8 = @splat(0),
    latest_len: u8 = 0,

    pub fn latest(s: *const Status) []const u8 {
        return s.latest_buf[0..s.latest_len];
    }
};

var mutex: ?*c.SDL_Mutex = null;
var status: Status = .{};
var busy = std.atomic.Value(bool).init(false);
/// QA: nada de rede; só mostra o que a tela faria.
pub var offline = false;
var wake_fn: ?*const fn () void = null;
/// Aviso de "tem versão nova" que a interface ainda não mostrou.
var notice_pending = std.atomic.Value(bool).init(false);

pub fn setup(wake: *const fn () void) void {
    wake_fn = wake;
    if (mutex == null) mutex = c.SDL_CreateMutex();
}

pub fn snapshot() Status {
    const m = mutex orelse return .{};
    c.SDL_LockMutex(m);
    defer c.SDL_UnlockMutex(m);
    return status;
}

/// A interface deve avisar que há versão nova? (Uma vez por verificação.)
pub fn takeNotice() bool {
    return notice_pending.swap(false, .acq_rel);
}

fn set(phase: Phase, err: Error, percent: u8) void {
    const m = mutex orelse return;
    c.SDL_LockMutex(m);
    status.phase = phase;
    status.err = err;
    status.percent = percent;
    c.SDL_UnlockMutex(m);
    if (wake_fn) |w| w();
}

/// Só para o QA: mostra um estado sem rede nenhuma.
pub fn qaSet(phase: Phase, tag: []const u8) void {
    const m = mutex orelse return;
    c.SDL_LockMutex(m);
    status = .{ .phase = phase };
    const n = @min(tag.len, status.latest_buf.len);
    @memcpy(status.latest_buf[0..n], tag[0..n]);
    status.latest_len = @intCast(n);
    c.SDL_UnlockMutex(m);
}

fn start(f: *const fn (?*anyopaque) callconv(.c) c_int) void {
    if (mutex == null or busy.swap(true, .acq_rel)) return;
    if (c.SDL_CreateThread(f, "update", null)) |t| c.SDL_DetachThread(t) else busy.store(false, .release);
}

/// Pergunta se há versão nova (não bloqueia).
pub fn check() void {
    if (offline) return qaSet(.up_to_date, current);
    start(checkThread);
}

/// Baixa e instala a versão que `check` achou (não bloqueia).
pub fn install() void {
    if (offline) return qaSet(.ready, snapshot().latest());
    start(installThread);
}

fn checkThread(_: ?*anyopaque) callconv(.c) c_int {
    defer busy.store(false, .release);
    set(.checking, .none, 0);
    runCheck() catch |e| set(.failed, errorOf(e), 0);
    return 0;
}

fn installThread(_: ?*anyopaque) callconv(.c) c_int {
    defer busy.store(false, .release);
    set(.downloading, .none, 0);
    runInstall() catch |e| set(.failed, errorOf(e), 0);
    return 0;
}

fn errorOf(e: anyerror) Error {
    return switch (e) {
        error.NoRelease => .no_release,
        error.BadSignature => .bad_signature,
        error.BadVersion => .bad_version,
        error.BadHash => .bad_hash,
        error.ReadOnly => .read_only,
        error.Disk => .disk,
        else => .network,
    };
}

const Sink = struct {
    out: *std.ArrayList(u8),
    max: usize,
    progress: ?*std.atomic.Value(usize) = null,
    last_wake: usize = 0,
    fn write(ptr: [*c]u8, size: usize, n: usize, ud: ?*anyopaque) callconv(.c) usize {
        const s: *Sink = @ptrCast(@alignCast(ud.?));
        const total = size * n;
        if (s.out.items.len + total > s.max) return 0;
        s.out.appendSlice(alloc, ptr[0..total]) catch return 0;
        if (s.progress) |p| {
            p.store(s.out.items.len, .monotonic);
            // Uma atualização de tela a cada MB, não uma por pacote.
            if (s.out.items.len - s.last_wake >= 1024 * 1024) {
                s.last_wake = s.out.items.len;
                wakeUi();
            }
        }
        return total;
    }
};

pub fn wakeUi() void {
    if (wake_fn) |w| w();
}

/// Um pedido da atualização, como todos: só HTTPS (também nos redirecionamentos), o
/// certificado conferido (sys.curlTls), o proxy das configurações e os prazos. O curl copia
/// os textos que recebe.
fn easy(url: [:0]const u8) !*c.CURL {
    // A verificação roda antes do gateway: sem isto, o primeiro curl_easy_init iniciava o curl
    // com o malloc comum e as funções que contam (platform/mem_contas.zig) não entravam mais.
    @import("../ui/images.zig").curlGlobalInit();
    const h = c.curl_easy_init() orelse return error.Network;
    var ua_buf: [48]u8 = undefined;
    const ua = std.fmt.bufPrintSentinel(&ua_buf, "larperCord/{s}", .{current}, 0) catch "larperCord";
    _ = c.curl_easy_setopt(h, c.CURLOPT_URL, url.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, ua.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, "https");
    _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, "https");
    _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 15));
    _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_LIMIT, @as(c_long, 1024));
    _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_TIME, @as(c_long, 30));
    sys.curlTls(h);
    var pb: proxy.Buf = undefined;
    if (proxy.forUrl(&pb, url)) |p| _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, p.ptr);
    return h;
}

pub fn fetch(url: [:0]const u8, out: *std.ArrayList(u8), max: usize, progress: ?*std.atomic.Value(usize)) !void {
    const h = try easy(url);
    defer c.curl_easy_cleanup(h);
    var sink: Sink = .{ .out = out, .max = max, .progress = progress };
    _ = c.curl_easy_setopt(h, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 1));
    _ = c.curl_easy_setopt(h, c.CURLOPT_MAXREDIRS, @as(c_long, 5));
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, Sink.write);
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &sink);
    if (c.curl_easy_perform(h) != c.CURLE_OK) return error.Network;
    var code: c_long = 0;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &code);
    if (code == 404) return error.NoRelease;
    if (code != 200) return error.Network;
}

/// Para onde `url` manda (o Location de um 301 ou 302), sem ir até lá: só o cabeçalho (HEAD).
fn redirectOf(url: [:0]const u8, buf: []u8) ![]const u8 {
    const h = try easy(url);
    defer c.curl_easy_cleanup(h);
    _ = c.curl_easy_setopt(h, c.CURLOPT_NOBODY, @as(c_long, 1));
    _ = c.curl_easy_setopt(h, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 0));
    // Um HEAD não tem corpo; se vier algum, pouco e jogado fora.
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(alloc);
    var sink: Sink = .{ .out = &body, .max = 64 * 1024 };
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, Sink.write);
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &sink);
    if (c.curl_easy_perform(h) != c.CURLE_OK) return error.Network;
    var code: c_long = 0;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &code);
    if (code == 404) return error.NoRelease;
    if (code < 300 or code > 399) return error.Network;
    var loc: [*c]u8 = null;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_REDIRECT_URL, &loc);
    if (loc == null) return error.NoRelease;
    const s = std.mem.span(loc);
    if (s.len > buf.len) return error.NoRelease;
    @memcpy(buf[0..s.len], s);
    return buf[0..s.len];
}

/// A tag da última versão publicada, em `buf` (core/version.zig `destino`). Um repositório que
/// mudou de nome manda para o `releases/latest` do endereço novo: no máximo 3 vezes.
pub fn latestTag(buf: *[version.max_tag]u8) ![]const u8 {
    var url_buf: [512]u8 = undefined;
    var url: [:0]const u8 = version.latest_url;
    var loc_buf: [512]u8 = undefined;
    for (0..4) |_| {
        switch (version.destino(try redirectOf(url, &loc_buf))) {
            .tag => |t| {
                @memcpy(buf[0..t.len], t);
                return buf[0..t.len];
            },
            .outro => |u| url = std.fmt.bufPrintSentinel(&url_buf, "{s}", .{u}, 0) catch return error.NoRelease,
            .nenhum => return error.NoRelease,
        }
    }
    return error.NoRelease;
}

fn runCheck() !void {
    var tb: [version.max_tag]u8 = undefined;
    const tag = try latestTag(&tb);
    const m = mutex orelse return;
    c.SDL_LockMutex(m);
    @memcpy(status.latest_buf[0..tag.len], tag);
    status.latest_len = @intCast(tag.len);
    c.SDL_UnlockMutex(m);
    if (version.newer(tag, current)) {
        notice_pending.store(true, .release);
        set(.available, .none, 0);
    } else set(.up_to_date, .none, 0);
}

/// O endereço de um arquivo da versão `tag` (a que `check` achou; sem ela, nenhum).
fn assetUrl(buf: []u8, tag: []const u8, name: []const u8) ![:0]const u8 {
    return version.assetUrl(buf, tag, name) orelse error.NoRelease;
}

/// Instalado por um gerenciador de pacotes (a pasta do programa não é de quem usa): é ele quem
/// atualiza, e trocar o arquivo daqui daria errado de qualquer jeito.
pub fn managedBySystem() bool {
    if (sys.windows) return false;
    const base = c.SDL_GetBasePath() orelse return false;
    return c.access(base, c.W_OK) != 0;
}

fn runInstall() !void {
    var sb: [1024]u8 = undefined;
    const exe = selfPath(&sb) orelse return error.Disk;
    var ub: [1024]u8 = undefined;
    // A versão que a verificação achou: todos os arquivos vêm dela.
    const snap = snapshot();
    const tag = snap.latest();

    // A lista assinada vem primeiro: sem ela, nada é baixado.
    var sums: std.ArrayList(u8) = .empty;
    defer sums.deinit(alloc);
    var sig: std.ArrayList(u8) = .empty;
    defer sig.deinit(alloc);
    try fetch(try assetUrl(&ub, tag, "SHA256SUMS"), &sums, 64 * 1024, null);
    try fetch(try assetUrl(&ub, tag, "SHA256SUMS.sig"), &sig, 4096, null);
    if (!version.signatureOk(sums.items, sig.items, version.release_key_hex)) return error.BadSignature;
    // A versão assinada (a primeira linha) tem que ser a da tag e mais nova que esta: uma
    // release velha republicada não faz o app voltar para trás.
    switch (version.checkSigned(sums.items, tag, current)) {
        .ok => {},
        .missing, .mismatch, .not_newer => return error.BadVersion,
    }

    var dir_buf: [1024]u8 = undefined;
    const stage = at.stageDir(&dir_buf, exe, sys.windows) orelse return error.Disk;
    sys.mkdirPrivate(stage.ptr);
    if (!sys.exists(stage.ptr)) return error.ReadOnly;
    // Uma pasta de verdade, nossa e fechada (não um link nem algo que outro usuário possa
    // mexer): é ali que os arquivos esperam entre a conferência e a troca.
    if (!sys.stagingDirOk(stage.ptr)) return error.Disk;

    // Baixa tudo antes de trocar qualquer coisa: uma falha aqui não estraga nada.
    for (files, 0..) |f, i| {
        const want = version.sumFor(sums.items, f.asset) orelse return error.BadHash;
        var data: std.ArrayList(u8) = .empty;
        defer data.deinit(alloc);
        try fetch(try assetUrl(&ub, tag, f.asset), &data, 128 * 1024 * 1024, null);
        var got: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(data.items, &got, .{});
        if (!std.mem.eql(u8, &got, &want)) return error.BadHash;
        var pb: [1100]u8 = undefined;
        const tmp = at.staged(&pb, stage, f) orelse return error.Disk;
        // Arquivo novo, sem seguir link, e o SHA-256 conferido de novo relendo o que foi gravado.
        if (!sys.writeStaged(tmp.ptr, data.items, &want)) return error.Disk;
        set(.downloading, .none, @intCast((i + 1) * 90 / files.len));
    }

    var replaced: usize = 0;
    errdefer {
        // Algo falhou no meio: volta o que já tinha trocado.
        for (files[0..replaced]) |f| {
            var pb: [1100]u8 = undefined;
            const dst = at.place(&pb, exe, f, "", sys.windows) orelse continue;
            sys.restoreOld(dst.ptr);
        }
    }
    // Antes de qualquer troca, cada arquivo baixado é conferido de novo na pasta: o que vai
    // virar o programa é o que a lista assinada diz.
    for (files) |f| {
        var pa: [1100]u8 = undefined;
        const src = at.staged(&pa, stage, f) orelse return error.Disk;
        const want = version.sumFor(sums.items, f.asset) orelse return error.BadHash;
        var got: [32]u8 = undefined;
        if (!sys.hashStaged(src.ptr, &got) or !std.mem.eql(u8, &got, &want)) return error.BadHash;
    }
    for (files) |f| {
        var pa: [1100]u8 = undefined;
        var pb: [1100]u8 = undefined;
        const src = at.staged(&pa, stage, f) orelse return error.Disk;
        const dst = at.place(&pb, exe, f, "", sys.windows) orelse return error.Disk;
        if (!sys.replaceRunning(src.ptr, dst.ptr)) return error.ReadOnly;
        replaced += 1;
    }
    _ = c.SDL_RemovePath(stage.ptr);
    set(.ready, .none, 100);
}

/// Sobras da troca anterior (no Windows o executável velho só sai depois).
pub fn cleanLeftovers() void {
    var sb: [1024]u8 = undefined;
    const exe = selfPath(&sb) orelse return;
    for (files) |f| {
        var pb: [1100]u8 = undefined;
        const old = at.place(&pb, exe, f, ".old", sys.windows) orelse continue;
        _ = c.SDL_RemovePath(old.ptr);
    }
}

/// Abre uma cópia nova do programa (no fim do `main`, depois de fechar tudo): o
/// mesmo arquivo que estava rodando, que depois de uma atualização é a versão nova.
pub fn spawnSelf() void {
    var sb: [1024]u8 = undefined;
    const exe = selfPath(&sb) orelse return;
    var pb: [1100]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}", .{exe}, 0) catch return;
    const flag: [:0]const u8 = "--restarted";
    var argv = [_:null]?[*:0]const u8{ path.ptr, flag.ptr };
    // O LARPER_TOKEN saiu do ambiente logo ao abrir (platform/token_env.zig), e quem entrou
    // por ele voltaria sem conta. Ele vai de novo só para este processo, num ambiente
    // próprio: é o mesmo programa, que lê e apaga a variável assim que abre, e o ambiente
    // de um processo só o próprio usuário lê. Um pipe na entrada padrão evitaria até isso,
    // mas pediria um caminho de leitura só para o reinício; nenhum outro filho (plugins,
    // secret-tool, navegador, notificações, a janelinha web) recebe o token.
    const env = c.SDL_CreateEnvironment(true) orelse return;
    defer c.SDL_DestroyEnvironment(env);
    if (token_env.valor()) |t| _ = c.SDL_SetEnvironmentVariable(env, token_env.nome, t.ptr, true);
    const props = c.SDL_CreateProperties();
    if (props == 0) return;
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(&argv));
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ENVIRONMENT_POINTER, env);
    if (c.SDL_CreateProcessWithProperties(props)) |p| c.SDL_DestroyProcess(p);
}
