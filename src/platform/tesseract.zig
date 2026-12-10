//! Tesseract do sistema, carregado só quando a leitura de texto nas imagens precisa dele
//! (SDL_LoadObject, como o FFmpeg em platform/ffmpeg.zig): sem dependência de build, nada
//! empacotado e nada baixado sozinho. Sem ele instalado, as opções dizem o porquê e como
//! instalar (ui/settings_ocr.zig).
//!
//! Só a API em C dele (`capi.h`, estável desde a 4.0): criar, iniciar com os idiomas,
//! passar a imagem em tons de cinza, pegar o texto em UTF-8 (ou cada palavra com a caixa
//! dela, para o pedaço da imagem refazer a ordem de leitura) e soltar. Cada thread usa a
//! sua instância; aqui só a de net/ocr_imagens.zig.
//!
//! Onde procura a biblioteca: Linux, `libtesseract.so.5` (e a .4) pelo nome; Windows, as
//! pastas de instalação de sempre (`C:\Program Files\Tesseract-OCR`, a do instalador da
//! UB Mannheim) e o PATH, com os nomes `libtesseract-5.dll` e `tesseractNN.dll` (vcpkg).
//! Os idiomas são os arquivos `*.traineddata` da pasta `tessdata`: a de
//! `TESSDATA_PREFIX`, as dos pacotes de cada distribuição e a do lado da DLL.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const ocr = @import("../core/ocr.zig");

pub const Handle = opaque {};
pub const ResultIt = opaque {};
pub const PageIt = opaque {};

