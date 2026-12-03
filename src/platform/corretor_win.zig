//! O corretor ortográfico do Windows (a API de correção do Windows 8 em diante,
//! spellcheck.h), para platform/corretor.zig. As interfaces COM são só os números das
//! funções na tabela de cada uma, declarados à mão; tudo na thread da interface. Os
//! dicionários são os idiomas que o Windows tem instalados (Configurações → Hora e
//! idioma → Idioma); o dicionário pessoal do app fica à parte (core/ortografia.zig).
const std = @import("std");
const ort = @import("../core/ortografia.zig");

const HRESULT = i32;
const S_OK: HRESULT = 0;

const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

fn guid(a: u32, b: u16, cc: u16, d: [8]u8) Guid {
    return .{ .a = a, .b = b, .c = cc, .d = d };
}

const clsid_factory = guid(0x7ab36653, 0x1796, 0x484b, .{ 0xbd, 0xfa, 0xe7, 0x4f, 0x1d, 0xb7, 0xc1, 0xdc });
const iid_factory = guid(0x8e018a9d, 0x2415, 0x4677, .{ 0xbf, 0x08, 0x79, 0x4e, 0xa6, 0x1f, 0x94, 0xbb });

const clsctx_inproc_server: u32 = 1;
const coinit_apartmentthreaded: u32 = 2;

extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: u32) callconv(.winapi) HRESULT;
extern "ole32" fn CoCreateInstance(clsid: *const Guid, outer: ?*anyopaque, ctx: u32, iid: *const Guid, out: *?*Com) callconv(.winapi) HRESULT;
extern "ole32" fn CoTaskMemFree(p: ?*anyopaque) callconv(.winapi) void;

/// Um objeto COM qualquer: só a tabela de funções.
const Com = extern struct { vtbl: [*]const ?*const anyopaque };

fn m(comptime F: type, obj: *Com, comptime i: usize) F {
    return @ptrCast(obj.vtbl[i].?);
}

fn release(obj: ?*Com) void {
    const o = obj orelse return;
    _ = m(*const fn (*Com) callconv(.winapi) u32, o, 2)(o);
}

// Os números das funções nas tabelas (spellcheck.h e objidl.h).
const Factory = struct {
    const get_supported_languages = 3;
    const create_spell_checker = 5;
};
const Checker = struct {
    const check = 4;
    const suggest = 5;
};
const EnumErrors = struct {
    const next = 3;
};
const EnumString = struct {
    const next = 3;
};

const Wide = [*:0]const u16;

var factory: ?*Com = null;
var checker: ?*Com = null;
var com_ready = false;

/// UTF-8 → UTF-16 com o zero no fim (null: não cabe ou não é UTF-8).
fn wide(out: []u16, s: []const u8) ?[:0]const u16 {
    if (out.len == 0) return null;
    const n = std.unicode.utf8ToUtf16Le(out[0 .. out.len - 1], s) catch return null;
    out[n] = 0;
    return out[0..n :0];
}

/// UTF-16 do Windows → UTF-8 (cortado no que cabe).
fn narrow(out: []u8, s: Wide) []const u8 {
    const w = std.mem.span(s);
    const n = std.unicode.utf16LeToUtf8(out, w) catch return "";
    return out[0..n];
}

pub const Result = enum { ok, no_engine, no_language };
pub const Opened = struct { result: Result, name: []const u8 = "", n_langs: u16 = 0 };

