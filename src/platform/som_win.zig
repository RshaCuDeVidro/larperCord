//! O som da tela no Windows: o loopback do WASAPI, numa thread só dele, com o COM dela
//! (multithread), que espera o evento do WASAPI e então tira os pacotes, como o Windows quer
//! (um cliente de evento que nunca espera não tem garantia de receber nada). O que chega vai
//! para a fila do som da tela (core/tela_audio.zig), sob a trava dela, em f32 de quantos
//! canais e da frequência que vier; net/tela_envia.zig e a conexão não mudam.
//!
//! Do Windows build 20348 em diante, o loopback de processos (ActivateAudioInterfaceAsync
//! com "VAD\Process_Loopback"): compartilhando uma janela, só a árvore do programa dela (o
//! pid do GetWindowThreadProcessId; num app da loja, o da janela de dentro da moldura do
//! ApplicationFrameHost); numa tela inteira, ou se o do programa não abrir, tudo menos a
//! árvore do larperCord (a call que o app toca não volta para a call pela transmissão). A
//! ordem é de core/som_app.zig `tentativasWindows`. Pede float de 32 bits a 48 kHz estéreo
//! e, recusado, PCM de 16 bits, num cliente novo (um IAudioClient que recusou o Initialize
//! não aceita outro). Qualquer passo dele que falhe (ativação, Initialize, SetEventHandle,
//! GetService, Start) leva ao próximo, e por fim ao loopback da saída padrão inteira, no
//! formato da mistura (aí a call vai junto; a documentação avisa). Antes do 20348 só há ele.
//!
//! As interfaces COM são só os números das funções nas tabelas (audioclient.h,
//! mmdeviceapi.h), declarados à mão; o mmdevapi carrega na hora. Cada passo que recusa diz
//! qual foi e com que HRESULT (core/tela_som.zig `Motivo`). Uma falha no meio (a saída padrão
//! mudou: o AUDCLNT_E_DEVICE_INVALIDATED vem em toda chamada daí em diante) termina a thread
//! com o porquê, que `poll` entrega; quem chama fecha e abre tudo de novo, com um cliente
//! novo (parar e começar o mesmo cliente pode deixar o loopback de processos vazio para
//! sempre). Só compila no Windows.
const std = @import("std");
const tela_audio = @import("../core/tela_audio.zig");
const tela_som = @import("../core/tela_som.zig");
const som_app = @import("../core/som_app.zig");
const Motivo = tela_som.Motivo;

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
const COINIT_MULTITHREADED: u32 = 0;
const AUDCLNT_STREAMFLAGS_LOOPBACK: u32 = 0x00020000;
const AUDCLNT_STREAMFLAGS_EVENTCALLBACK: u32 = 0x00040000;
const AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM: u32 = 0x80000000;
const AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY: u32 = 0x08000000;
const AUDCLNT_BUFFERFLAGS_SILENT: u32 = 0x2;
const VT_BLOB: u16 = 65;
const WAIT_OBJECT_0: u32 = 0;
const WAIT_FAILED: u32 = 0xFFFF_FFFF;
const INFINITE: u32 = 0xFFFF_FFFF;
const THREAD_PRIORITY_HIGHEST: i32 = 2;
const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
/// O buffer pedido ao WASAPI: 50 ms (em unidades de 100 ns).
const buffer_100ns: i64 = 500_000;
/// A espera máxima pelo evento: drena também quando ela acaba, então nem um evento que não
/// vem deixa o buffer de 50 ms transbordar.
const espera_ms: u32 = 20;
/// Quanto a ativação do loopback de processos pode demorar.
const ativacao_ms: u32 = 5000;