/// Funções que usamos (o nome do campo é o símbolo).
pub const Api = struct {
    TessVersion: *const fn () callconv(.c) ?[*:0]const u8,
    TessBaseAPICreate: *const fn () callconv(.c) ?*Handle,
    TessBaseAPIDelete: *const fn (*Handle) callconv(.c) void,
    TessBaseAPIInit3: *const fn (*Handle, ?[*:0]const u8, ?[*:0]const u8) callconv(.c) c_int,
    TessBaseAPISetPageSegMode: *const fn (*Handle, c_int) callconv(.c) void,
    TessBaseAPISetVariable: *const fn (*Handle, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    TessBaseAPISetImage: *const fn (*Handle, [*]const u8, c_int, c_int, c_int, c_int) callconv(.c) void,
    TessBaseAPISetSourceResolution: *const fn (*Handle, c_int) callconv(.c) void,
    TessBaseAPIGetUTF8Text: *const fn (*Handle) callconv(.c) ?[*:0]u8,
    TessDeleteText: *const fn ([*:0]const u8) callconv(.c) void,
    TessBaseAPIClear: *const fn (*Handle) callconv(.c) void,
    TessBaseAPIEnd: *const fn (*Handle) callconv(.c) void,
    TessBaseAPIRecognize: *const fn (*Handle, ?*anyopaque) callconv(.c) c_int,
    TessBaseAPIGetIterator: *const fn (*Handle) callconv(.c) ?*ResultIt,
    TessResultIteratorDelete: *const fn (*ResultIt) callconv(.c) void,
    TessResultIteratorNext: *const fn (*ResultIt, c_int) callconv(.c) c_int,
    TessResultIteratorGetUTF8Text: *const fn (*const ResultIt, c_int) callconv(.c) ?[*:0]u8,
    TessResultIteratorGetPageIterator: *const fn (*ResultIt) callconv(.c) ?*PageIt,
    TessPageIteratorBoundingBox: *const fn (*const PageIt, c_int, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int,
};

/// TessPageIteratorLevel: de palavra em palavra.
const ril_word: c_int = 3;

/// PSM_AUTO: acha sozinho os blocos de texto (um print tem vários).
const psm_auto: c_int = 3;

const linux_names = [_][:0]const u8{ "libtesseract.so.5", "libtesseract.so.4", "libtesseract.so" };
const windows_names = [_][]const u8{ "libtesseract-5.dll", "tesseract55.dll", "tesseract54.dll", "tesseract53.dll", "tesseract52.dll", "tesseract51.dll", "tesseract50.dll", "libtesseract-4.dll", "tesseract41.dll" };
const windows_dirs = [_][]const u8{ "C:/Program Files/Tesseract-OCR", "C:/Program Files (x86)/Tesseract-OCR" };
/// Onde os pacotes põem os idiomas (Arch; Debian e Ubuntu; Fedora; feito à mão).
const linux_tessdata = [_][]const u8{
    "/usr/share/tessdata",
    "/usr/share/tesseract-ocr/5/tessdata",
    "/usr/share/tesseract-ocr/4.00/tessdata",
    "/usr/share/tesseract/tessdata",
    "/usr/local/share/tessdata",
    "/usr/local/share/tesseract-ocr/tessdata",
};

pub const max_langs = 48;

/// O que se sabe do Tesseract deste computador (para as Configurações e para quem lê).
pub const Status = struct {
    /// Já procurou.
    probed: bool = false,
    found: bool = false,
    /// LARPER_NO_TESSERACT: nada carregou de propósito (o QA e quem não quer).
    disabled: bool = false,
    version_buf: [32]u8 = undefined,
    version_len: u8 = 0,
    /// A pasta dos idiomas (vazia: nenhuma achada).
    tessdata_buf: [400]u8 = undefined,
    tessdata_len: u16 = 0,
    langs_buf: [max_langs][16]u8 = undefined,
    lang_lens: [max_langs]u8 = @splat(0),
    n_langs: u8 = 0,
    /// A biblioteca que existe e não carregou (falta um símbolo, outra arquitetura).
    failed_buf: [200]u8 = undefined,
    failed_len: u8 = 0,

    pub fn version(s: *const Status) []const u8 {
        return s.version_buf[0..s.version_len];
    }

    pub fn tessdata(s: *const Status) []const u8 {
        return s.tessdata_buf[0..s.tessdata_len];
    }

    pub fn lang(s: *const Status, i: usize) []const u8 {
        return s.langs_buf[i][0..s.lang_lens[i]];
    }

    pub fn failed(s: *const Status) []const u8 {
        return s.failed_buf[0..s.failed_len];
    }

    /// Os idiomas como lista (para `ocr.pickLangs`).
    pub fn langList(s: *const Status, out: *[max_langs][]const u8) [][]const u8 {
        for (0..s.n_langs) |i| out[i] = s.lang(i);
        return out[0..s.n_langs];
    }

    /// Dá para ler: a biblioteca e pelo menos um idioma.
    pub fn usable(s: *const Status) bool {
        return s.found and s.n_langs > 0;
    }
};

var api: Api = undefined;
var lib: ?*c.SDL_SharedObject = null;
var status: Status = .{};
var lock: std.atomic.Value(bool) = .init(false);
/// 0 = não procurou, 1 = procurando, 2 = pronto.
var state: std.atomic.Value(u8) = .init(0);
/// Sobe a cada procura terminada (quem guarda algo do `Status` sabe quando refazer).
pub var generation: std.atomic.Value(u32) = .init(0);

fn lockIt() void {
    while (lock.swap(true, .acquire)) std.atomic.spinLoopHint();
}

/// O que se sabe agora (copiado: a procura pode estar acontecendo em outra thread).
pub fn current() Status {
    lockIt();
    defer lock.store(false, .release);
    return status;
}

pub fn probed() bool {
    return state.load(.acquire) == 2;
}

/// Procura (uma vez; de qualquer thread menos a da interface: abrir a biblioteca pode
/// levar um tempo). Devolve a API se achou.
pub fn load() ?*const Api {
    switch (state.load(.acquire)) {
        2 => return if (current().found) &api else null,
        else => {},
    }
    if (state.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        var st: Status = .{ .probed = true };
        probe(&st);
        lockIt();
        status = st;
        lock.store(false, .release);
        state.store(2, .release);
        _ = generation.fetchAdd(1, .release);
        return if (st.found) &api else null;
    }
    while (state.load(.acquire) == 1) c.SDL_Delay(5);
    return if (current().found) &api else null;
}

/// Procura de novo na próxima vez (a pessoa instalou e apertou "Procurar de novo").
/// Só sem nada carregado: a biblioteca aberta fica até o app fechar.
pub fn forget() void {
    if (lib != null) {
        // Já carregada: só a lista de idiomas pode ter mudado.
        if (state.load(.acquire) != 2) return;
        var st = current();
        st.n_langs = 0;
        st.tessdata_len = 0;
        findLangs(&st);
        lockIt();
        status = st;
        lock.store(false, .release);
        _ = generation.fetchAdd(1, .release);
        return;
    }
    _ = state.cmpxchgStrong(2, 0, .acq_rel, .acquire);
}

fn setText(buf: []u8, len: anytype, s: []const u8) void {
    var n = @min(s.len, buf.len);
    while (n > 0 and n < s.len and (s[n] & 0xC0) == 0x80) n -= 1;
    @memcpy(buf[0..n], s[0..n]);
    len.* = @intCast(n);
}

fn probe(st: *Status) void {
    if (c.SDL_getenv("LARPER_NO_TESSERACT") != null) {
        st.disabled = true;
        return;
    }
    if (!openLib(st)) return;
    st.found = true;
    if (api.TessVersion()) |v| setText(&st.version_buf, &st.version_len, std.mem.span(v));
    findLangs(st);
}

fn tryOpen(path: [:0]const u8, st: *Status) bool {
    const l = c.SDL_LoadObject(path.ptr) orelse return false;
    var tmp: Api = undefined;
    const info = @typeInfo(Api).@"struct";
    inline for (info.field_names) |fname| {
        const p = c.SDL_LoadFunction(l, fname) orelse {
            setText(&st.failed_buf, &st.failed_len, path);
            c.SDL_UnloadObject(l);
            return false;
        };
        @field(tmp, fname) = @ptrCast(p);
    }
    api = tmp;
    lib = l;
    return true;
}

fn isFile(path: [:0]const u8) bool {
    var info: c.SDL_PathInfo = undefined;
    return c.SDL_GetPathInfo(path.ptr, &info) and info.type == c.SDL_PATHTYPE_FILE;
}

/// O Windows procura nesta pasta as bibliotecas que a DLL pede (leptonica, libpng…), só
/// enquanto ela carrega (platform/dll_pasta.zig: fora isso, só a System32).
var pasta_dll: @import("dll_pasta.zig").Pasta = .{};

/// A DLL do Tesseract numa pasta, pelo caminho inteiro. true: abriu.
fn abreNaPasta(dir: []const u8, st: *Status) bool {
    for (windows_names) |name| {
        var pb: [512]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ dir, name }, 0) catch continue;
        if (!isFile(path)) continue;
        pasta_dll.usa(dir);
        defer pasta_dll.solta();
        if (tryOpen(path, st)) {
            const n = @min(dir.len, dll_dir_buf.len);
            @memcpy(dll_dir_buf[0..n], dir[0..n]);
            dll_dir_len = n;
            return true;
        }
    }
    return false;
}

