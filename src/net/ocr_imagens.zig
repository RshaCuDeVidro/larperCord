//! A leitura de texto nas imagens (core/ocr.zig) numa thread só dela, de prioridade baixa,
//! uma imagem por vez, com o Tesseract do sistema (platform/tesseract.zig). A thread só
//! existe enquanto há trabalho: sem nada na fila por 30 s, ela solta o Tesseract (dezenas
//! de MB com o modelo carregado) e sai.
//!
//! De onde vêm as imagens:
//!   - as threads de mídia (ui/images.zig) oferecem cada anexo que acabaram de baixar e
//!     abrir (`offer`): com a opção ligada, uma cópia fica em `stash` até a interface
//!     (app_ocr.zig) achar de que mensagem é e pôr na fila como `auto`;
//!   - "Indexar as imagens desta conversa" e "Copiar texto da imagem" põem na fila o
//!     endereço, e esta thread baixa pelo mesmo caminho das imagens (só domínios do
//!     Discord, o proxy das configurações).
//!
//! O que sai: `Result`, pego pela interface, que põe o texto no índice da busca local
//! (net/busca_local.zig) ou na área de transferência.
const std = @import("std");
const c = @import("c");
const ocr = @import("../core/ocr.zig");
const tess = @import("../platform/tesseract.zig");
const images = @import("../ui/images.zig");
const voz_audio = @import("voz_audio.zig");
const qa = @import("../ui/qa.zig");
const nowMs = @import("fake_gateway.zig").nowMs;

const alloc = std.heap.c_allocator;
const Atomic = std.atomic.Value;

/// Com a opção ligada e o Tesseract usável: as threads de mídia guardam as imagens.
pub var enabled: Atomic(bool) = .init(false);
/// O último toque na janela (a interface atualiza; as automáticas esperam o app parar).
pub var last_input_ms: Atomic(i64) = .init(0);
/// Quantas imagens já foram lidas nesta sessão (as Configurações mostram).
pub var read_count: Atomic(u32) = .init(0);

pub const Status = enum { ok, no_text, failed, no_tesseract, download_failed };

pub const Result = struct {
    kind: ocr.Kind,
    msg: u64,
    chan: u64,
    idx: u8,
    name_buf: [ocr.name_max]u8 = undefined,
    name_len: u8 = 0,
    /// O texto limpo (c_allocator; quem pega solta). Vazio: nada achado.
    text: []u8 = &.{},
    status: Status,
    /// O pedido de um pedaço da imagem (ocr.Job `pedido`), 0 para a imagem inteira.
    pedido: u32 = 0,

    pub fn name(r: *const Result) []const u8 {
        return r.name_buf[0..r.name_len];
    }
};

var lock: c.SDL_SpinLock = 0;
var stash: ocr.Stash = .{ .gpa = alloc };
var fila: ocr.Fila = .{ .gpa = alloc };
var results: std.ArrayList(Result) = .empty;
var langs_buf: [64]u8 = undefined;
var langs_len: usize = 0;
/// O idioma da interface, para a thread escolher sozinha quando a procura acabou agora,
/// nela mesma, e a interface ainda não escolheu (o primeiro pedido da sessão).
var ui_buf: [16]u8 = undefined;
var ui_len: usize = 0;

var sem: ?*c.SDL_Semaphore = null;
var thread: ?*c.SDL_Thread = null;
var running: bool = false;
var stopping: Atomic(bool) = .init(false);
var probe_wanted: Atomic(bool) = .init(false);
var wake_type: u32 = 0;
/// Para a thread de uma imagem no meio do download (o app fechando).
var halt: Atomic(bool) = .init(false);

fn wakeUi() void {
    if (wake_type != 0) @import("../platform/window.zig").Window.wake(wake_type, .media);
}

/// As threads de mídia, a cada anexo baixado e aberto (uma imagem parada). Barato com a
/// opção desligada: uma leitura atômica.
pub fn offer(url: []const u8, bytes: []const u8) void {
    if (!enabled.load(.monotonic) or !ocr.isAttachmentUrl(url)) return;
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    _ = stash.offer(ocr.keyOf(url), bytes);
}

/// A interface pega o que as threads de mídia guardaram.
pub fn takeStash(out: *[ocr.Stash.max_items]?ocr.Stash.Item) usize {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    return stash.takeAll(out);
}

