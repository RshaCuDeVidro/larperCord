//! O corretor ortográfico do sistema, carregado só quando a correção está ligada (como o
//! Tesseract em platform/tesseract.zig): sem dependência de build e nada empacotado.
//!
//! Linux: o Hunspell (`libhunspell-1.7.so.0` e parecidos) com SDL_LoadObject, as funções
//! declaradas à mão, e os dicionários (`<nome>.aff` + `<nome>.dic`) de /usr/share/hunspell,
//! /usr/share/myspell, ~/.local/share/hunspell e da pasta `dicionarios` nas configurações
//! do app. O dicionário abre numa thread à parte (o pt_BR leva um tempo); depois, a
//! interface pergunta palavra por palavra, só com ele pronto.
//!
//! Windows: o corretor do próprio Windows (ISpellChecker, Windows 8 ou mais novo), em
//! platform/corretor_win.zig.
//!
//! Sem nada disso, a correção não marca nada e as Configurações dizem o porquê.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const ort = @import("../core/ortografia.zig");
const win = if (builtin.os.tag == .windows) @import("corretor_win.zig") else struct {};

pub const Motor = enum(u8) { nenhum, hunspell, windows };

pub const Estado = enum(u8) {
    /// Ainda não começou (a correção nunca foi ligada).
    parado,
    procurando,
    pronto,
    /// Sem o Hunspell (Linux) ou sem o corretor do Windows.
    sem_motor,
    /// O motor existe, mas nenhum dicionário do idioma.
    sem_dicionario,
    /// O dicionário existe e não abriu (arquivo estragado, codificação que o app não lê).
    falhou,
};

/// O que as Configurações mostram.
pub const Info = struct {
    estado: Estado = .parado,
    motor: Motor = .nenhum,
    /// O dicionário em uso ("pt_BR", "en-US").
    nome_buf: [32]u8 = undefined,
    nome_len: u8 = 0,
    /// Quantos dicionários existem no computador (de qualquer idioma).
    n_dics: u16 = 0,
    /// O idioma procurado (para dizer qual pacote instalar).
    lang_buf: [8]u8 = undefined,
    lang_len: u8 = 0,

    pub fn nome(i: *const Info) []const u8 {
        return i.nome_buf[0..i.nome_len];
    }

    pub fn lang(i: *const Info) []const u8 {
        return i.lang_buf[0..i.lang_len];
    }
};

fn setText(buf: []u8, len: anytype, s: []const u8) void {
    var n = @min(s.len, buf.len);
    while (n > 0 and n < s.len and (s[n] & 0xC0) == 0x80) n -= 1;
    @memcpy(buf[0..n], s[0..n]);
    len.* = @intCast(n);
}

// --- Estado compartilhado com a thread que abre o dicionário ------------------------------

var info_lock: std.atomic.Value(bool) = .init(false);
var shared: Info = .{};
var state: std.atomic.Value(Estado) = .init(.parado);
/// Sobe a cada mudança de estado: a interface refaz o que conferiu.
pub var generation: std.atomic.Value(u32) = .init(0);