/// A pasta onde a DLL foi achada (Windows): os idiomas costumam estar do lado.
var dll_dir_buf: [400]u8 = undefined;
var dll_dir_len: usize = 0;

fn openLib(st: *Status) bool {
    if (builtin.os.tag == .windows) {
        var dirs: [4][]const u8 = undefined;
        var nd: usize = 0;
        for (windows_dirs) |dd| {
            dirs[nd] = dd;
            nd += 1;
        }
        var lb: [400]u8 = undefined;
        if (c.SDL_getenv("LOCALAPPDATA")) |la| {
            if (std.fmt.bufPrint(&lb, "{s}/Programs/Tesseract-OCR", .{std.mem.span(la)})) |p| {
                dirs[nd] = p;
                nd += 1;
            } else |_| {}
        }
        for (dirs[0..nd]) |dir| if (abreNaPasta(dir, st)) return true;
        // Cada pasta do PATH, pelo caminho inteiro (o LoadLibrary pelo nome não olha o PATH
        // com a busca segura de DLLs).
        const path_env = std.mem.span(c.SDL_getenv("PATH") orelse return false);
        var it = std.mem.tokenizeScalar(u8, path_env, ';');
        while (it.next()) |raw| {
            const dir = std.mem.trim(u8, raw, " \"\\/");
            if (dir.len == 0 or dir.len > 400) continue;
            if (abreNaPasta(dir, st)) return true;
        }
        return false;
    }
    for (linux_names) |name| if (tryOpen(name, st)) return true;
    return false;
}