pub fn stashCount() usize {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    return stash.count();
}

/// Os idiomas que a próxima leitura usa ("por+eng").
pub fn setLangs(l: []const u8) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const n = @min(l.len, langs_buf.len);
    @memcpy(langs_buf[0..n], l[0..n]);
    langs_len = n;
}

/// O idioma da interface ("pt"), a cada pedido da pessoa.
pub fn setUiLang(l: []const u8) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const n = @min(l.len, ui_buf.len);
    @memcpy(ui_buf[0..n], l[0..n]);
    ui_len = n;
}

/// Os idiomas de agora. (Também de outra thread que lê, como a de net/arquivo_ver.zig.)
pub fn langs(out: *[64]u8) []const u8 {
    var ui: [16]u8 = undefined;
    c.SDL_LockSpinlock(&lock);
    const n = langs_len;
    @memcpy(out[0..n], langs_buf[0..n]);
    const nu = ui_len;
    @memcpy(ui[0..nu], ui_buf[0..nu]);
    c.SDL_UnlockSpinlock(&lock);
    if (n > 0) return out[0..n];
    // A interface escolhe na volta seguinte do laço; o pedido não espera por ela.
    const st = tess.current();
    var list: [tess.max_langs][]const u8 = undefined;
    var lb: [64]u8 = undefined;
    const pick = ocr.pickLangs(&lb, st.langList(&list), ui[0..nu]);
    @memcpy(out[0..pick.len], pick);
    return out[0..pick.len];
}

/// Põe na fila (a fila fica com o que o job tem) e acorda a thread. Só a thread da
/// interface. false: recusado (repetido ou lotado).
pub fn push(job: ocr.Job, wake: u32) bool {
    c.SDL_LockSpinlock(&lock);
    const ok = fila.push(job);
    c.SDL_UnlockSpinlock(&lock);
    if (ok) ensureThread(wake);
    return ok;
}

/// Já está esperando na fila.
pub fn queued(msg: u64, idx: u8) bool {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    return fila.has(msg, idx);
}

pub fn pendingKind(kind: ocr.Kind) usize {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    return fila.countKind(kind);
}

/// A opção desligou: as automáticas e o que estava guardado saem.
pub fn dropAuto() void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    fila.dropKind(.auto);
    stash.clear();
}

/// Saiu da conta ou apagou o cache: nada de uma vai para a outra.
pub fn clearAll() void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    fila.clear();
    stash.clear();
    for (results.items) |r| if (r.text.len > 0) alloc.free(r.text);
    results.clearRetainingCapacity();
}

/// A interface pega o que foi lido (cada `text` é dela).
pub fn takeResults(out: *std.ArrayList(Result)) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    out.appendSlice(alloc, results.items) catch {
        for (results.items) |r| if (r.text.len > 0) alloc.free(r.text);
    };
    results.clearRetainingCapacity();
}

/// Procura o Tesseract numa thread (as Configurações abriram ou alguém pediu). Só a
/// thread da interface.
pub fn requestProbe(wake: u32) void {
    if (tess.probed() or probe_asked) return;
    probe_asked = true;
    probe_wanted.store(true, .release);
    ensureThread(wake);
}

/// Já pediu a procura (só a thread da interface lê e escreve).
var probe_asked = false;

/// "Procurar de novo": esquece o que achou e procura.
pub fn reprobe(wake: u32) void {
    probe_asked = true;
    tess.forget();
    probe_wanted.store(true, .release);
    ensureThread(wake);
}

fn ensureThread(wake: u32) void {
    if (wake != 0) wake_type = wake;
    if (sem == null) sem = c.SDL_CreateSemaphore(0);
    c.SDL_LockSpinlock(&lock);
    const start = !running;
    if (start) running = true;
    c.SDL_UnlockSpinlock(&lock);
    if (!start) {
        if (sem) |s| c.SDL_SignalSemaphore(s);
        return;
    }
    // A anterior já avisou que acabou: esperar por ela não trava a interface.
    if (thread) |t| c.SDL_WaitThread(t, null);
    thread = c.SDL_CreateThread(workerMain, "ocr", null);
    if (thread == null) {
        c.SDL_LockSpinlock(&lock);
        running = false;
        c.SDL_UnlockSpinlock(&lock);
    }
}

