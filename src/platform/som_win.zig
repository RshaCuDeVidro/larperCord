//! O som da tela no Windows: o loopback do WASAPI. Do Windows build 20348 em diante, o
//! loopback de processos excluindo a árvore do larperCord (ActivateAudioInterfaceAsync com
//! "VAD\Process_Loopback"): a call que o app toca não volta para a call pela transmissão.
//! Antes disso, o loopback da saída padrão inteira (aí a call vai junto; a documentação
//! avisa). As interfaces COM são só os números das funções nas tabelas (audioclient.h,
//! mmdeviceapi.h), declarados à mão; o mmdevapi carrega na hora.
//!
//! Lido a cada volta da thread da tela (`poll`), sem thread própria: o buffer de 200 ms do
//! WASAPI dá folga para as voltas de 16 a 33 ms dela. Vai para a fila do som da tela
//! (core/tela_audio.zig) em f32 de quantos canais e da frequência que vier. Só compila no
//! Windows.
const std = @import("std");
const tela_audio = @import("../core/tela_audio.zig");

const HRESULT = i32;
const S_OK: HRESULT = 0;
const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

fn guid(a: u32, b: u16, cc: u16, d: [8]u8) Guid {
    return .{ .a = a, .b = b, .c = cc, .d = d };
}

const IID_IUnknown = guid(0x00000000, 0x0000, 0x0000, .{ 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 });
const IID_IAgileObject = guid(0x94EA2B94, 0xE9CC, 0x49E0, .{ 0xC0, 0xFF, 0xEE, 0x64, 0xCA, 0x8F, 0x5B, 0x90 });
const IID_ICompletionHandler = guid(0x41D949AB, 0x9862, 0x444A, .{ 0x80, 0xF6, 0xC2, 0x61, 0x33, 0x4D, 0xA5, 0xEB });
const IID_IAudioClient = guid(0x1CB9AD4C, 0xDBFA, 0x4C32, .{ 0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2 });
const IID_IAudioCaptureClient = guid(0xC8ADBD64, 0xE71E, 0x48A0, .{ 0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17 });
const CLSID_MMDeviceEnumerator = guid(0xBCDE0395, 0xE52F, 0x467C, .{ 0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E });
const IID_IMMDeviceEnumerator = guid(0xA95664D2, 0x9614, 0x4F35, .{ 0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6 });

const CLSCTX_ALL: u32 = 0x17;
const AUDCLNT_STREAMFLAGS_LOOPBACK: u32 = 0x00020000;
const AUDCLNT_STREAMFLAGS_EVENTCALLBACK: u32 = 0x00040000;
const AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM: u32 = 0x80000000;
const AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY: u32 = 0x08000000;
const AUDCLNT_BUFFERFLAGS_SILENT: u32 = 0x2;
const VT_BLOB: u16 = 65;
const buffer_100ns: i64 = 2_000_000;