fn lockIt() void {
    while (info_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
}

pub fn info() Info {
    lockIt();
    defer info_lock.store(false, .release);
    return shared;
}

fn publish(i: Info) void {
    lockIt();
    shared = i;
    info_lock.store(false, .release);
    state.store(i.estado, .release);
    _ = generation.fetchAdd(1, .release);
}

pub fn ready() bool {
    return state.load(.acquire) == .pronto;
}

pub fn busy() bool {
    return state.load(.acquire) == .procurando;
}

// --- Hunspell -------------------------------------------------------------------------------

const Handle = opaque {};

const Api = struct {
    Hunspell_create: *const fn ([*:0]const u8, [*:0]const u8) callconv(.c) ?*Handle,
    Hunspell_destroy: *const fn (*Handle) callconv(.c) void,
    Hunspell_spell: *const fn (*Handle, [*:0]const u8) callconv(.c) c_int,
    Hunspell_suggest: *const fn (*Handle, *?[*]?[*:0]u8, [*:0]const u8) callconv(.c) c_int,
    Hunspell_free_list: *const fn (*Handle, *?[*]?[*:0]u8, c_int) callconv(.c) void,
    Hunspell_get_dic_encoding: *const fn (*Handle) callconv(.c) ?[*:0]const u8,
};

const lib_names = [_][:0]const u8{ "libhunspell-1.7.so.0", "libhunspell-1.7.so", "libhunspell-1.6.so.0", "libhunspell.so" };

var api: Api = undefined;
var lib: ?*c.SDL_SharedObject = null;
var handle: ?*Handle = null;
/// O dicionário fala UTF-8 (senão, ISO 8859-1: as palavras vão e voltam convertidas).
var utf8_dic = true;

fn openLib() bool {
    if (lib != null) return true;
    if (c.SDL_getenv("LARPER_NO_HUNSPELL") != null) return false;
    for (lib_names) |name| {
        const l = c.SDL_LoadObject(name.ptr) orelse continue;
        var tmp: Api = undefined;
        var ok = true;
        inline for (@typeInfo(Api).@"struct".field_names) |fname| {
            if (c.SDL_LoadFunction(l, fname)) |p| {
                @field(tmp, fname) = @ptrCast(p);
            } else ok = false;
        }
        if (!ok) {
            c.SDL_UnloadObject(l);
            continue;
        }
        api = tmp;
        lib = l;
        return true;
    }
    return false;
}

/// Onde procurar dicionários (a pasta do app primeiro: o que a pessoa pôs lá vale).
fn dicDirs(buf: *[6][400]u8, out: *[6][]const u8, app_dir: []const u8) usize {
    var n: usize = 0;
    if (app_dir.len > 0 and app_dir.len < buf[0].len) {
        @memcpy(buf[n][0..app_dir.len], app_dir);
        out[n] = buf[n][0..app_dir.len];
        n += 1;
    }
    if (c.SDL_getenv("XDG_DATA_HOME")) |x| {
        const dh = std.mem.span(x);
        if (dh.len > 0) if (std.fmt.bufPrint(&buf[n], "{s}/hunspell", .{dh})) |p| {
            out[n] = p;
            n += 1;
        } else |_| {};
    }
    if (c.SDL_getenv("HOME")) |h| {
        if (std.fmt.bufPrint(&buf[n], "{s}/.local/share/hunspell", .{std.mem.span(h)})) |p| {
            out[n] = p;
            n += 1;
        } else |_| {}
    }
    for ([_][]const u8{ "/usr/share/hunspell", "/usr/share/myspell", "/usr/share/myspell/dicts" }) |d| {
        if (n == out.len) break;
        @memcpy(buf[n][0..d.len], d);
        out[n] = buf[n][0..d.len];
        n += 1;
    }
    return n;
}

const max_dics = 96;
const Dic = struct { name: [40]u8 = undefined, name_len: u8 = 0, dir: u8 = 0 };

/// Os dicionários de cada pasta (o `.dic` com o `.aff` do lado). O mesmo nome em duas
/// pastas vale o da primeira.
fn listDics(dirs: []const []const u8, out: *[max_dics]Dic) usize {
    var n: usize = 0;
    for (dirs, 0..) |dir, di| {
        var pb: [420]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pb, "{s}", .{dir}, 0) catch continue;
        var count: c_int = 0;
        const list = c.SDL_GlobDirectory(path.ptr, "*.dic", 0, &count) orelse continue;
        defer c.SDL_free(@ptrCast(list));
        for (0..@intCast(@max(count, 0))) |i| {
            const file = std.mem.span(list[i] orelse continue);
            const base = std.fs.path.basename(file);
            if (!std.mem.endsWith(u8, base, ".dic")) continue;
            const name = base[0 .. base.len - 4];
            if (name.len == 0 or name.len > 40 or n == max_dics) continue;
            // Sem o .aff do lado não abre.
            var ab: [480]u8 = undefined;
            const aff = std.fmt.bufPrintSentinel(&ab, "{s}/{s}.aff", .{ dir, name }, 0) catch continue;
            if (!c.SDL_GetPathInfo(aff.ptr, null)) continue;
            var dup = false;
            for (out[0..n]) |*d| {
                if (std.mem.eql(u8, d.name[0..d.name_len], name)) dup = true;
            }
            if (dup) continue;
            @memcpy(out[n].name[0..name.len], name);
            out[n].name_len = @intCast(name.len);
            out[n].dir = @intCast(di);
            n += 1;
        }
    }
    return n;
}

// --- Abrir ----------------------------------------------------------------------------------