/// Ao fechar o app.
pub fn shutdown() void {
    stopping.store(true, .release);
    halt.store(true, .release);
    if (sem) |s| c.SDL_SignalSemaphore(s);
    if (thread) |t| c.SDL_WaitThread(t, null);
    thread = null;
    clearAll();
}

const idle_exit_ms: i32 = 30_000;

fn workerMain(_: ?*anyopaque) callconv(.c) c_int {
    // Nunca disputa a CPU com a interface nem com a call.
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    var w: Worker = .{};
    defer w.deinit();
    while (!stopping.load(.acquire)) {
        if (probe_wanted.swap(false, .acq_rel)) {
            _ = tess.load();
            wakeUi();
        }
        const now = nowMs();
        const in_call = voz_audio.in_call.load(.acquire);
        const input = last_input_ms.load(.monotonic);
        c.SDL_LockSpinlock(&lock);
        var job = fila.next(now, input, in_call);
        const empty = fila.count() == 0;
        const at = fila.wakeAt(now, input, in_call);
        c.SDL_UnlockSpinlock(&lock);
        if (job) |*j| {
            defer j.deinit(alloc);
            const t0 = nowMs();
            w.run(j);
            const spent = nowMs() - t0;
            c.SDL_LockSpinlock(&lock);
            fila.budget.spent(nowMs(), spent, j.kind);
            c.SDL_UnlockSpinlock(&lock);
            wakeUi();
            continue;
        }
        // Nada que possa começar agora: dorme até poder, ou até chegar algo.
        const wait: i32 = if (empty) idle_exit_ms else @intCast(std.math.clamp(at - now, 50, 60_000));
        const got = if (sem) |s| c.SDL_WaitSemaphoreTimeout(s, wait) else false;
        if (!got and empty) {
            // Fila vazia há um tempo: solta o Tesseract e sai (sob a trava: quem põe algo
            // na fila agora sobe outra thread).
            c.SDL_LockSpinlock(&lock);
            const still = fila.count() == 0 and !probe_wanted.load(.acquire);
            if (still) running = false;
            c.SDL_UnlockSpinlock(&lock);
            if (still) return 0;
        }
    }
    c.SDL_LockSpinlock(&lock);
    running = false;
    c.SDL_UnlockSpinlock(&lock);
    return 0;
}

/// Um arquivo inteiro em `out` (só o QA: `visor:file://…`).
fn lerArquivo(path: []const u8, out: *std.ArrayList(u8)) bool {
    var pb: [1024]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&pb, "{s}", .{path}, 0) catch return false;
    var size: usize = 0;
    const data = c.SDL_LoadFile(z.ptr, &size) orelse return false;
    defer c.SDL_free(data);
    out.appendSlice(alloc, @as([*]const u8, @ptrCast(data))[0..size]) catch return false;
    return true;
}