extern "kernel32" fn LoadLibraryW(nome: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(m: *anyopaque, nome: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "kernel32" fn CreateEventW(attr: ?*anyopaque, manual: i32, inicial: i32, nome: ?[*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn CloseHandle(h: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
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

fn w(comptime s: []const u8) [*:0]const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(s);
}

const WaveFormat = extern struct { tag: u16, canais: u16, hz: u32, bps: u32, bloco: u16, bits: u16, extra: u16 };

/// O número do build do Windows (RtlGetVersion: a versão de verdade, sem o manifesto mentir).
fn build() u32 {
    const nt = LoadLibraryW(w("ntdll.dll")) orelse return 0;
    const f: *const fn (*[284]u8) callconv(.winapi) i32 = @ptrCast(GetProcAddress(nt, "RtlGetVersion") orelse return 0);
    var info: [284]u8 align(4) = @splat(0);
    std.mem.writeInt(u32, info[0..4], info.len, .little);
    if (f(&info) != 0) return 0;
    return std.mem.readInt(u32, info[12..16], .little);
}

// --- A espera do ActivateAudioInterfaceAsync ------------------------------------------

/// O objeto COM que o Windows chama quando a ativação termina (ágil: qualquer thread).
const Espera = extern struct {
    vtbl: *const [4]?*const anyopaque,
    refs: u32 = 1,
    pronto: u32 = 0,

    const tabela = [4]?*const anyopaque{ @ptrCast(&queryInterface), @ptrCast(&addRef), @ptrCast(&releaseF), @ptrCast(&completed) };

    fn queryInterface(self: *Espera, iid: *const Guid, out: *?*anyopaque) callconv(.winapi) HRESULT {
        if (std.meta.eql(iid.*, IID_IUnknown) or std.meta.eql(iid.*, IID_IAgileObject) or std.meta.eql(iid.*, IID_ICompletionHandler)) {
            _ = @atomicRmw(u32, &self.refs, .Add, 1, .acq_rel);
            out.* = self;
            return S_OK;
        }
        out.* = null;
        return @bitCast(@as(u32, 0x80004002));
    }
    fn addRef(self: *Espera) callconv(.winapi) u32 {
        return @atomicRmw(u32, &self.refs, .Add, 1, .acq_rel) + 1;
    }
    fn releaseF(self: *Espera) callconv(.winapi) u32 {
        // No heap: a ativação pode terminar depois de quem esperou desistir.
        const n = @atomicRmw(u32, &self.refs, .Sub, 1, .acq_rel) - 1;
        if (n == 0) std.heap.c_allocator.destroy(self);
        return n;
    }
    fn completed(self: *Espera, _: ?*Com) callconv(.winapi) HRESULT {
        @atomicStore(u32, &self.pronto, 1, .release);
        return S_OK;
    }
};

const Ativa = *const fn ([*:0]const u16, *const Guid, *const anyopaque, *Espera, *?*Com) callconv(.winapi) HRESULT;

/// O loopback de processos sem a árvore do larperCord (null: não deu).
fn semNos() ?*Com {
    if (build() < 20348) return null;
    const mm = LoadLibraryW(w("mmdevapi.dll")) orelse return null;
    const ativa: Ativa = @ptrCast(GetProcAddress(mm, "ActivateAudioInterfaceAsync") orelse return null);
    var params: extern struct { tipo: u32, pid: u32, modo: u32 } = .{ .tipo = 1, .pid = GetCurrentProcessId(), .modo = 1 };
    var pv: [24]u8 align(8) = @splat(0);
    std.mem.writeInt(u16, pv[0..2], VT_BLOB, .little);
    std.mem.writeInt(u32, pv[8..12], @sizeOf(@TypeOf(params)), .little);
    std.mem.writeInt(usize, pv[16..24], @intFromPtr(&params), .little);
    const espera = std.heap.c_allocator.create(Espera) catch return null;
    espera.* = .{ .vtbl = &Espera.tabela };
    // A nossa referência sai no fim; a da ativação, quando ela soltar.
    defer _ = Espera.releaseF(espera);
    var op: ?*Com = null;
    if (ativa(w("VAD\\Process_Loopback"), &IID_IAudioClient, &pv, espera, &op) != S_OK or op == null) return null;
    defer release(op);
    var n: u32 = 0;
    while (@atomicLoad(u32, &espera.pronto, .acquire) == 0 and n < 300) : (n += 1) Sleep(10);
    if (@atomicLoad(u32, &espera.pronto, .acquire) == 0) return null;
    var hr: HRESULT = -1;
    var unk: ?*Com = null;
    if (m(*const fn (*Com, *HRESULT, *?*Com) callconv(.winapi) HRESULT, op.?, 3)(op.?, &hr, &unk) != S_OK or hr != S_OK or unk == null) return null;
    defer release(unk);
    var cli: ?*Com = null;
    if (m(*const fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT, unk.?, 0)(unk.?, &IID_IAudioClient, &cli) != S_OK) return null;
    return cli;
}

pub const Som = struct {
    cli: *Com,
    cap: *Com,
    evento: ?*anyopaque,
    canais: u16,
    hz: u32,
    float: bool,
    fila: *tela_audio.Fila,
    trava: *tela_audio.Trava,
    /// Sem a nossa call (o loopback de processos).
    sem_call: bool,
    tmp: [4096]f32 = undefined,

    pub fn abre(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava) !*Som {
        _ = CoInitializeEx(null, 0);
        var formato = WaveFormat{ .tag = 1, .canais = 2, .hz = 48000, .bps = 192000, .bloco = 4, .bits = 16, .extra = 0 };
        var fmt_ptr: *const WaveFormat = &formato;
        var mix: ?*WaveFormat = null;
        defer if (mix) |x| CoTaskMemFree(x);
        var sem_call = true;
        const cli = semNos() orelse blk: {
            sem_call = false;
            var en: ?*Com = null;
            if (CoCreateInstance(&CLSID_MMDeviceEnumerator, null, CLSCTX_ALL, &IID_IMMDeviceEnumerator, &en) != S_OK or en == null) return error.SemSom;
            defer release(en);
            var dev: ?*Com = null;
            if (m(*const fn (*Com, u32, u32, *?*Com) callconv(.winapi) HRESULT, en.?, 4)(en.?, 0, 0, &dev) != S_OK or dev == null) return error.SemSom;
            defer release(dev);
            var c: ?*Com = null;
            if (m(*const fn (*Com, *const Guid, u32, ?*anyopaque, *?*Com) callconv(.winapi) HRESULT, dev.?, 3)(dev.?, &IID_IAudioClient, CLSCTX_ALL, null, &c) != S_OK or c == null) return error.SemSom;
            if (m(*const fn (*Com, *?*WaveFormat) callconv(.winapi) HRESULT, c.?, 8)(c.?, &mix) != S_OK or mix == null) {
                release(c);
                return error.SemSom;
            }
            fmt_ptr = mix.?;
            break :blk c.?;
        };
        errdefer release(cli);
        const flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK | (if (sem_call) AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY else 0);
        if (m(*const fn (*Com, u32, u32, i64, i64, *const WaveFormat, ?*const Guid) callconv(.winapi) HRESULT, cli, 3)(cli, 0, flags, buffer_100ns, 0, fmt_ptr, null) != S_OK) return error.SemSom;
        const ev = CreateEventW(null, 0, 0, null);
        errdefer _ = CloseHandle(ev);
        if (ev) |e| _ = m(*const fn (*Com, *anyopaque) callconv(.winapi) HRESULT, cli, 13)(cli, e);
        var cap: ?*Com = null;
        if (m(*const fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT, cli, 14)(cli, &IID_IAudioCaptureClient, &cap) != S_OK or cap == null) return error.SemSom;
        errdefer release(cap);
        // O formato: PCM ou float, direto ou no WAVEFORMATEXTENSIBLE (o subtipo começa no byte 24).
        const f = fmt_ptr.*;
        var float = f.tag == 3;
        if (f.tag == 0xFFFE) {
            const sub = @as([*]const u8, @ptrCast(fmt_ptr))[24..28];
            float = std.mem.readInt(u32, sub[0..4], .little) == 3;
        }
        if (!(float and f.bits == 32) and !(!float and f.bits == 16)) return error.SemSom;
        if (m(*const fn (*Com) callconv(.winapi) HRESULT, cli, 10)(cli) != S_OK) return error.SemSom;
        const s = try gpa.create(Som);
        s.* = .{ .cli = cli, .cap = cap.?, .evento = ev, .canais = f.canais, .hz = f.hz, .float = float, .fila = fila, .trava = trava, .sem_call = sem_call };
        return s;
    }

    pub fn fecha(s: *Som, gpa: std.mem.Allocator) void {
        _ = m(*const fn (*Com) callconv(.winapi) HRESULT, s.cli, 11)(s.cli);
        release(s.cap);
        release(s.cli);
        _ = CloseHandle(s.evento);
        gpa.destroy(s);
    }

    /// Lê o que chegou desde a última volta.
    pub fn poll(s: *Som) void {
        const Prox = *const fn (*Com, *u32) callconv(.winapi) HRESULT;
        const Pega = *const fn (*Com, *?[*]u8, *u32, *u32, ?*u64, ?*u64) callconv(.winapi) HRESULT;
        const Solta = *const fn (*Com, u32) callconv(.winapi) HRESULT;
        var voltas: u32 = 0;
        while (voltas < 64) : (voltas += 1) {
            var n: u32 = 0;
            if (m(Prox, s.cap, 5)(s.cap, &n) != S_OK or n == 0) return;
            var dados: ?[*]u8 = null;
            var quadros: u32 = 0;
            var flags: u32 = 0;
            if (m(Pega, s.cap, 3)(s.cap, &dados, &quadros, &flags, null, null) != S_OK) return;
            defer _ = m(Solta, s.cap, 4)(s.cap, quadros);
            const ch: usize = s.canais;
            if (ch == 0) continue;
            var i: usize = 0;
            const total = @as(usize, quadros) * ch;
            while (i < total) {
                const k = @min(s.tmp.len - s.tmp.len % ch, total - i);
                for (0..k) |j| {
                    s.tmp[j] = if (flags & AUDCLNT_BUFFERFLAGS_SILENT != 0 or dados == null) 0 else if (s.float)
                        @as([*]align(1) const f32, @ptrCast(dados.?))[i + j]
                    else
                        @as(f32, @floatFromInt(@as([*]align(1) const i16, @ptrCast(dados.?))[i + j])) / 32768.0;
                }
                s.trava.lock();
                s.fila.poeF32(s.tmp[0..k], ch, s.hz);
                s.trava.unlock();
                i += k;
            }
        }
    }
};