extern "kernel32" fn LoadLibraryW(nome: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(m: *anyopaque, nome: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "kernel32" fn CreateEventW(attr: ?*anyopaque, manual: i32, inicial: i32, nome: ?[*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn SetEvent(h: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(h: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn WaitForSingleObject(h: ?*anyopaque, ms: u32) callconv(.winapi) u32;
extern "kernel32" fn WaitForMultipleObjects(n: u32, hs: [*]const ?*anyopaque, todos: i32, ms: u32) callconv(.winapi) u32;
extern "kernel32" fn GetCurrentThread() callconv(.winapi) ?*anyopaque;
extern "kernel32" fn SetThreadPriority(t: ?*anyopaque, prioridade: i32) callconv(.winapi) i32;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn OpenProcess(acesso: u32, herda: i32, pid: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn QueryFullProcessImageNameW(h: ?*anyopaque, flags: u32, nome: [*]u16, tam: *u32) callconv(.winapi) i32;
extern "kernel32" fn CreateToolhelp32Snapshot(flags: u32, pid: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn Process32FirstW(snap: ?*anyopaque, pe: *ProcEntry) callconv(.winapi) i32;
extern "kernel32" fn Process32NextW(snap: ?*anyopaque, pe: *ProcEntry) callconv(.winapi) i32;
extern "user32" fn GetWindowThreadProcessId(h: ?*anyopaque, pid: ?*u32) callconv(.winapi) u32;
extern "user32" fn EnumChildWindows(pai: ?*anyopaque, cb: *const fn (?*anyopaque, isize) callconv(.winapi) i32, lp: isize) callconv(.winapi) i32;
extern "user32" fn GetWindowTextW(h: ?*anyopaque, buf: [*]u16, n: i32) callconv(.winapi) i32;
extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: u32) callconv(.winapi) HRESULT;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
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

/// O WAVEFORMATEX de um dos formatos pedidos (core/tela_som.zig `pedidos`).
fn formatoDe(p: tela_som.Wave) WaveFormat {
    const bloco: u16 = p.canais * (p.bits / 8);
    return .{ .tag = p.tag, .canais = p.canais, .hz = p.hz, .bps = p.hz * bloco, .bloco = bloco, .bits = p.bits, .extra = 0 };
}

/// O número do build do Windows (RtlGetVersion: a versão de verdade, sem o manifesto mentir).
fn build() u32 {
    const nt = LoadLibraryW(w("ntdll.dll")) orelse return 0;
    const f: *const fn (*[284]u8) callconv(.winapi) i32 = @ptrCast(GetProcAddress(nt, "RtlGetVersion") orelse return 0);
    var info: [284]u8 align(4) = @splat(0);
    std.mem.writeInt(u32, info[0..4], info.len, .little);
    if (f(&info) != 0) return 0;
    return std.mem.readInt(u32, info[12..16], .little);
}

var build_cache: std.atomic.Value(u32) = .init(0);

/// O build, lido uma vez (o painel pergunta a cada quadro).
pub fn buildWindows() u32 {
    const b = build_cache.load(.acquire);
    if (b != 0) return b;
    const novo = build();
    build_cache.store(novo, .release);
    return novo;
}

pub fn pidNosso() u32 {
    return GetCurrentProcessId();
}

/// De quem é o som do loopback de processos: só a árvore de `pid` (`incluir`) ou tudo menos
/// ela (AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS).
const Processos = struct {
    pid: u32,
    incluir: bool = false,
};

/// O programa da janela compartilhada: o pid (a raiz da árvore que vai; 0, nenhum: vai tudo
/// menos o larperCord), o nome que o painel mostra (o executável sem o ".exe"; sem ele, o
/// título da janela) e, sem o pid, o porquê (core/som_app.zig `daJanela`) e o pid da janela.
pub const App = struct { pid: u32, nome: tela_som.Nome = .{}, recusa: tela_som.Passo = .nenhum, pid_janela: u32 = 0 };

/// A janela compartilhada que não disse de quem é (fechou no meio): tudo menos o larperCord,
/// com o porquê no painel.
pub const sem_dono: App = .{ .pid = 0, .recusa = .janela_sem_app };

/// O programa dono da janela `hwnd` (null: 0). Num app da loja a janela de cima é do
/// ApplicationFrameHost, que não toca nada: vale o processo da janela de dentro dela; sem
/// ela (o app minimizado ou suspenso), programa nenhum. A janela de quem abriu o larperCord
/// (o Explorer, o terminal) também não: a árvore dele tem a gente, e a call voltaria.
pub fn appDaJanela(hwnd: usize) ?App {
    if (hwnd == 0) return null;
    const h: ?*anyopaque = @ptrFromInt(hwnd);
    var pid: u32 = 0;
    _ = GetWindowThreadProcessId(h, &pid);
    if (pid == 0) return sem_dono;
    var nome = nomeDoProcesso(pid);
    var moldura_sem_app = false;
    if (som_app.ehMolduraDaLoja(nome.slice())) {
        var busca: Filha = .{ .moldura = pid };
        _ = EnumChildWindows(h, umaFilha, @bitCast(@intFromPtr(&busca)));
        if (busca.pid != 0) {
            pid = busca.pid;
            nome = nomeDoProcesso(pid);
        } else {
            moldura_sem_app = true;
            nome = .{};
        }
    }
    if (nome.n == 0) nome = tituloDaJanela(h);
    const nosso = GetCurrentProcessId();
    const d = som_app.daJanela(pid, nosso, moldura_sem_app, ehNossoAncestral(pid, nosso));
    return .{ .pid = d.pid, .nome = nome, .recusa = d.recusa, .pid_janela = pid };
}

/// PROCESSENTRY32W (tlhelp32.h).
const ProcEntry = extern struct {
    tamanho: u32 = @sizeOf(ProcEntry),
    uso: u32 = 0,
    pid: u32 = 0,
    heap: usize = 0,
    modulo: u32 = 0,
    threads: u32 = 0,
    pai: u32 = 0,
    prioridade: i32 = 0,
    flags: u32 = 0,
    exe: [260]u16 = @splat(0),
};
const TH32CS_SNAPPROCESS: u32 = 0x2;

comptime {
    if (@sizeOf(usize) == 8) std.debug.assert(@sizeOf(ProcEntry) == 568 and @offsetOf(ProcEntry, "pai") == 32);
}

/// `pid` abriu o larperCord, ou abriu quem abriu (pela foto dos processos do Toolhelp). Sem
/// a foto, não dá para saber: não é.
fn ehNossoAncestral(pid: u32, nosso: u32) bool {
    if (pid == 0 or pid == nosso) return false;
    const snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) orelse return false;
    if (@intFromPtr(snap) == std.math.maxInt(usize)) return false;
    defer _ = CloseHandle(snap);
    var procs: [2048]som_app.Proc = undefined;
    var n: usize = 0;
    var pe: ProcEntry = .{};
    var ok = Process32FirstW(snap, &pe) != 0;
    while (ok and n < procs.len) {
        procs[n] = .{ .pid = pe.pid, .pai = pe.pai };
        n += 1;
        pe.tamanho = @sizeOf(ProcEntry);
        ok = Process32NextW(snap, &pe) != 0;
    }
    return som_app.ehAncestral(pid, nosso, procs[0..n]);
}

const Filha = struct { moldura: u32, pid: u32 = 0 };

fn umaFilha(h: ?*anyopaque, lp: isize) callconv(.winapi) i32 {
    const b: *Filha = @ptrFromInt(@as(usize, @bitCast(lp)));
    var pid: u32 = 0;
    _ = GetWindowThreadProcessId(h, &pid);
    if (pid == 0 or pid == b.moldura) return 1;
    b.pid = pid;
    return 0;
}

/// O executável do processo sem a pasta e sem o ".exe" (vazio: não deu para abrir, como o
/// de um jogo rodando como administrador).
fn nomeDoProcesso(pid: u32) tela_som.Nome {
    const h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse return .{};
    defer _ = CloseHandle(h);
    var buf: [520]u16 = undefined;
    var n: u32 = buf.len;
    if (QueryFullProcessImageNameW(h, 0, &buf, &n) == 0) return .{};
    var u: [1560]u8 = undefined;
    const len = std.unicode.utf16LeToUtf8(&u, buf[0..@min(n, buf.len)]) catch return .{};
    return .de(som_app.nomeDoExe(u[0..len]));
}

fn tituloDaJanela(h: ?*anyopaque) tela_som.Nome {
    var buf: [128]u16 = undefined;
    const n = GetWindowTextW(h, &buf, buf.len);
    if (n <= 0) return .{};
    var u: [384]u8 = undefined;
    const len = std.unicode.utf16LeToUtf8(&u, buf[0..@intCast(n)]) catch return .{};
    return .de(u[0..len]);
}

// --- A ativação do loopback de processos ---------------------------------------------

/// AUDIOCLIENT_ACTIVATION_PARAMS: o tipo (1, o loopback de processos), o pid e o modo (0,
/// incluir a árvore; 1, excluir).
const Params = extern struct { tipo: u32, pid: u32, modo: u32 };

/// O objeto COM que o Windows chama quando a ativação termina (ágil: qualquer thread). No
/// heap, com os parâmetros dentro: a ativação pode terminar (e ler o blob) depois de quem
/// esperou desistir.
const Espera = extern struct {
    vtbl: *const [4]?*const anyopaque,
    refs: u32 = 1,
    feito: ?*anyopaque = null,
    params: Params,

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
        const n = @atomicRmw(u32, &self.refs, .Sub, 1, .acq_rel) - 1;
        if (n == 0) {
            _ = CloseHandle(self.feito);
            std.heap.c_allocator.destroy(self);
        }
        return n;
    }
    fn completed(self: *Espera, _: ?*Com) callconv(.winapi) HRESULT {
        _ = SetEvent(self.feito);
        return S_OK;
    }
};

const Ativa = *const fn ([*:0]const u16, *const Guid, *const anyopaque, *Espera, *?*Com) callconv(.winapi) HRESULT;

/// Um IAudioClient novo do loopback de processos de `alvo` (null: não deu, e o porquê em
/// `motivo`). Espera a ativação num evento, no máximo `ativacao_ms`.
fn ativaProcessos(alvo: Processos, motivo: *Motivo) ?*Com {
    const mm = LoadLibraryW(w("mmdevapi.dll")) orelse {
        motivo.* = .de(.carregar_mmdevapi, tela_som.deWin32(GetLastError()));
        return null;
    };
    const ativa: Ativa = @ptrCast(GetProcAddress(mm, "ActivateAudioInterfaceAsync") orelse {
        motivo.* = .de(.achar_ativacao, tela_som.deWin32(GetLastError()));
        return null;
    });
    const espera = std.heap.c_allocator.create(Espera) catch {
        motivo.* = .de(.memoria, 0);
        return null;
    };
    espera.* = .{ .vtbl = &Espera.tabela, .params = .{ .tipo = 1, .pid = alvo.pid, .modo = if (alvo.incluir) 0 else 1 } };
    espera.feito = CreateEventW(null, 1, 0, null);
    // A nossa referência sai no fim; a da ativação, quando ela soltar.
    defer _ = Espera.releaseF(espera);
    if (espera.feito == null) {
        motivo.* = .de(.criar_evento, tela_som.deWin32(GetLastError()));
        return null;
    }
    var pv: [24]u8 align(8) = @splat(0);
    std.mem.writeInt(u16, pv[0..2], VT_BLOB, .little);
    std.mem.writeInt(u32, pv[8..12], @sizeOf(Params), .little);
    std.mem.writeInt(usize, pv[16..24], @intFromPtr(&espera.params), .little);
    var op: ?*Com = null;
    const hr_ativa = ativa(w("VAD\\Process_Loopback"), &IID_IAudioClient, &pv, espera, &op);
    if (hr_ativa != S_OK or op == null) {
        motivo.* = .de(.ativacao, hr_ativa);
        return null;
    }
    defer release(op);
    if (WaitForSingleObject(espera.feito, ativacao_ms) != WAIT_OBJECT_0) {
        motivo.* = .de(.ativacao_demorou, 0);
        return null;
    }
    var hr: HRESULT = -1;
    var unk: ?*Com = null;
    const hr_res = m(*const fn (*Com, *HRESULT, *?*Com) callconv(.winapi) HRESULT, op.?, 3)(op.?, &hr, &unk);
    defer release(unk);
    if (hr_res != S_OK or hr != S_OK or unk == null) {
        motivo.* = .de(.resultado_ativacao, if (hr_res != S_OK) hr_res else hr);
        return null;
    }
    var cli: ?*Com = null;
    const hr_qi = m(*const fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT, unk.?, 0)(unk.?, &IID_IAudioClient, &cli);
    if (hr_qi != S_OK or cli == null) {
        motivo.* = .de(.query_interface, hr_qi);
        return null;
    }
    return cli;
}

// --- Abrir um cliente ------------------------------------------------------------------

/// Um cliente começado: o IAudioClient, o IAudioCaptureClient e o formato que entregam.
const Aberto = struct {
    cli: *Com,
    cap: *Com,
    canais: u16,
    hz: u32,
    float: bool,
    bits: u16,
};

fn initialize(cli: *Com, flags: u32, fmt: *const WaveFormat) HRESULT {
    return m(*const fn (*Com, u32, u32, i64, i64, *const WaveFormat, ?*const Guid) callconv(.winapi) HRESULT, cli, 3)(cli, 0, flags, buffer_100ns, 0, fmt, null);
}

/// Num cliente já inicializado: o evento, o IAudioCaptureClient e o Start (null: um deles
/// recusou, e o porquê em `motivo`; o cliente continua com quem chamou).
fn liga(cli: *Com, ev: *anyopaque, motivo: *Motivo) ?*Com {
    const hr_ev = m(*const fn (*Com, *anyopaque) callconv(.winapi) HRESULT, cli, 13)(cli, ev);
    if (hr_ev != S_OK) {
        motivo.* = .de(.evento, hr_ev);
        return null;
    }
    var cap: ?*Com = null;
    const hr_cap = m(*const fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT, cli, 14)(cli, &IID_IAudioCaptureClient, &cap);
    if (hr_cap != S_OK or cap == null) {
        motivo.* = .de(.get_service, hr_cap);
        return null;
    }
    const hr_start = m(*const fn (*Com) callconv(.winapi) HRESULT, cli, 10)(cli);
    if (hr_start != S_OK) {
        release(cap);
        motivo.* = .de(.start, hr_start);
        return null;
    }
    return cap;
}

/// O loopback de processos (build 20348 em diante): float e, recusado, PCM de 16 bits, cada
/// um num cliente novo. null: algum passo falhou (o porquê em `motivo`).
fn abreProcessos(alvo: Processos, ev: *anyopaque, motivo: *Motivo) ?Aberto {
    const flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    for (tela_som.pedidos) |p| {
        const cli = ativaProcessos(alvo, motivo) orelse return null;
        const fmt = formatoDe(p);
        const hr = initialize(cli, flags, &fmt);
        if (hr != S_OK) {
            // Um cliente que recusou o Initialize não aceita outro: o próximo é novo.
            release(cli);
            motivo.* = .comDetalhe(.initialize, hr, if (p.float) "float32" else "PCM16");
            var mb: [160]u8 = undefined;
            std.log.info("tela: o loopback de processos ({s} {d}) recusou {s}", .{ if (alvo.incluir) "só o pid" else "menos o pid", alvo.pid, motivo.texto(&mb) });
            continue;
        }
        const cap = liga(cli, ev, motivo) orelse {
            release(cli);
            return null;
        };
        return .{ .cli = cli, .cap = cap, .canais = p.canais, .hz = p.hz, .float = p.float, .bits = p.bits };
    }
    return null;
}

/// O loopback da saída padrão inteira, no formato da mistura. null: algum passo falhou.
fn abreSaida(ev: *anyopaque, motivo: *Motivo) ?Aberto {
    var en: ?*Com = null;
    const hr_en = CoCreateInstance(&CLSID_MMDeviceEnumerator, null, CLSCTX_ALL, &IID_IMMDeviceEnumerator, &en);
    if (hr_en != S_OK or en == null) {
        motivo.* = .de(.enumerador, hr_en);
        return null;
    }
    defer release(en);
    var dev: ?*Com = null;
    const hr_dev = m(*const fn (*Com, u32, u32, *?*Com) callconv(.winapi) HRESULT, en.?, 4)(en.?, 0, 0, &dev);
    if (hr_dev != S_OK or dev == null) {
        motivo.* = .de(.saida_padrao, hr_dev);
        return null;
    }
    defer release(dev);
    var cli: ?*Com = null;
    const hr_act = m(*const fn (*Com, *const Guid, u32, ?*anyopaque, *?*Com) callconv(.winapi) HRESULT, dev.?, 3)(dev.?, &IID_IAudioClient, CLSCTX_ALL, null, &cli);
    if (hr_act != S_OK or cli == null) {
        motivo.* = .de(.ativar_cliente, hr_act);
        return null;
    }
    var mix: ?*WaveFormat = null;
    const hr_mix = m(*const fn (*Com, *?*WaveFormat) callconv(.winapi) HRESULT, cli.?, 8)(cli.?, &mix);
    defer if (mix) |x| CoTaskMemFree(x);
    if (hr_mix != S_OK or mix == null) {
        release(cli);
        motivo.* = .de(.formato_mix, hr_mix);
        return null;
    }
    const bytes = @as([*]const u8, @ptrCast(mix.?))[0 .. 18 + @as(usize, mix.?.extra)];
    const wv = tela_som.leWave(bytes) orelse tela_som.Wave{ .tag = mix.?.tag, .canais = mix.?.canais, .hz = mix.?.hz, .bits = mix.?.bits, .float = false };
    if (!wv.aceito()) {
        release(cli);
        var db: [48]u8 = undefined;
        const det = std.fmt.bufPrint(&db, "{s} {d}-bit, tag 0x{X}", .{ if (wv.float) "float" else "PCM", wv.bits, wv.tag }) catch "";
        motivo.* = .comDetalhe(.formato, 0, det);
        return null;
    }
    const hr_init = initialize(cli.?, AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK, mix.?);
    if (hr_init != S_OK) {
        release(cli);
        motivo.* = .de(.initialize, hr_init);
        return null;
    }
    const cap = liga(cli.?, ev, motivo) orelse {
        release(cli);
        return null;
    };
    return .{ .cli = cli.?, .cap = cap, .canais = wv.canais, .hz = wv.hz, .float = wv.float, .bits = wv.bits };
}

// --- A captura ---------------------------------------------------------------------------

/// O passo que recusou, para quem abriu ler (`Abertura.motivo`).
fn falha(ab: *tela_som.Abertura, passo: tela_som.Passo, hr: HRESULT) error{SemSom} {
    ab.motivo = .de(passo, hr);
    return error.SemSom;
}

pub const Som = struct {
    gpa: std.mem.Allocator,
    fila: *tela_audio.Fila,
    trava: *tela_audio.Trava,
    /// Do sistema até o pacote, para o registro (core/tela_som.zig `Contagem`).
    cont: *tela_som.Contagem,
    /// O programa da janela compartilhada (null: uma tela inteira).
    app: ?App,
    thread: ?std.Thread = null,
    /// Acorda a thread para sair (manual).
    parar_ev: ?*anyopaque = null,
    /// A abertura terminou: a thread preencheu `ab` e `abriu` antes.
    pronto_ev: ?*anyopaque = null,
    parar: std.atomic.Value(bool) = .init(false),
    ab: tela_som.Abertura = .{},
    abriu: bool = false,
    /// Parou no meio: o porquê, escrito antes de `falhou`; `poll` entrega uma vez.
    queda: Motivo = .{},
    falhou: std.atomic.Value(bool) = .init(false),
    entregue: bool = false,
    tmp: [4096]f32 = undefined,

    /// Abre a thread da captura e espera ela abrir o cliente: com `app` (a janela
    /// compartilhada), só o som dele; sem, tudo menos o larperCord; e a saída inteira por
    /// último. Na falha, o passo e o HRESULT em `ab.motivo`; abrindo, como em `ab.modo`; o
    /// porquê de o de um programa só não ter aberto em `ab.antes_app`, e o de tudo menos o
    /// larperCord em `ab.antes`.
    pub fn abre(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava, cont: *tela_som.Contagem, ab: *tela_som.Abertura, app: ?App) !*Som {
        const s = gpa.create(Som) catch return falha(ab, .memoria, 0);
        s.* = .{ .gpa = gpa, .fila = fila, .trava = trava, .cont = cont, .app = app };
        s.parar_ev = CreateEventW(null, 1, 0, null);
        s.pronto_ev = CreateEventW(null, 1, 0, null);
        if (s.parar_ev == null or s.pronto_ev == null) {
            const hr = tela_som.deWin32(GetLastError());
            s.solta();
            return falha(ab, .criar_evento, hr);
        }
        s.thread = std.Thread.spawn(.{}, run, .{s}) catch |e| {
            s.solta();
            ab.motivo = .comDetalhe(.thread, 0, @errorName(e));
            return error.SemSom;
        };
        _ = WaitForSingleObject(s.pronto_ev, INFINITE);
        ab.* = s.ab;
        if (!s.abriu) {
            s.thread.?.join();
            s.solta();
            return error.SemSom;
        }
        return s;
    }

    pub fn fecha(s: *Som) void {
        s.parar.store(true, .release);
        _ = SetEvent(s.parar_ev);
        if (s.thread) |t| t.join();
        s.solta();
    }

    fn solta(s: *Som) void {
        if (s.parar_ev) |h| _ = CloseHandle(h);
        if (s.pronto_ev) |h| _ = CloseHandle(h);
        s.gpa.destroy(s);
    }

    /// Na thread da tela, a cada volta: null enquanto a captura segue; parou no meio, o
    /// passo que falhou e o HRESULT (uma vez; quem chama fecha e abre de novo).
    pub fn poll(s: *Som) ?Motivo {
        if (s.entregue or !s.falhou.load(.acquire)) return null;
        s.entregue = true;
        return s.queda;
    }

    /// A thread da captura: o COM dela, o cliente (o do programa da janela, o de tudo menos
    /// o larperCord, a saída padrão), e a espera pelo evento até mandarem parar ou o WASAPI
    /// falhar.
    fn run(s: *Som) void {
        const co = CoInitializeEx(null, COINIT_MULTITHREADED);
        defer if (co >= 0) CoUninitialize();
        // Acima do normal (um pacote atrasado é um pulo no som), sem chegar ao tempo crítico:
        // a fila tem uma trava de giro dividida com a thread de voz.
        _ = SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
        var ab: tela_som.Abertura = .{};
        // O evento nasce antes do cliente e só fecha depois de ele ser solto.
        const ev = CreateEventW(null, 0, 0, null) orelse {
            ab.motivo = .de(.criar_evento, tela_som.deWin32(GetLastError()));
            s.ab = ab;
            _ = SetEvent(s.pronto_ev);
            return;
        };
        defer _ = CloseHandle(ev);
        const b = buildWindows();
        const nosso = GetCurrentProcessId();
        if (b < som_app.build_processos) ab.antes = .de(.windows_antigo, @intCast(b));
        // A janela cujo programa não pode ir sozinho: o porquê vai para o painel (o aviso).
        if (s.app) |x| if (x.recusa != .nenhum) {
            ab.antes_app = .de(x.recusa, @bitCast(x.pid_janela));
        };
        var aberto: ?Aberto = null;
        var tipo: tela_som.Modo.Tipo = .nenhum;
        // Uma ativação que passou do prazo: a próxima também passaria (no pior caso eram 2×5 s
        // nesta espera, com a thread da tela parada).
        var demorou = false;
        for (som_app.tentativasWindows(b, if (s.app) |x| x.pid else 0, nosso)) |tent| {
            const motivo = switch (tent) {
                .so_app => &ab.antes_app,
                .menos_nos => &ab.antes,
                .saida_inteira => &ab.motivo,
            };
            if (som_app.pula(tent, demorou)) {
                motivo.* = .de(.ativacao_demorou, 0);
                continue;
            }
            aberto = switch (tent) {
                .so_app => abreProcessos(.{ .pid = s.app.?.pid, .incluir = true }, ev, motivo),
                .menos_nos => abreProcessos(.{ .pid = nosso }, ev, motivo),
                .saida_inteira => abreSaida(ev, motivo),
            };
            if (aberto != null) {
                tipo = tent.tipo();
                break;
            }
            if (motivo.passo == .ativacao_demorou) demorou = true;
        }
        const a = aberto orelse {
            s.ab = ab;
            _ = SetEvent(s.pronto_ev);
            return;
        };
        defer release(a.cli);
        defer release(a.cap);
        ab.modo = .{ .tipo = tipo, .hz = a.hz, .canais = a.canais, .float = a.float, .bits = a.bits, .app = if (tipo == .processo_app) s.app.?.nome else .{} };
        s.ab = ab;
        s.abriu = true;
        _ = SetEvent(s.pronto_ev);
        s.captura(a, ev);
        _ = m(*const fn (*Com) callconv(.winapi) HRESULT, a.cli, 11)(a.cli);
    }

    fn captura(s: *Som, a: Aberto, ev: *anyopaque) void {
        const esperas = [2]?*anyopaque{ ev, s.parar_ev };
        while (!s.parar.load(.acquire)) {
            const r = WaitForMultipleObjects(2, &esperas, 0, espera_ms);
            if (r == WAIT_OBJECT_0 + 1) return;
            if (r == WAIT_FAILED) return s.parou(.de(.espera, tela_som.deWin32(GetLastError())));
            // O evento ou o fim da espera: o que tiver chegado.
            if (s.drena(a)) |mt| return s.parou(mt);
        }
    }

    fn parou(s: *Som, mt: Motivo) void {
        s.queda = mt;
        s.falhou.store(true, .release);
    }

    /// Tira os pacotes que chegaram. null: tudo certo, tendo chegado alguma coisa ou não;
    /// senão, o passo que falhou e o HRESULT.
    fn drena(s: *Som, a: Aberto) ?Motivo {
        const Prox = *const fn (*Com, *u32) callconv(.winapi) HRESULT;
        const Pega = *const fn (*Com, *?[*]u8, *u32, *u32, ?*u64, ?*u64) callconv(.winapi) HRESULT;
        const Solta = *const fn (*Com, u32) callconv(.winapi) HRESULT;
        var voltas: u32 = 0;
        while (voltas < 64 and !s.parar.load(.acquire)) : (voltas += 1) {
            var n: u32 = 0;
            const hr_n = m(Prox, a.cap, 5)(a.cap, &n);
            if (hr_n < 0) return .de(.proximo_pacote, hr_n);
            if (hr_n != S_OK or n == 0) return null;
            var dados: ?[*]u8 = null;
            var quadros: u32 = 0;
            var flags: u32 = 0;
            const hr_b = m(Pega, a.cap, 3)(a.cap, &dados, &quadros, &flags, null, null);
            if (hr_b < 0) return .de(.get_buffer, hr_b);
            // AUDCLNT_S_BUFFER_EMPTY (sucesso, sem nada): nada a soltar.
            if (hr_b != S_OK) return null;
            defer _ = m(Solta, a.cap, 4)(a.cap, quadros);
            s.cont.um(.pacotes);
            s.cont.soma(.quadros, quadros);
            const silencio = flags & AUDCLNT_BUFFERFLAGS_SILENT != 0 or dados == null;
            if (flags & AUDCLNT_BUFFERFLAGS_SILENT != 0) s.cont.um(.silenciosos);
            const ch: usize = a.canais;
            if (ch == 0) continue;
            var i: usize = 0;
            const total = @as(usize, quadros) * ch;
            while (i < total) {
                const k = @min(s.tmp.len - s.tmp.len % ch, total - i);
                for (0..k) |j| {
                    s.tmp[j] = if (silencio) 0 else if (a.float)
                        @as([*]align(1) const f32, @ptrCast(dados.?))[i + j]
                    else
                        @as(f32, @floatFromInt(@as([*]align(1) const i16, @ptrCast(dados.?))[i + j])) / 32768.0;
                }
                s.trava.lock();
                s.fila.poeF32(s.tmp[0..k], ch, a.hz);
                s.trava.unlock();
                i += k;
            }
        }
        return null;
    }
};