/// Os `*.traineddata` de uma pasta, em `st`. false: nenhum.
fn langsIn(dir: []const u8, st: *Status) bool {
    var pb: [420]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}", .{dir}, 0) catch return false;
    var count: c_int = 0;
    const list = c.SDL_GlobDirectory(path.ptr, "*.traineddata", 0, &count) orelse return false;
    defer c.SDL_free(@ptrCast(list));
    var n: u8 = 0;
    for (0..@intCast(@max(count, 0))) |i| {
        const name = std.mem.span(list[i] orelse continue);
        const code = ocr.langFromFile(name) orelse continue;
        if (n == max_langs or code.len > 16) continue;
        @memcpy(st.langs_buf[n][0..code.len], code);
        st.lang_lens[n] = @intCast(code.len);
        n += 1;
    }
    if (n == 0) return false;
    // Em ordem, para a tela não mudar de uma vez para a outra.
    sortLangs(st, n);
    st.n_langs = n;
    setText(&st.tessdata_buf, &st.tessdata_len, dir);
    return true;
}

fn sortLangs(st: *Status, n: u8) void {
    var i: usize = 1;
    while (i < n) : (i += 1) {
        var j = i;
        while (j > 0 and std.mem.order(u8, st.lang(j), st.lang(j - 1)) == .lt) : (j -= 1) {
            std.mem.swap([16]u8, &st.langs_buf[j], &st.langs_buf[j - 1]);
            std.mem.swap(u8, &st.lang_lens[j], &st.lang_lens[j - 1]);
        }
    }
}

fn findLangs(st: *Status) void {
    if (c.SDL_getenv("TESSDATA_PREFIX")) |env| {
        const p = std.mem.trimEnd(u8, std.mem.span(env), "/\\");
        if (langsIn(p, st)) return;
        var b: [420]u8 = undefined;
        if (std.fmt.bufPrint(&b, "{s}/tessdata", .{p})) |q| {
            if (langsIn(q, st)) return;
        } else |_| {}
    }
    if (builtin.os.tag == .windows) {
        if (dll_dir_len > 0) {
            var b: [420]u8 = undefined;
            if (std.fmt.bufPrint(&b, "{s}/tessdata", .{dll_dir_buf[0..dll_dir_len]})) |q| {
            if (langsIn(q, st)) return;
        } else |_| {}
        }
        for (windows_dirs) |dd| {
            var b: [420]u8 = undefined;
            if (std.fmt.bufPrint(&b, "{s}/tessdata", .{dd})) |q| {
            if (langsIn(q, st)) return;
        } else |_| {}
        }
        return;
    }
    for (linux_tessdata) |dir| if (langsIn(dir, st)) return;
}

// --- Ler ------------------------------------------------------------------------------------