/// O pedido da interface: os idiomas em ordem e a pasta de dicionários do app.
const Pedido = struct {
    wants_buf: [4][2][8]u8 = undefined,
    wants_len: [4][2]u8 = @splat(.{ 0, 0 }),
    n_wants: u8 = 0,
    app_dir_buf: [400]u8 = undefined,
    app_dir_len: u16 = 0,

    fn wants(p: *const Pedido, out: *[4]ort.Want) []ort.Want {
        for (0..p.n_wants) |i| out[i] = .{ .lang = p.wants_buf[i][0][0..p.wants_len[i][0]], .country = p.wants_buf[i][1][0..p.wants_len[i][1]] };
        return out[0..p.n_wants];
    }
};
var pedido: Pedido = .{};

/// Procura o motor e abre o dicionário do primeiro idioma de `wants` que tiver um (só na
/// thread da interface; o Hunspell abre numa thread à parte). Chamado de novo (o idioma
/// mudou), fecha o que estava aberto e abre o novo.
pub fn start(wants: []const ort.Want, app_dir: []const u8) void {
    if (busy()) return;
    var p: Pedido = .{};
    for (wants[0..@min(wants.len, 4)]) |w| {
        const i = p.n_wants;
        setText(&p.wants_buf[i][0], &p.wants_len[i][0], w.lang);
        setText(&p.wants_buf[i][1], &p.wants_len[i][1], w.country);
        p.n_wants += 1;
    }
    setText(&p.app_dir_buf, &p.app_dir_len, app_dir);
    pedido = p;
    // A interface para de perguntar antes de o dicionário velho fechar.
    state.store(.procurando, .release);
    if (builtin.os.tag == .windows) {
        // O corretor do Windows abre rápido (o dicionário fica com o sistema) e é COM:
        // na thread da interface mesmo.
        loadWindows();
        return;
    }
    const t = std.Thread.spawn(.{}, loadThread, .{}) catch {
        publish(.{ .estado = .falhou, .motor = .hunspell });
        return;
    };
    t.detach();
}

fn loadThread() void {
    var i: Info = .{ .estado = .procurando, .motor = .hunspell };
    defer publish(i);
    if (handle) |h| api.Hunspell_destroy(h);
    handle = null;
    var wb: [4]ort.Want = undefined;
    const wants = pedido.wants(&wb);
    if (wants.len > 0) setText(&i.lang_buf, &i.lang_len, wants[0].lang);
    if (!openLib()) {
        i.estado = .sem_motor;
        i.motor = .nenhum;
        return;
    }
    var db: [6][400]u8 = undefined;
    var dl: [6][]const u8 = undefined;
    const dirs = dl[0..dicDirs(&db, &dl, pedido.app_dir_buf[0..pedido.app_dir_len])];
    var dics: [max_dics]Dic = undefined;
    const n = listDics(dirs, &dics);
    i.n_dics = @intCast(n);
    var names: [max_dics][]const u8 = undefined;
    for (dics[0..n], 0..) |*d, k| names[k] = d.name[0..d.name_len];
    const k = ort.pick(names[0..n], wants) orelse {
        i.estado = .sem_dicionario;
        return;
    };
    const d = &dics[k];
    var ab: [480]u8 = undefined;
    var dbuf: [480]u8 = undefined;
    const aff = std.fmt.bufPrintSentinel(&ab, "{s}/{s}.aff", .{ dirs[d.dir], names[k] }, 0) catch {
        i.estado = .falhou;
        return;
    };
    const dic = std.fmt.bufPrintSentinel(&dbuf, "{s}/{s}.dic", .{ dirs[d.dir], names[k] }, 0) catch {
        i.estado = .falhou;
        return;
    };
    setText(&i.nome_buf, &i.nome_len, names[k]);
    const h = api.Hunspell_create(aff.ptr, dic.ptr) orelse {
        i.estado = .falhou;
        return;
    };
    const enc = if (api.Hunspell_get_dic_encoding(h)) |e| std.mem.span(e) else "UTF-8";
    if (std.ascii.eqlIgnoreCase(enc, "UTF-8") or std.ascii.eqlIgnoreCase(enc, "UTF8")) {
        utf8_dic = true;
    } else if (std.ascii.startsWithIgnoreCase(enc, "ISO8859-1") or std.ascii.startsWithIgnoreCase(enc, "ISO-8859-1") or std.ascii.startsWithIgnoreCase(enc, "ISO8859-15")) {
        utf8_dic = false;
    } else {
        // Outra codificação (KOI8-R, ISO 8859-2…): o app não converte.
        api.Hunspell_destroy(h);
        i.estado = .falhou;
        return;
    }
    handle = h;
    i.estado = .pronto;
}

