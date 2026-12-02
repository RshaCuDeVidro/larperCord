//! O texto em voz alta no Windows (platform/fala.zig): o SAPI do próprio Windows
//! (ISpVoice), com as vozes instaladas nele (Configurações → Hora e idioma → Fala). As
//! interfaces COM são só os números das funções nas tabelas (sapi.h), declarados à mão;
//! tudo na thread da fala. A voz sai pela saída padrão do Windows (o SAPI toca sozinho).
const std = @import("std");

const HRESULT = i32;
const S_OK: HRESULT = 0;

const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

fn guid(a: u32, b: u16, cc: u16, d: [8]u8) Guid {
    return .{ .a = a, .b = b, .c = cc, .d = d };
}

const clsid_voice = guid(0x96749377, 0x3391, 0x11d2, .{ 0x9e, 0xe3, 0x00, 0xc0, 0x4f, 0x79, 0x73, 0x96 });
const iid_voice = guid(0x6c44df74, 0x72b9, 0x4992, .{ 0xa1, 0xec, 0xef, 0x99, 0x6e, 0x04, 0x22, 0xd4 });
const clsid_category = guid(0xa910187f, 0x0c7a, 0x45ac, .{ 0x92, 0xcc, 0x59, 0xed, 0xaf, 0xb7, 0x7b, 0x53 });
const iid_category = guid(0x2d3d3845, 0x39af, 0x4850, .{ 0xbb, 0xf9, 0x40, 0xb4, 0x97, 0x80, 0x01, 0x1d });

const clsctx_all: u32 = 0x17;
const coinit_apartmentthreaded: u32 = 2;

extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: u32) callconv(.winapi) HRESULT;
extern "ole32" fn CoCreateInstance(clsid: *const Guid, outer: ?*anyopaque, ctx: u32, iid: *const Guid, out: *?*Com) callconv(.winapi) HRESULT;
extern "ole32" fn CoTaskMemFree(p: ?*anyopaque) callconv(.winapi) void;

const Com = extern struct { vtbl: [*]const ?*const anyopaque };

fn m(comptime F: type, obj: *Com, comptime i: usize) F {
    return @ptrCast(obj.vtbl[i].?);
}

fn release(obj: ?*Com) void {
    const o = obj orelse return;
    _ = m(*const fn (*Com) callconv(.winapi) u32, o, 2)(o);
}

// Os números das funções nas tabelas (sapi.h): ISpVoice vem depois de ISpNotifySource
// (3 a 9) e ISpEventSource (10 a 12); ISpObjectToken e ISpObjectTokenCategory depois de
// ISpDataKey (3 a 14).
const Voice = struct {
    const set_voice = 18;
    const speak = 20;
    const set_rate = 28;
    const set_volume = 30;
    const wait_until_done = 32;
};
const DataKey = struct {
    const get_string_value = 6;
};
const Category = struct {
    const set_id = 15;
    const enum_tokens = 18;
};
const EnumTokens = struct {
    const next = 3;
};

const spf_async: u32 = 1;
const spf_purge_before_speak: u32 = 2;
const spf_is_not_xml: u32 = 0x10;

const voices_key = std.unicode.utf8ToUtf16LeStringLiteral("HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Speech\\Voices");

var voice: ?*Com = null;
/// A voz escolhida da última vez (não troca a cada fala).
var cur_name: [48]u8 = undefined;
var cur_name_len: usize = 0;

/// Na thread da fala: o COM e a voz do SAPI. false = sem SAPI.
pub fn open() bool {
    _ = CoInitializeEx(null, coinit_apartmentthreaded);
    var v: ?*Com = null;
    if (CoCreateInstance(&clsid_voice, null, clsctx_all, &iid_voice, &v) != S_OK or v == null) return false;
    voice = v;
    return true;
}