/// Abre o corretor do primeiro idioma de `wants` que o Windows tiver. `name_buf` guarda o
/// nome dele ("pt-BR").
pub fn open(wants: []const ort.Want, name_buf: []u8) Opened {
    if (!com_ready) {
        // Já iniciado pelo SDL (ou em outro modo): segue com o que estiver.
        _ = CoInitializeEx(null, coinit_apartmentthreaded);
        com_ready = true;
    }
    release(checker);
    checker = null;
    if (factory == null) {
        var f: ?*Com = null;
        if (CoCreateInstance(&clsid_factory, null, clsctx_inproc_server, &iid_factory, &f) != S_OK or f == null) return .{ .result = .no_engine };
        factory = f;
    }
    const fac = factory.?;
    // Os idiomas que o Windows tem ("en-US", "pt-BR"…).
    var langs: ?*Com = null;
    if (m(*const fn (*Com, *?*Com) callconv(.winapi) HRESULT, fac, Factory.get_supported_languages)(fac, &langs) != S_OK or langs == null) return .{ .result = .no_engine };
    defer release(langs);
    var names_buf: [32][24]u8 = undefined;
    var names: [32][]const u8 = undefined;
    var n: usize = 0;
    while (n < names.len) {
        var s: ?Wide = null;
        var got: u32 = 0;
        if (m(*const fn (*Com, u32, *?Wide, *u32) callconv(.winapi) HRESULT, langs.?, EnumString.next)(langs.?, 1, &s, &got) != S_OK or got == 0) break;
        const w = s orelse break;
        defer CoTaskMemFree(@ptrCast(@constCast(w)));
        const t = narrow(&names_buf[n], w);
        if (t.len == 0) continue;
        names[n] = t;
        n += 1;
    }
    const k = ort.pick(names[0..n], wants) orelse return .{ .result = .no_language, .n_langs = @intCast(n) };
    var tb: [32]u16 = undefined;
    const tag = wide(&tb, names[k]) orelse return .{ .result = .no_language, .n_langs = @intCast(n) };
    var sc: ?*Com = null;
    if (m(*const fn (*Com, Wide, *?*Com) callconv(.winapi) HRESULT, fac, Factory.create_spell_checker)(fac, tag.ptr, &sc) != S_OK or sc == null) return .{ .result = .no_language, .n_langs = @intCast(n) };
    checker = sc;
    const name_len = @min(names[k].len, name_buf.len);
    @memcpy(name_buf[0..name_len], names[k][0..name_len]);
    return .{ .result = .ok, .name = name_buf[0..name_len], .n_langs = @intCast(n) };
}

/// A palavra está certa? null: sem corretor aberto.
pub fn check(word: []const u8) ?bool {
    const sc = checker orelse return null;
    var wb: [ort.max_word * 2 + 2]u16 = undefined;
    const w = wide(&wb, word) orelse return null;
    var errs: ?*Com = null;
    if (m(*const fn (*Com, Wide, *?*Com) callconv(.winapi) HRESULT, sc, Checker.check)(sc, w.ptr, &errs) != S_OK or errs == null) return null;
    defer release(errs);
    var e: ?*Com = null;
    // S_OK com um erro: a palavra está errada; S_FALSE: nenhum.
    const r = m(*const fn (*Com, *?*Com) callconv(.winapi) HRESULT, errs.?, EnumErrors.next)(errs.?, &e);
    if (r == S_OK and e != null) {
        release(e);
        return false;
    }
    return true;
}

/// As sugestões do Windows para `word`, no `out` de platform/corretor.zig (`push`).
pub fn suggest(word: []const u8, out: anytype) void {
    const sc = checker orelse return;
    var wb: [ort.max_word * 2 + 2]u16 = undefined;
    const w = wide(&wb, word) orelse return;
    var list: ?*Com = null;
    if (m(*const fn (*Com, Wide, *?*Com) callconv(.winapi) HRESULT, sc, Checker.suggest)(sc, w.ptr, &list) != S_OK or list == null) return;
    defer release(list);
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        var s: ?Wide = null;
        var got: u32 = 0;
        if (m(*const fn (*Com, u32, *?Wide, *u32) callconv(.winapi) HRESULT, list.?, EnumString.next)(list.?, 1, &s, &got) != S_OK or got == 0) break;
        const ws = s orelse break;
        defer CoTaskMemFree(@ptrCast(@constCast(ws)));
        var ub: [ort.max_word * 2]u8 = undefined;
        out.push(narrow(&ub, ws));
    }
}