fn loadWindows() void {
    var i: Info = .{ .estado = .procurando, .motor = .windows };
    defer publish(i);
    if (builtin.os.tag != .windows) return;
    var wb: [4]ort.Want = undefined;
    const wants = pedido.wants(&wb);
    if (wants.len > 0) setText(&i.lang_buf, &i.lang_len, wants[0].lang);
    var nb: [32]u8 = undefined;
    const r = win.open(wants, &nb);
    i.n_dics = r.n_langs;
    switch (r.result) {
        .ok => {
            setText(&i.nome_buf, &i.nome_len, r.name);
            i.estado = .pronto;
        },
        .no_engine => {
            i.estado = .sem_motor;
            i.motor = .nenhum;
        },
        .no_language => i.estado = .sem_dicionario,
    }
}

// --- Conferir ---------------------------------------------------------------------------------

/// A palavra para o dicionário em ISO 8859-1 (null: tem letra que não cabe nele).
fn toLatin1(out: []u8, word: []const u8) ?[:0]const u8 {
    var n: usize = 0;
    var it = (std.unicode.Utf8View.init(word) catch return null).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp > 0xFF or n + 1 >= out.len) return null;
        out[n] = @intCast(cp);
        n += 1;
    }
    out[n] = 0;
    return out[0..n :0];
}

fn fromLatin1(out: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    for (s) |b| {
        const len = std.unicode.utf8Encode(b, out[n..]) catch break;
        n += len;
        if (n + 2 > out.len) break;
    }
    return out[0..n];
}

/// A palavra está certa? null = o corretor não está pronto (nada se marca).
pub fn check(word: []const u8) ?bool {
    if (!ready()) return null;
    if (builtin.os.tag == .windows) return win.check(word);
    const h = handle orelse return null;
    var b: [ort.max_word * 2 + 2]u8 = undefined;
    const z: [:0]const u8 = if (utf8_dic)
        std.fmt.bufPrintSentinel(&b, "{s}", .{word}, 0) catch return null
    else
        toLatin1(&b, word) orelse return null;
    return api.Hunspell_spell(h, z.ptr) != 0;
}

pub const max_sugestoes = 8;
pub const Sugestoes = struct {
    buf: [max_sugestoes][ort.max_word * 2]u8 = undefined,
    lens: [max_sugestoes]u8 = @splat(0),
    n: usize = 0,

    pub fn get(s: *const Sugestoes, i: usize) []const u8 {
        return s.buf[i][0..s.lens[i]];
    }

    pub fn push(s: *Sugestoes, word: []const u8) void {
        if (s.n == max_sugestoes or word.len == 0 or word.len > s.buf[0].len) return;
        for (0..s.n) |i| if (std.mem.eql(u8, s.get(i), word)) return;
        @memcpy(s.buf[s.n][0..word.len], word);
        s.lens[s.n] = @intCast(word.len);
        s.n += 1;
    }
};

/// As sugestões do dicionário para `word` (até 8), melhores primeiro.
pub fn suggest(word: []const u8, out: *Sugestoes) void {
    out.n = 0;
    if (!ready()) return;
    if (builtin.os.tag == .windows) return win.suggest(word, out);
    const h = handle orelse return;
    var b: [ort.max_word * 2 + 2]u8 = undefined;
    const z: [:0]const u8 = if (utf8_dic)
        std.fmt.bufPrintSentinel(&b, "{s}", .{word}, 0) catch return
    else
        toLatin1(&b, word) orelse return;
    var list: ?[*]?[*:0]u8 = null;
    const n = api.Hunspell_suggest(h, &list, z.ptr);
    if (n <= 0) return;
    defer api.Hunspell_free_list(h, &list, n);
    const items = list orelse return;
    for (0..@intCast(n)) |i| {
        const s = std.mem.span(items[i] orelse continue);
        if (utf8_dic) {
            if (std.unicode.utf8ValidateSlice(s)) out.push(s);
        } else {
            var ub: [ort.max_word * 2]u8 = undefined;
            out.push(fromLatin1(&ub, s));
        }
    }
}