const Worker = struct {
    reader: ?tess.Reader = null,
    curl: ?*c.CURL = null,

    fn deinit(w: *Worker) void {
        if (w.reader) |*r| r.close();
        w.reader = null;
        if (w.curl) |h| c.curl_easy_cleanup(h);
        w.curl = null;
    }

    fn finish(j: *const ocr.Job, status: Status, text: []u8) void {
        var r: Result = .{ .kind = j.kind, .msg = j.msg, .chan = j.chan, .idx = j.idx, .status = status, .text = text, .pedido = j.pedido };
        const nm = j.name();
        @memcpy(r.name_buf[0..nm.len], nm);
        r.name_len = @intCast(nm.len);
        c.SDL_LockSpinlock(&lock);
        defer c.SDL_UnlockSpinlock(&lock);
        results.append(alloc, r) catch {
            if (text.len > 0) alloc.free(text);
        };
    }

    /// O Tesseract com os idiomas de agora (aberto de novo se mudaram).
    fn readerFor(w: *Worker) ?*tess.Reader {
        var lb: [64]u8 = undefined;
        const want = langs(&lb);
        if (w.reader) |*r| {
            if (std.mem.eql(u8, r.langs(), want)) return r;
            r.close();
            w.reader = null;
        }
        w.reader = tess.Reader.open(want) orelse return null;
        return &w.reader.?;
    }

    fn run(w: *Worker, j: *ocr.Job) void {
        if (tess.load() == null or !tess.current().usable()) return finish(j, .no_tesseract, &.{});
        var downloaded: std.ArrayList(u8) = .empty;
        defer downloaded.deinit(alloc);
        var data: []const u8 = j.bytes;
        // O lado maior pedido ao proxy de mídia do Discord: texto legível sem baixar o
        // original inteiro (o copiar pede maior: é uma imagem só, na hora).
        const side: u16 = if (j.kind == .copy) 3000 else 1800;
        if (data.len == 0 and std.mem.startsWith(u8, j.url, "demo:")) {
            // A imagem da demonstração é calculada aqui mesmo, sem rede (o visualizador lê
            // um pedaço dela também na demonstração).
            if (!images.demoPng(j.url, side, &downloaded)) return finish(j, .failed, &.{});
            data = downloaded.items;
        }
        if (data.len == 0 and qa.compiled and std.mem.startsWith(u8, j.url, "file://")) {
            // Só nos builds com o robô: o print de uma tela de verdade, aberto pela cena
            // (app_cena.zig `visor:file://…`), para ler um pedaço dele sem rede.
            if (!lerArquivo(j.url[7..], &downloaded)) return finish(j, .failed, &.{});
            data = downloaded.items;
        }
        if (data.len == 0) {
            if (j.url.len == 0) return finish(j, .failed, &.{});
            var allow_video = false;
            if (!images.downloadSource(&w.curl, j.url, side, &downloaded, &halt, &allow_video) or allow_video)
                return finish(j, .download_failed, &.{});
            data = downloaded.items;
        }
        const Skip = struct {
            fn frame(_: *anyopaque, _: []const u8, _: usize, _: usize, _: u32) bool {
                return false;
            }
        };
        var dummy: u8 = 0;
        const tap: images.Tap = .{ .ctx = &dummy, .frame = &Skip.frame };
        const px = images.decodeFrames(data, @max(side, 4096), &halt, false, &tap);
        defer px.deinit();
        if (px.frames.len == 0 or px.w == 0 or px.h == 0) return finish(j, .failed, &.{});
        // Um pedaço: só ele vai para o Tesseract (a fração vale em qualquer tamanho baixado).
        var rgba: []const u8 = px.frames[0].data;
        var rw: u32 = px.w;
        var rh: u32 = px.h;
        var recorte: []u8 = &.{};
        defer if (recorte.len > 0) alloc.free(recorte);
        if (j.regiao) |reg| {
            const p = ocr.pixelsDe(reg, px.w, px.h) orelse return finish(j, .no_text, &.{});
            recorte = ocr.recortar(alloc, rgba, px.w, px.h, p) catch return finish(j, .failed, &.{});
            rgba = recorte;
            rw = p.w;
            rh = p.h;
        }
        // Em tons de cinza, a letra escura no fundo claro e com margem; o pedaço amplia mais.
        var grey = ocr.prepare(alloc, rgba, rw, rh, if (j.regiao != null) .pedaco else .inteira) catch return finish(j, .failed, &.{});
        defer grey.deinit(alloc);
        const reader = w.readerFor() orelse return finish(j, .no_tesseract, &.{});
        // Ampliada: as letras ficam com mais pixels por ponto (core/ocr.zig `Grey.dpi`).
        const raw = if (j.regiao != null) blk: {
            // Um pedaço: palavra por palavra, na ordem de leitura de um print (os blocos do
            // Tesseract pulam de um lado para o outro numa tela de interface) e sem os
            // desenhos que viram letra (core/ocr.zig `ordenar`).
            var lidas = reader.readWords(alloc, &grey, grey.dpi()) orelse return finish(j, .failed, &.{});
            defer lidas.deinit(alloc);
            break :blk ocr.ordenar(alloc, lidas.lista) catch return finish(j, .failed, &.{});
        } else reader.read(alloc, &grey, grey.dpi()) orelse return finish(j, .failed, &.{});
        defer alloc.free(raw);
        var buf: [ocr.max_text_pedaco]u8 = undefined;
        const clean = ocr.cleanText(buf[0..if (j.regiao != null) ocr.max_text_pedaco else ocr.max_text], raw);
        _ = read_count.fetchAdd(1, .monotonic);
        if (clean.len == 0) return finish(j, .no_text, &.{});
        const text = alloc.dupe(u8, clean) catch return finish(j, .failed, &.{});
        finish(j, .ok, text);
    }
};