/// Os tokens das vozes instaladas; `each` recebe o token e o nome dele (o token só vale
/// durante a chamada).
fn eachToken(ctx: anytype, comptime each: fn (@TypeOf(ctx), *Com, []const u8) bool) void {
    var cat: ?*Com = null;
    if (CoCreateInstance(&clsid_category, null, clsctx_all, &iid_category, &cat) != S_OK or cat == null) return;
    defer release(cat);
    if (m(*const fn (*Com, [*:0]const u16, i32) callconv(.winapi) HRESULT, cat.?, Category.set_id)(cat.?, voices_key, 0) != S_OK) return;
    var list: ?*Com = null;
    if (m(*const fn (*Com, ?[*:0]const u16, ?[*:0]const u16, *?*Com) callconv(.winapi) HRESULT, cat.?, Category.enum_tokens)(cat.?, null, null, &list) != S_OK or list == null) return;
    defer release(list);
    var guard: usize = 0;
    while (guard < 256) : (guard += 1) {
        var tok: ?*Com = null;
        var got: u32 = 0;
        if (m(*const fn (*Com, u32, *?*Com, *u32) callconv(.winapi) HRESULT, list.?, EnumTokens.next)(list.?, 1, &tok, &got) != S_OK or got == 0 or tok == null) break;
        defer release(tok);
        var desc: ?[*:0]u16 = null;
        if (m(*const fn (*Com, ?[*:0]const u16, *?[*:0]u16) callconv(.winapi) HRESULT, tok.?, DataKey.get_string_value)(tok.?, null, &desc) != S_OK) continue;
        const w = desc orelse continue;
        defer CoTaskMemFree(@ptrCast(w));
        var nb: [96]u8 = undefined;
        const n = std.unicode.utf16LeToUtf8(&nb, std.mem.span(w)) catch continue;
        if (!each(ctx, tok.?, nb[0..n])) break;
    }
}

/// Os nomes das vozes instaladas ("Microsoft Maria - Portuguese (Brazil)").
pub fn voices(names: anytype, lens: anytype) usize {
    const Ctx = struct {
        names: @TypeOf(names),
        lens: @TypeOf(lens),
        n: usize = 0,
        fn f(cx: *@This(), _: *Com, name: []const u8) bool {
            if (cx.n == cx.names.len) return false;
            const k = @min(name.len, cx.names[cx.n].len);
            @memcpy(cx.names[cx.n][0..k], name[0..k]);
            cx.lens[cx.n] = @intCast(k);
            cx.n += 1;
            return true;
        }
    };
    var cx: Ctx = .{ .names = names, .lens = lens };
    eachToken(&cx, Ctx.f);
    return cx.n;
}

fn setVoice(name: []const u8) void {
    const v = voice orelse return;
    if (name.len == 0 or (cur_name_len == name.len and std.mem.eql(u8, cur_name[0..cur_name_len], name))) return;
    const Ctx = struct {
        v: *Com,
        want: []const u8,
        fn f(cx: *@This(), tok: *Com, n: []const u8) bool {
            if (!std.mem.startsWith(u8, n, cx.want)) return true;
            _ = m(*const fn (*Com, *Com) callconv(.winapi) HRESULT, cx.v, Voice.set_voice)(cx.v, tok);
            return false;
        }
    };
    var cx: Ctx = .{ .v = v, .want = name };
    eachToken(&cx, Ctx.f);
    const k = @min(name.len, cur_name.len);
    @memcpy(cur_name[0..k], name[0..k]);
    cur_name_len = k;
}

/// Fala `texto` e espera acabar (ou `stop` mudar de `gen`, que corta).
pub fn speak(texto: []const u8, nome: []const u8, velocidade: u8, volume: u8, stop: *std.atomic.Value(u32), gen: u32) void {
    const v = voice orelse return;
    setVoice(nome);
    // -10 a 10 (0 = o normal); 0 a 100.
    const rate: i32 = @divTrunc(@as(i32, velocidade) - 50, 5);
    _ = m(*const fn (*Com, i32) callconv(.winapi) HRESULT, v, Voice.set_rate)(v, rate);
    _ = m(*const fn (*Com, u16) callconv(.winapi) HRESULT, v, Voice.set_volume)(v, @min(volume, 100));
    const wide = std.unicode.utf8ToUtf16LeAllocZ(std.heap.c_allocator, texto) catch return;
    defer std.heap.c_allocator.free(wide);
    const speakFn = m(*const fn (*Com, ?[*:0]const u16, u32, ?*u32) callconv(.winapi) HRESULT, v, Voice.speak);
    if (speakFn(v, wide.ptr, spf_async | spf_is_not_xml, null) != S_OK) return;
    const waitFn = m(*const fn (*Com, u32) callconv(.winapi) HRESULT, v, Voice.wait_until_done);
    while (true) {
        const r = waitFn(v, 100);
        // S_OK: acabou; S_FALSE: ainda falando; erro: não espera mais.
        if (r == S_OK or r < 0) break;
        if (stop.load(.acquire) != gen) {
            _ = speakFn(v, null, spf_async | spf_purge_before_speak, null);
            return;
        }
    }
}