/// Uma instância pronta para ler, com os idiomas escolhidos. Só na thread que criou.
pub const Reader = struct {
    h: *Handle,
    langs_buf: [64]u8 = undefined,
    langs_len: usize = 0,

    pub fn langs(r: *const Reader) []const u8 {
        return r.langs_buf[0..r.langs_len];
    }

    /// `langs`: "por+eng". null: sem a biblioteca, sem idioma ou a iniciação falhou.
    pub fn open(langs_in: []const u8) ?Reader {
        const a = load() orelse return null;
        const st = current();
        if (!st.usable() or langs_in.len == 0 or langs_in.len >= 64) return null;
        const h = a.TessBaseAPICreate() orelse return null;
        var r: Reader = .{ .h = h };
        @memcpy(r.langs_buf[0..langs_in.len], langs_in);
        r.langs_buf[langs_in.len] = 0;
        r.langs_len = langs_in.len;
        var db: [401]u8 = undefined;
        const dir = st.tessdata();
        @memcpy(db[0..dir.len], dir);
        db[dir.len] = 0;
        const dir_z: [*:0]const u8 = @ptrCast(&db);
        const lang_z: [*:0]const u8 = @ptrCast(&r.langs_buf);
        if (a.TessBaseAPIInit3(h, if (dir.len > 0) dir_z else null, lang_z) != 0) {
            a.TessBaseAPIDelete(h);
            return null;
        }
        a.TessBaseAPISetPageSegMode(h, psm_auto);
        // Os avisos dele ("Estimating resolution…") não vão para o terminal de quem usa.
        _ = a.TessBaseAPISetVariable(h, "debug_file", if (builtin.os.tag == .windows) "NUL" else "/dev/null");
        return r;
    }

    /// O texto de uma imagem em tons de cinza (`out` no gpa; quem chama solta). null: falhou.
    pub fn read(r: *Reader, gpa: std.mem.Allocator, g: *const ocr.Grey, dpi: c_int) ?[]u8 {
        const a = &api;
        a.TessBaseAPISetImage(r.h, g.data.ptr, @intCast(g.w), @intCast(g.h), 1, @intCast(g.w));
        a.TessBaseAPISetSourceResolution(r.h, dpi);
        defer a.TessBaseAPIClear(r.h);
        const txt = a.TessBaseAPIGetUTF8Text(r.h) orelse return null;
        defer a.TessDeleteText(txt);
        return gpa.dupe(u8, std.mem.span(txt)) catch null;
    }

    /// Cada palavra da imagem com a caixa dela (em pixels de `g`), na ordem do Tesseract.
    /// null: falhou.
    pub fn readWords(r: *Reader, gpa: std.mem.Allocator, g: *const ocr.Grey, dpi: c_int) ?Palavras {
        const a = &api;
        a.TessBaseAPISetImage(r.h, g.data.ptr, @intCast(g.w), @intCast(g.h), 1, @intCast(g.w));
        a.TessBaseAPISetSourceResolution(r.h, dpi);
        defer a.TessBaseAPIClear(r.h);
        if (a.TessBaseAPIRecognize(r.h, null) != 0) return null;
        var out: Palavras = .{};
        // Nada achado: o iterador nem existe.
        const it = a.TessBaseAPIGetIterator(r.h) orelse return out;
        defer a.TessResultIteratorDelete(it);
        const page = a.TessResultIteratorGetPageIterator(it) orelse return out;
        // As caixas guardam onde o texto de cada uma começa (o texto cresce e muda de lugar).
        var caixas: std.ArrayList(struct { x0: i32, y0: i32, x1: i32, y1: i32, ini: usize, fim: usize }) = .empty;
        defer caixas.deinit(gpa);
        while (true) {
            if (a.TessResultIteratorGetUTF8Text(it, ril_word)) |txt| {
                defer a.TessDeleteText(txt);
                var x0: c_int = 0;
                var y0: c_int = 0;
                var x1: c_int = 0;
                var y1: c_int = 0;
                const s = std.mem.span(txt);
                if (s.len > 0 and a.TessPageIteratorBoundingBox(page, ril_word, &x0, &y0, &x1, &y1) != 0) {
                    const ini = out.texto.items.len;
                    out.texto.appendSlice(gpa, s) catch {
                        out.deinit(gpa);
                        return null;
                    };
                    caixas.append(gpa, .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1, .ini = ini, .fim = out.texto.items.len }) catch {
                        out.deinit(gpa);
                        return null;
                    };
                }
            }
            if (a.TessResultIteratorNext(it, ril_word) == 0) break;
        }
        out.lista = gpa.alloc(ocr.Palavra, caixas.items.len) catch {
            out.deinit(gpa);
            return null;
        };
        for (caixas.items, out.lista) |cx, *p| p.* = .{ .x0 = cx.x0, .y0 = cx.y0, .x1 = cx.x1, .y1 = cx.y1, .texto = out.texto.items[cx.ini..cx.fim] };
        return out;
    }

    pub fn close(r: *Reader) void {
        api.TessBaseAPIEnd(r.h);
        api.TessBaseAPIDelete(r.h);
    }
};

/// As palavras de uma leitura (`Reader.readWords`): o texto de cada uma aponta para `texto`.
pub const Palavras = struct {
    lista: []ocr.Palavra = &.{},
    texto: std.ArrayList(u8) = .empty,

    pub fn deinit(p: *Palavras, gpa: std.mem.Allocator) void {
        if (p.lista.len > 0) gpa.free(p.lista);
        p.texto.deinit(gpa);
        p.* = .{};
    }
};
