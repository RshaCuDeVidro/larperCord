//! O PipeWire carregado na hora (libpipewire-0.3, pelo dlopen), sem dependência no build:
//! quem não tem PipeWire só não compartilha a tela pelo portal.
//!
//! Duas capturas, cada uma numa pw_thread_loop própria que só existe enquanto a tela está
//! sendo compartilhada:
//!  - `Video`: o nó que o portal da tela deu (pw_context_connect_fd com o fd do
//!    OpenPipeWireRemote), em BGRx/RGBx/BGRA/RGBA de memória comum (o PipeWire mapeia para
//!    nós; sem DMA-BUF), com o recorte de cada buffer. O buffer mais novo fica guardado até a
//!    thread da tela converter (com a trava da loop: o PipeWire espera esses poucos ms), e o
//!    anterior que ninguém usou volta na hora;
//!  - `Som`: o monitor da saída padrão (stream.capture.sink), em S16 48 kHz estéreo (o
//!    PipeWire converte), para a fila do som da tela (core/tela_audio.zig). Cada passo que
//!    recusa diz qual foi e com que erro (core/tela_som.zig `Motivo`), e o erro do stream (ou
//!    o stream desconectado no meio) chega à thread da tela por `confere`. Com um programa
//!    escolhido (`abreApp`), o stream não se liga sozinho em nada (node.autoconnect=false):
//!    o `Grafo` acompanha o registro e liga cada porta de saída dos streams desse programa
//!    (Stream/Output/Audio, pelo application.name ou o executável) na nossa entrada, como
//!    aparecerem, e conta quantos existem e quantos tocam (core/som_app.zig `appEstado`);
//!  - `Apps`: só o `Grafo`, sem captura, enquanto o painel mostra a escolha do programa: os
//!    programas com stream de saída agora, sem o larperCord.
//!
//! Os campos das estruturas (spa_buffer, spa_data, spa_chunk, spa_meta, pw_buffer,
//! spa_hook, pw_stream_events, spa_interface, spa_dict, pw_core_methods,
//! pw_registry_methods, pw_registry_events, pw_node_events, pw_node_info) e os números foram
//! conferidos nos cabeçalhos do PipeWire 1.6; os pods vêm de core/pw_pod.zig. As chamadas do
//! core e do registro (pw_core_get_registry, pw_registry_bind, pw_core_create_object) são
//! inline nos cabeçalhos até o 1.2: aqui vão pela tabela de funções da spa_interface, como
//! as macros fazem, e funcionam em qualquer 0.3/1.x.
const std = @import("std");
const builtin = @import("builtin");
const pod = @import("../core/pw_pod.zig");
const tf = @import("../core/tela_formato.zig");
const tela_audio = @import("../core/tela_audio.zig");
const tela_som = @import("../core/tela_som.zig");
const som_app = @import("../core/som_app.zig");

pub const SpaChunk = extern struct { offset: u32, size: u32, stride: i32, flags: i32 };
pub const SpaData = extern struct { type: u32, flags: u32, fd: i64, mapoffset: u32, maxsize: u32, data: ?*anyopaque, chunk: ?*SpaChunk };
pub const SpaMeta = extern struct { type: u32, size: u32, data: ?*anyopaque };
pub const SpaBuffer = extern struct { n_metas: u32, n_datas: u32, metas: ?[*]SpaMeta, datas: ?[*]SpaData };
pub const PwBuffer = extern struct { buffer: ?*SpaBuffer, user_data: ?*anyopaque, size: u64, requested: u64, time: u64 };
/// spa_meta_region: a posição (x, y) e o tamanho (w, h).
pub const SpaRegiao = extern struct { x: i32, y: i32, w: u32, h: u32 };
pub const SpaHook = extern struct { next: ?*anyopaque = null, prev: ?*anyopaque = null, funcs: ?*const anyopaque = null, data: ?*anyopaque = null, removed: ?*const anyopaque = null, priv: ?*anyopaque = null };

/// spa_hook_remove (spa/utils/hook.h, inline: não está na biblioteca): tira o gancho da
/// lista de quem ouve e avisa o `removed`. Antes de destruir um proxy cujo gancho mora num
/// lugar que vai ser reusado: o proxy destruído pode ficar vivo até o servidor responder, e a
/// lista dele ainda apontaria para o nosso gancho (já de outro). Duas vezes, nada.
pub fn hookRemove(h: *SpaHook) void {
    const ListaSpa = extern struct { next: ?*@This(), prev: ?*@This() };
    const elo: *ListaSpa = @ptrCast(h);
    if (elo.prev) |prev| if (elo.next) |next| {
        prev.next = next;
        next.prev = prev;
    };
    elo.next = null;
    elo.prev = null;
    if (h.removed) |r| {
        const f: *const fn (*SpaHook) callconv(.c) void = @ptrCast(r);
        f(h);
    }
}

/// pw_proxy_events (o `bound_props` da versão 1 não é usado: versão 0).
pub const ProxyEvents = extern struct {
    version: u32 = 0,
    destroy: ?*const fn (?*anyopaque) callconv(.c) void = null,
    bound: ?*const fn (?*anyopaque, u32) callconv(.c) void = null,
    removed: ?*const fn (?*anyopaque) callconv(.c) void = null,
    done: ?*const fn (?*anyopaque, c_int) callconv(.c) void = null,
    erro: ?*const fn (?*anyopaque, c_int, c_int, ?[*:0]const u8) callconv(.c) void = null,
};

const Cb = ?*anyopaque;
pub const StreamEvents = extern struct {
    version: u32 = 2,
    destroy: ?*const fn (Cb) callconv(.c) void = null,
    state_changed: ?*const fn (Cb, c_int, c_int, ?[*:0]const u8) callconv(.c) void = null,
    control_info: ?*const anyopaque = null,
    io_changed: ?*const anyopaque = null,
    param_changed: ?*const fn (Cb, u32, ?*const anyopaque) callconv(.c) void = null,
    add_buffer: ?*const anyopaque = null,
    remove_buffer: ?*const anyopaque = null,
    process: ?*const fn (Cb) callconv(.c) void = null,
    drained: ?*const anyopaque = null,
    command: ?*const anyopaque = null,
    trigger_done: ?*const anyopaque = null,
};

comptime {
    std.debug.assert(@sizeOf(SpaData) == 40 and @offsetOf(SpaData, "chunk") == 32);
    std.debug.assert(@sizeOf(SpaBuffer) == 24 and @sizeOf(SpaMeta) == 16 and @sizeOf(SpaChunk) == 16);
    std.debug.assert(@sizeOf(PwBuffer) == 40 and @sizeOf(SpaHook) == 48);
    std.debug.assert(@sizeOf(StreamEvents) == 96 and @offsetOf(StreamEvents, "process") == 64);
}

const data_memptr: u32 = 1;
const data_memfd: u32 = 2;
const chunk_corrompido: i32 = 1;
const flag_autoconnect: u32 = 1;
const flag_map_buffers: u32 = 4;
const direcao_entrada: u32 = 0;
const estado_erro: c_int = -1;
const estado_desconectado: c_int = 0;
const estado_pausado: c_int = 2;
const estado_tocando: c_int = 3;
const id_qualquer: u32 = 0xFFFF_FFFF;

// --- Ler um buffer (testável com buffers de mentira) ---------------------------------

pub const Lido = tf.Lido;

/// O quadro dentro de um buffer da captura, com o formato negociado. null: vazio (só o
/// cursor mexeu), corrompido, de DMA-BUF ou menor do que o formato diz.
pub fn lerBuffer(sb: *const SpaBuffer, v: pod.Video) ?Lido {
    if (sb.n_datas < 1) return null;
    const d = &(sb.datas orelse return null)[0];
    if (d.type != data_memptr and d.type != data_memfd) return null;
    const base: [*]const u8 = @ptrCast(d.data orelse return null);
    const ch = d.chunk orelse return null;
    if (ch.flags & chunk_corrompido != 0 or ch.size == 0) return null;
    const passo: u32 = if (ch.stride > 0) @intCast(ch.stride) else v.w * 4;
    if (ch.offset >= d.maxsize) return null;
    const cabe = d.maxsize - ch.offset;
    const q: tf.Quadro = .{ .px = base[ch.offset..][0..@min(cabe, ch.size)], .w = v.w, .h = v.h, .passo = passo, .formato = v.formato };
    if (!q.valido()) return null;
    var recorte: ?tf.Recorte = null;
    if (sb.metas) |metas| for (metas[0..sb.n_metas]) |m| {
        if (m.type != pod.meta_recorte or m.size < @sizeOf(SpaRegiao)) continue;
        const r: *const SpaRegiao = @ptrCast(@alignCast(m.data orelse continue));
        if (r.w > 0 and r.h > 0 and r.x >= 0 and r.y >= 0) recorte = .{ .x = @intCast(r.x), .y = @intCast(r.y), .w = r.w, .h = r.h };
    };
    return .{ .q = q, .recorte = recorte };
}

// --- A biblioteca --------------------------------------------------------------------

pub const ThreadLoop = opaque {};
pub const Loop = opaque {};
pub const Context = opaque {};
pub const Core = opaque {};
pub const Props = opaque {};
pub const Stream = opaque {};
pub const Proxy = opaque {};

const Fns = struct {
    pw_init: *const fn (?*c_int, ?*anyopaque) callconv(.c) void,
    pw_thread_loop_new: *const fn ([*:0]const u8, ?*anyopaque) callconv(.c) ?*ThreadLoop,
    pw_thread_loop_get_loop: *const fn (*ThreadLoop) callconv(.c) *Loop,
    pw_thread_loop_start: *const fn (*ThreadLoop) callconv(.c) c_int,
    pw_thread_loop_stop: *const fn (*ThreadLoop) callconv(.c) void,
    pw_thread_loop_destroy: *const fn (*ThreadLoop) callconv(.c) void,
    pw_thread_loop_lock: *const fn (*ThreadLoop) callconv(.c) void,
    pw_thread_loop_unlock: *const fn (*ThreadLoop) callconv(.c) void,
    pw_context_new: *const fn (*Loop, ?*Props, usize) callconv(.c) ?*Context,
    pw_context_destroy: *const fn (*Context) callconv(.c) void,
    pw_context_connect_fd: *const fn (*Context, c_int, ?*Props, usize) callconv(.c) ?*Core,
    pw_context_connect: *const fn (*Context, ?*Props, usize) callconv(.c) ?*Core,
    pw_core_disconnect: *const fn (*Core) callconv(.c) c_int,
    pw_properties_new_string: *const fn ([*:0]const u8) callconv(.c) ?*Props,
    pw_stream_new: *const fn (*Core, [*:0]const u8, ?*Props) callconv(.c) ?*Stream,
    pw_stream_add_listener: *const fn (*Stream, *SpaHook, *const StreamEvents, ?*anyopaque) callconv(.c) void,
    pw_stream_connect: *const fn (*Stream, u32, u32, u32, [*]const *const anyopaque, u32) callconv(.c) c_int,
    pw_stream_disconnect: *const fn (*Stream) callconv(.c) c_int,
    pw_stream_destroy: *const fn (*Stream) callconv(.c) void,
    pw_stream_update_params: *const fn (*Stream, [*]const *const anyopaque, u32) callconv(.c) c_int,
    pw_stream_dequeue_buffer: *const fn (*Stream) callconv(.c) ?*PwBuffer,
    pw_stream_queue_buffer: *const fn (*Stream, *PwBuffer) callconv(.c) c_int,
    pw_stream_get_node_id: *const fn (*Stream) callconv(.c) u32,
    pw_proxy_add_object_listener: *const fn (*Proxy, *SpaHook, *const anyopaque, ?*anyopaque) callconv(.c) void,
    pw_proxy_add_listener: *const fn (*Proxy, *SpaHook, *const ProxyEvents, ?*anyopaque) callconv(.c) void,
    pw_proxy_destroy: *const fn (*Proxy) callconv(.c) void,
    pw_properties_free: *const fn (*Props) callconv(.c) void,
};

var fns: Fns = undefined;
var lib: ?std.DynLib = null;
/// 0 = não tentou, 2 = pronto, 3 = sem PipeWire.
var estado_lib: std.atomic.Value(u8) = .init(0);
var trava_lib: tela_audio.Trava = .{};
/// Por que a biblioteca não carregou (o erro do dlopen ou a função que faltou), para o
/// motivo do som da tela.
var lib_motivo: [64]u8 = undefined;
var lib_motivo_len: usize = 0;

fn guardaMotivoLib(txt: []const u8) void {
    lib_motivo_len = @min(txt.len, lib_motivo.len);
    @memcpy(lib_motivo[0..lib_motivo_len], txt[0..lib_motivo_len]);
}

/// Carrega a biblioteca (uma vez). null: sem PipeWire.
fn api() ?*const Fns {
    if (comptime builtin.os.tag != .linux) return null;
    switch (estado_lib.load(.acquire)) {
        2 => return &fns,
        3 => return null,
        else => {},
    }
    trava_lib.lock();
    defer trava_lib.unlock();
    if (estado_lib.load(.acquire) == 0) {
        estado_lib.store(3, .release);
        var l = std.DynLib.open("libpipewire-0.3.so.0") catch |e| {
            guardaMotivoLib(@errorName(e));
            return null;
        };
        var tmp: Fns = undefined;
        const info = @typeInfo(Fns).@"struct";
        inline for (info.field_names, info.field_types) |nome, T| {
            const p = l.lookup(*anyopaque, nome ++ "") orelse {
                guardaMotivoLib(nome ++ " missing");
                l.close();
                return null;
            };
            @field(tmp, nome) = @as(T, @ptrCast(p));
        }
        fns = tmp;
        lib = l;
        fns.pw_init(null, null);
        estado_lib.store(2, .release);
    }
    return if (estado_lib.load(.acquire) == 2) &fns else null;
}

/// O passo do PipeWire que recusou a captura da tela, no registro de depuração
/// (Configurações → Avançado), para saber onde quebra no sistema de quem usa.
fn falha(passo: []const u8, node: u32) error{SemPipewire} {
    std.log.warn("compartilhar tela: {s} falhou (nó {d})", .{ passo, node });
    return error.SemPipewire;
}

pub fn disponivel() bool {
    return api() != null;
}

/// A loop, o contexto e o core de uma captura (com a trava da loop nas mãos de quem chama
/// os `pw_stream_*` de fora da thread dela).
const Base = struct {
    f: *const Fns,
    tl: *ThreadLoop,
    ctx: *Context,
    core: ?*Core = null,

    fn abre(f: *const Fns, nome: [*:0]const u8) !Base {
        const tl = f.pw_thread_loop_new(nome, null) orelse return error.SemPipewire;
        errdefer f.pw_thread_loop_destroy(tl);
        const ctx = f.pw_context_new(f.pw_thread_loop_get_loop(tl), null, 0) orelse return error.SemPipewire;
        return .{ .f = f, .tl = tl, .ctx = ctx };
    }

    fn fecha(b: *Base, stream: ?*Stream) void {
        b.f.pw_thread_loop_stop(b.tl);
        if (stream) |s| {
            _ = b.f.pw_stream_disconnect(s);
            b.f.pw_stream_destroy(s);
        }
        if (b.core) |c| _ = b.f.pw_core_disconnect(c);
        b.f.pw_context_destroy(b.ctx);
        b.f.pw_thread_loop_destroy(b.tl);
    }
};

pub const Situacao = enum(u8) { abrindo, tocando, acabou, falhou };

// --- O vídeo do portal ------------------------------------------------------------------

pub const Video = struct {
    gpa: std.mem.Allocator,
    b: Base,
    stream: ?*Stream = null,
    hook: SpaHook = .{},
    events: StreamEvents = .{},
    qps: u32,
    formato: ?pod.Video = null,
    situacao: std.atomic.Value(Situacao) = .init(.abrindo),
    /// O buffer mais novo que ainda não foi convertido (sob a trava da loop).
    guardado: ?*PwBuffer = null,
    /// Quantos chegaram (o worker sabe se há quadro novo sem travar).
    chegou: std.atomic.Value(u32) = .init(0),
    // O EnumFormat do vídeo (tipo, 4 formatos, tamanho, quadros e máximo) passa de 256 bytes.
    params: [2][1024]u8 align(8) = undefined,

    /// Liga no nó `node` pelo fd do portal (o fd passa a ser do PipeWire, mesmo na falha).
    pub fn abre(gpa: std.mem.Allocator, fd: c_int, node: u32, qps: u32) !*Video {
        const f = api() orelse {
            _ = std.c.close(fd);
            return falha("carregar a libpipewire-0.3.so.0", node);
        };
        const v = try gpa.create(Video);
        errdefer gpa.destroy(v);
        v.* = .{ .gpa = gpa, .b = undefined, .qps = qps };
        v.b = Base.abre(f, "larper-tela") catch |e| {
            _ = std.c.close(fd);
            std.log.warn("compartilhar tela: criar a loop e o contexto do PipeWire falhou ({s})", .{@errorName(e)});
            return e;
        };
        errdefer v.b.fecha(v.stream);
        v.events = .{ .state_changed = estado, .param_changed = mudouParam, .process = processa };
        f.pw_thread_loop_lock(v.b.tl);
        defer f.pw_thread_loop_unlock(v.b.tl);
        v.b.core = f.pw_context_connect_fd(v.b.ctx, fd, null, 0) orelse return falha("pw_context_connect_fd", node);
        const props = f.pw_properties_new_string("media.type=Video media.category=Capture media.role=Screen") orelse return falha("pw_properties_new_string", node);
        v.stream = f.pw_stream_new(v.b.core.?, "larperCord", props) orelse return falha("pw_stream_new", node);
        f.pw_stream_add_listener(v.stream.?, &v.hook, &v.events, v);
        const p = pod.formatoVideo(&v.params[0], qps) orelse return falha("formatoVideo", node);
        const lista = [_]*const anyopaque{p.ptr};
        const rc = f.pw_stream_connect(v.stream.?, direcao_entrada, node, flag_autoconnect | flag_map_buffers, &lista, 1);
        if (rc < 0) {
            std.log.warn("compartilhar tela: pw_stream_connect recusou (rc={d}, nó {d})", .{ rc, node });
            return error.SemPipewire;
        }
        if (f.pw_thread_loop_start(v.b.tl) < 0) return falha("pw_thread_loop_start", node);
        return v;
    }

    pub fn fecha(v: *Video) void {
        v.b.fecha(v.stream);
        v.gpa.destroy(v);
    }

    fn estado(data: Cb, _: c_int, novo: c_int, _: ?[*:0]const u8) callconv(.c) void {
        const v: *Video = @ptrCast(@alignCast(data.?));
        if (novo == estado_erro) v.situacao.store(.falhou, .release);
        if (novo == estado_tocando) v.situacao.store(.tocando, .release);
        // A pessoa parou pelo sistema (o botão de parar do compositor) ou o nó sumiu.
        if (novo == estado_desconectado and v.situacao.load(.acquire) == .tocando) v.situacao.store(.acabou, .release);
    }

    fn mudouParam(data: Cb, id: u32, p: ?*const anyopaque) callconv(.c) void {
        const v: *Video = @ptrCast(@alignCast(data.?));
        if (id != pod.param.format) return;
        const bytes = pod.deMemoria(@ptrCast(p orelse return));
        const fm = pod.leVideo(bytes) orelse {
            v.situacao.store(.falhou, .release);
            return;
        };
        if (fm.dmabuf) {
            v.situacao.store(.falhou, .release);
            return;
        }
        // Trocou de formato: o guardado era do outro.
        if (v.guardado) |b| _ = v.b.f.pw_stream_queue_buffer(v.stream.?, b);
        v.guardado = null;
        v.formato = fm;
        const bp = pod.buffersVideo(&v.params[0], fm.w * 4, fm.h) orelse return;
        const mp = pod.metaRecorte(&v.params[1]) orelse return;
        const lista = [_]*const anyopaque{ bp.ptr, mp.ptr };
        _ = v.b.f.pw_stream_update_params(v.stream.?, &lista, 2);
    }

    fn processa(data: Cb) callconv(.c) void {
        const v: *Video = @ptrCast(@alignCast(data.?));
        const s = v.stream orelse return;
        // Só o mais novo interessa: os do meio voltam já.
        var novo: ?*PwBuffer = null;
        while (v.b.f.pw_stream_dequeue_buffer(s)) |b| {
            if (novo) |velho| _ = v.b.f.pw_stream_queue_buffer(s, velho);
            novo = b;
        }
        const b = novo orelse return;
        if (v.guardado) |velho| _ = v.b.f.pw_stream_queue_buffer(s, velho);
        v.guardado = b;
        _ = v.chegou.fetchAdd(1, .release);
    }

    /// Chama `f(ctx, lido)` com o quadro mais novo, se veio um desde a última vez (com a
    /// trava da loop: o buffer não muda nem some no meio). false: nenhum novo.
    pub fn comQuadro(v: *Video, ctx: anytype, comptime f: fn (@TypeOf(ctx), Lido) void) bool {
        v.b.f.pw_thread_loop_lock(v.b.tl);
        defer v.b.f.pw_thread_loop_unlock(v.b.tl);
        const b = v.guardado orelse return false;
        v.guardado = null;
        defer _ = v.b.f.pw_stream_queue_buffer(v.stream.?, b);
        const fm = v.formato orelse return false;
        const sb = b.buffer orelse return false;
        const lido = lerBuffer(sb, fm) orelse return false;
        f(ctx, lido);
        return true;
    }
};

// --- O grafo: os streams de saída dos programas e as portas -------------------------

/// spa_interface: o tipo, a versão e a tabela de funções com o dado dela. Todo proxy (o
/// core, o registro, um nó) começa com uma; as macros pw_core_* e pw_registry_* chamam por
/// ela.
const SpaInterface = extern struct { tipo: ?[*:0]const u8, versao: u32, funcs: ?*const anyopaque, data: ?*anyopaque };
const SpaDictItem = extern struct { key: ?[*:0]const u8, value: ?[*:0]const u8 };
const SpaDict = extern struct { flags: u32, n_items: u32, items: ?[*]const SpaDictItem };
pub const Registry = opaque {};

const CoreMethods = extern struct {
    version: u32,
    add_listener: ?*const anyopaque,
    hello: ?*const anyopaque,
    sync: ?*const anyopaque,
    pong: ?*const anyopaque,
    erro: ?*const anyopaque,
    get_registry: ?*const fn (?*anyopaque, u32, usize) callconv(.c) ?*Registry,
    create_object: ?*const fn (?*anyopaque, [*:0]const u8, [*:0]const u8, u32, ?*const SpaDict, usize) callconv(.c) ?*Proxy,
    destroy: ?*const anyopaque,
};
const RegistryMethods = extern struct {
    version: u32,
    add_listener: ?*const fn (?*anyopaque, *SpaHook, *const RegistryEvents, ?*anyopaque) callconv(.c) c_int,
    bind: ?*const fn (?*anyopaque, u32, [*:0]const u8, u32, usize) callconv(.c) ?*Proxy,
    destroy: ?*const anyopaque,
};
const RegistryEvents = extern struct {
    version: u32 = 0,
    global: ?*const fn (Cb, u32, u32, ?[*:0]const u8, u32, ?*const SpaDict) callconv(.c) void = null,
    global_remove: ?*const fn (Cb, u32) callconv(.c) void = null,
};
const NodeEvents = extern struct {
    version: u32 = 0,
    info: ?*const fn (Cb, ?*const NodeInfo) callconv(.c) void = null,
    param: ?*const anyopaque = null,
};
const NodeInfo = extern struct {
    id: u32,
    max_input_ports: u32,
    max_output_ports: u32,
    change_mask: u64,
    n_input_ports: u32,
    n_output_ports: u32,
    state: c_int,
    erro: ?[*:0]const u8,
    props: ?*const SpaDict,
    params: ?*anyopaque,
    n_params: u32,
};

comptime {
    std.debug.assert(@sizeOf(SpaInterface) == 32 and @offsetOf(SpaInterface, "funcs") == 16 and @offsetOf(SpaInterface, "data") == 24);
    std.debug.assert(@offsetOf(CoreMethods, "get_registry") == 48 and @offsetOf(CoreMethods, "create_object") == 56 and @sizeOf(CoreMethods) == 72);
    std.debug.assert(@offsetOf(RegistryMethods, "add_listener") == 8 and @offsetOf(RegistryMethods, "bind") == 16);
    std.debug.assert(@sizeOf(RegistryEvents) == 24 and @offsetOf(RegistryEvents, "global") == 8 and @offsetOf(RegistryEvents, "global_remove") == 16);
    std.debug.assert(@sizeOf(NodeEvents) == 24 and @offsetOf(NodeEvents, "info") == 8);
    std.debug.assert(@sizeOf(NodeInfo) == 72 and @offsetOf(NodeInfo, "change_mask") == 16 and @offsetOf(NodeInfo, "state") == 32 and @offsetOf(NodeInfo, "props") == 48);
    std.debug.assert(@sizeOf(SpaDict) == 16 and @offsetOf(SpaDict, "items") == 8 and @sizeOf(SpaDictItem) == 16);
}

const tipo_no = "PipeWire:Interface:Node";
const tipo_porta = "PipeWire:Interface:Port";
const tipo_ligacao = "PipeWire:Interface:Link";
/// PW_VERSION_REGISTRY, PW_VERSION_NODE, PW_VERSION_LINK.
const versao_registro: u32 = 3;
const versao_no: u32 = 3;
const versao_ligacao: u32 = 3;
/// PW_NODE_CHANGE_MASK_STATE e _PROPS; PW_NODE_STATE_RUNNING.
const mudou_estado: u64 = 1 << 2;
const mudou_props: u64 = 1 << 3;
const no_rodando: c_int = 3;

/// A tabela de funções `M` de um proxy (o core, o registro) e o dado que ela recebe.
fn metodos(comptime M: type, obj: anytype) ?struct { m: *const M, data: ?*anyopaque } {
    const it: *const SpaInterface = @ptrCast(@alignCast(obj));
    const f = it.funcs orelse return null;
    return .{ .m = @ptrCast(@alignCast(f)), .data = it.data };
}

/// As propriedades de um spa_dict em `out` (as que não cabem ficam de fora).
fn paresDe(d: *const SpaDict, out: []som_app.Par) []som_app.Par {
    const items = d.items orelse return out[0..0];
    var n: usize = 0;
    for (items[0..d.n_items]) |it| {
        if (n == out.len) break;
        const k = it.key orelse continue;
        const v = it.value orelse continue;
        out[n] = .{ .k = std.mem.span(k), .v = std.mem.span(v) };
        n += 1;
    }
    return out[0..n];
}

fn pidNosso() u32 {
    if (comptime builtin.os.tag != .linux) return 0;
    return @intCast(std.os.linux.getpid());
}

const max_nos = 64;
const max_portas = 2048;
const max_ligacoes = som_app.Ligacoes.max;

/// Um stream de saída de som (Stream/Output/Audio), com o proxy dele: as propriedades
/// completas (o pid e o executável) e o estado só chegam assim.
const NoGrafo = struct {
    grafo: *Grafo = undefined,
    usado: bool = false,
    id: u32 = 0,
    proxy: ?*Proxy = null,
    hook: SpaHook = .{},
    /// Já veio a info com as propriedades.
    lido: bool = false,
    no: som_app.No = .{},
    tocando: bool = false,
};

const PortaGrafo = struct { id: u32, p: som_app.Porta };

/// Uma ligação feita, no lugar dela em `Grafo.ligacoes` (o gancho do proxy não muda de
/// lugar): o PipeWire avisa pelo proxy quando recusa (`error`) ou desfaz (`removed`).
const Ligacao = struct {
    grafo: *Grafo = undefined,
    proxy: ?*Proxy = null,
    hook: SpaHook = .{},
    /// O PipeWire recusou ou desfez: sai na próxima mudança do grafo (o proxy não é
    /// destruído dentro do aviso dele).
    morta: bool = false,
};

/// O que o registro do PipeWire mostra, na thread da loop: os streams de saída de som e, com
/// um programa escolhido (`app`), as portas e as ligações das portas dele na nossa entrada.
/// Fica no heap, dentro de quem usa: os ganchos não podem mudar de lugar.
pub const Grafo = struct {
    f: *const Fns,
    core: *Core,
    registry: ?*Registry = null,
    hook: SpaHook = .{},
    ev_reg: RegistryEvents = .{},
    ev_no: NodeEvents = .{},
    pid_nosso: u32,
    /// O programa escolhido e o nosso nó; vazio: só a lista (`Apps`), sem portas.
    app: tela_som.Nome = .{},
    meu_no: u32 = id_qualquer,
    nos: [max_nos]NoGrafo = @splat(.{}),
    portas: [max_portas]PortaGrafo = undefined,
    n_portas: usize = 0,
    /// As ligações (qual porta em qual, as que falharam) e, no mesmo lugar, o proxy de cada.
    lig: som_app.Ligacoes = .{},
    ligacoes: [max_ligacoes]Ligacao = @splat(.{}),
    ev_lig: ProxyEvents = .{},
    /// Ligações que o PipeWire recusou ou desfez depois de criadas (para o registro).
    caidas: std.atomic.Value(u32) = .init(0),
    /// Para as outras threads: os streams do programa, quantos tocam e as ligações feitas.
    n_app: std.atomic.Value(u32) = .init(0),
    n_tocando: std.atomic.Value(u32) = .init(0),
    n_lig: std.atomic.Value(u32) = .init(0),
    /// Ligações que o PipeWire nem aceitou criar.
    recusas: std.atomic.Value(u32) = .init(0),

    /// Pede o registro e passa a ouvir (com a trava da loop). false: o core não deu.
    fn liga(g: *Grafo) bool {
        g.ev_reg = .{ .global = global, .global_remove = globalSaiu };
        g.ev_no = .{ .info = infoNo };
        g.ev_lig = .{ .removed = ligSaiu, .erro = ligErro };
        const cm = metodos(CoreMethods, g.core) orelse return false;
        const get = cm.m.get_registry orelse return false;
        g.registry = get(cm.data, versao_registro, 0) orelse return false;
        const rm = metodos(RegistryMethods, g.registry.?) orelse return false;
        const add = rm.m.add_listener orelse return false;
        _ = add(rm.data, &g.hook, &g.ev_reg, g);
        return true;
    }

    fn global(data: Cb, id: u32, _: u32, tipo: ?[*:0]const u8, _: u32, props: ?*const SpaDict) callconv(.c) void {
        const g: *Grafo = @ptrCast(@alignCast(data.?));
        const tz = tipo orelse return;
        const d = props orelse return;
        const qual = std.mem.span(tz);
        var buf: [48]som_app.Par = undefined;
        const ps = paresDe(d, &buf);
        if (std.mem.eql(u8, qual, tipo_no)) {
            if (som_app.ehSaidaDeSom(ps)) g.novoNo(id);
        } else if (std.mem.eql(u8, qual, tipo_porta)) {
            // A lista não liga nada: as portas nem interessam.
            if (g.app.n == 0 or g.n_portas == max_portas) return;
            const p = som_app.lePorta(ps) orelse return;
            g.portas[g.n_portas] = .{ .id = id, .p = p };
            g.n_portas += 1;
            g.religa();
        }
    }

    fn novoNo(g: *Grafo, id: u32) void {
        const slot = for (&g.nos) |*n| {
            if (!n.usado) break n;
        } else return;
        const reg = g.registry orelse return;
        const rm = metodos(RegistryMethods, reg) orelse return;
        const bind = rm.m.bind orelse return;
        const proxy = bind(rm.data, id, tipo_no, versao_no, 0) orelse return;
        slot.* = .{ .grafo = g, .usado = true, .id = id, .proxy = proxy };
        g.f.pw_proxy_add_object_listener(proxy, &slot.hook, &g.ev_no, slot);
    }

    fn infoNo(data: Cb, info: ?*const NodeInfo) callconv(.c) void {
        const n: *NoGrafo = @ptrCast(@alignCast(data.?));
        const i = info orelse return;
        if (i.change_mask & mudou_props != 0) {
            if (i.props) |d| {
                var buf: [96]som_app.Par = undefined;
                n.no = som_app.leNo(paresDe(d, &buf));
                n.lido = true;
            }
        }
        if (i.change_mask & mudou_estado != 0) n.tocando = i.state == no_rodando;
        n.grafo.mudou();
    }

    fn globalSaiu(data: Cb, id: u32) callconv(.c) void {
        const g: *Grafo = @ptrCast(@alignCast(data.?));
        for (&g.nos) |*n| {
            if (!n.usado or n.id != id) continue;
            // O gancho sai da lista do proxy antes: o lugar vai ser reusado por outro nó.
            hookRemove(&n.hook);
            if (n.proxy) |p| g.f.pw_proxy_destroy(p);
            n.* = .{};
            g.mudou();
            return;
        }
        var i: usize = 0;
        while (i < g.n_portas) {
            if (g.portas[i].id == id) {
                g.portas[i] = g.portas[g.n_portas - 1];
                g.n_portas -= 1;
            } else i += 1;
        }
        // As ligações de uma porta que sumiu: o PipeWire já desfez; o proxy vai embora (sem
        // contar como falha), e o que se sabia das falhas dela também.
        for (&g.lig.lugares, 0..) |*x, k| {
            if (!x.usado or (g.temPorta(x.saida) and g.temPorta(x.entrada))) continue;
            g.soltaLigacao(k);
            g.lig.tira(k);
        }
        g.lig.esquecePorta(id);
        g.contaLigacoes();
    }

    /// O proxy da ligação `k` vai embora (o gancho antes: o lugar vai ser reusado).
    fn soltaLigacao(g: *Grafo, k: usize) void {
        const l = &g.ligacoes[k];
        hookRemove(&l.hook);
        if (l.proxy) |p| g.f.pw_proxy_destroy(p);
        l.* = .{};
    }

    /// As de pé, para as outras threads (a morta não conta mais, mesmo antes de sair).
    fn contaLigacoes(g: *Grafo) void {
        var n: u32 = 0;
        for (&g.lig.lugares, 0..) |*x, k| n += @intFromBool(x.usado and !g.ligacoes[k].morta);
        g.n_lig.store(n, .release);
    }

    /// As que o PipeWire recusou ou desfez saem (e podem ser feitas de novo, até o limite).
    fn limpaMortas(g: *Grafo) void {
        for (&g.lig.lugares, 0..) |*x, k| {
            if (!x.usado or !g.ligacoes[k].morta) continue;
            g.soltaLigacao(k);
            g.lig.morreu(k);
        }
    }

    fn ligErro(data: ?*anyopaque, _: c_int, res: c_int, msg: ?[*:0]const u8) callconv(.c) void {
        const l: *Ligacao = @ptrCast(@alignCast(data.?));
        if (l.morta) return;
        l.morta = true;
        _ = l.grafo.caidas.fetchAdd(1, .monotonic);
        std.log.warn("tela: o PipeWire recusou uma ligação do som do programa ({d}: {s})", .{ res, if (msg) |m| std.mem.span(m) else "" });
        l.grafo.contaLigacoes();
    }

    fn ligSaiu(data: ?*anyopaque) callconv(.c) void {
        const l: *Ligacao = @ptrCast(@alignCast(data.?));
        if (l.morta) return;
        l.morta = true;
        _ = l.grafo.caidas.fetchAdd(1, .monotonic);
        std.log.info("tela: o PipeWire desfez uma ligação do som do programa: ela é refeita", .{});
        l.grafo.contaLigacoes();
    }

    fn temPorta(g: *const Grafo, id: u32) bool {
        for (g.portas[0..g.n_portas]) |p| if (p.id == id) return true;
        return false;
    }

    /// O stream é do programa escolhido (e não do larperCord).
    fn ehDoApp(g: *const Grafo, n: *const NoGrafo) bool {
        if (!n.usado or !n.lido or !n.no.saida) return false;
        if (n.no.pid != 0 and n.no.pid == g.pid_nosso) return false;
        return som_app.doApp(&n.no, g.app.slice());
    }

    fn noDoApp(g: *const Grafo, id: u32) bool {
        for (&g.nos) |*n| if (n.usado and n.id == id) return g.ehDoApp(n);
        return false;
    }

    /// Um stream apareceu, mudou ou sumiu: as contas para as outras threads, e as ligações.
    fn mudou(g: *Grafo) void {
        if (g.app.n == 0) return;
        var nos: u32 = 0;
        var tocando: u32 = 0;
        for (&g.nos) |*n| {
            if (!g.ehDoApp(n)) continue;
            nos += 1;
            if (n.tocando) tocando += 1;
        }
        g.n_app.store(nos, .release);
        g.n_tocando.store(tocando, .release);
        g.religa();
    }

    /// Liga cada porta de saída dos streams do programa na porta de entrada nossa do mesmo
    /// lado (as que já estão ligadas ficam; as que morreram são refeitas).
    fn religa(g: *Grafo) void {
        if (g.app.n == 0 or g.meu_no == id_qualquer) return;
        g.limpaMortas();
        for (g.portas[0..g.n_portas]) |*o| {
            if (!o.p.saida or o.p.canal == .nenhum or !g.noDoApp(o.p.no)) continue;
            for (g.portas[0..g.n_portas]) |*in| {
                if (in.p.saida or in.p.no != g.meu_no) continue;
                if (som_app.liga(o.p.canal, in.p.canal)) g.ligaPortas(o, in);
            }
        }
    }

    fn ligaPortas(g: *Grafo, o: *const PortaGrafo, in: *const PortaGrafo) void {
        if (!g.lig.podeLigar(o.id, in.id)) return;
        var pb: [192]u8 = undefined;
        // object.linger=false: a ligação some com a nossa conexão.
        const txt = std.fmt.bufPrintSentinel(&pb, "link.output.node={d} link.output.port={d} link.input.node={d} link.input.port={d} object.linger=false", .{ o.p.no, o.id, in.p.no, in.id }, 0) catch return;
        const props = g.f.pw_properties_new_string(txt) orelse {
            _ = g.recusas.fetchAdd(1, .monotonic);
            return;
        };
        // O pw_properties começa com o spa_dict; o create_object manda na hora.
        defer g.f.pw_properties_free(props);
        const cm = metodos(CoreMethods, g.core) orelse return;
        const cria = cm.m.create_object orelse return;
        const proxy = cria(cm.data, "link-factory", tipo_ligacao, versao_ligacao, @ptrCast(@alignCast(props)), 0) orelse {
            _ = g.recusas.fetchAdd(1, .monotonic);
            return;
        };
        const k = g.lig.poe(o.id, in.id) orelse {
            g.f.pw_proxy_destroy(proxy);
            return;
        };
        g.ligacoes[k] = .{ .grafo = g, .proxy = proxy };
        // A recusa e o desfazer dela chegam por aqui (antes, o link morto continuava contado).
        g.f.pw_proxy_add_listener(proxy, &g.ligacoes[k].hook, &g.ev_lig, &g.ligacoes[k]);
        g.contaLigacoes();
    }

    /// Os programas com stream de saída agora (com a trava da loop).
    fn lista(g: *const Grafo, out: *som_app.Lista) void {
        for (&g.nos) |*n| if (n.usado and n.lido) out.poe(&n.no, n.tocando, g.pid_nosso);
    }
};

/// Os programas tocando som, enquanto o painel mostra a escolha (só o registro, sem captura).
pub const Apps = struct {
    gpa: std.mem.Allocator,
    b: Base,
    grafo: Grafo,

    pub fn abre(gpa: std.mem.Allocator) !*Apps {
        const f = api() orelse return error.SemPipewire;
        const a = try gpa.create(Apps);
        errdefer gpa.destroy(a);
        a.* = .{ .gpa = gpa, .b = undefined, .grafo = undefined };
        a.b = try Base.abre(f, "larper-som-apps");
        errdefer a.b.fecha(null);
        f.pw_thread_loop_lock(a.b.tl);
        defer f.pw_thread_loop_unlock(a.b.tl);
        a.b.core = f.pw_context_connect(a.b.ctx, null, 0) orelse return error.SemPipewire;
        a.grafo = .{ .f = f, .core = a.b.core.?, .pid_nosso = pidNosso() };
        if (!a.grafo.liga()) return error.SemPipewire;
        if (f.pw_thread_loop_start(a.b.tl) < 0) return error.SemPipewire;
        return a;
    }

    pub fn fecha(a: *Apps) void {
        // Desconectar o core leva junto o registro e os nós.
        a.b.fecha(null);
        a.gpa.destroy(a);
    }

    /// Os programas de agora, em ordem alfabética.
    pub fn lista(a: *Apps, out: *som_app.Lista) void {
        a.b.f.pw_thread_loop_lock(a.b.tl);
        a.grafo.lista(out);
        a.b.f.pw_thread_loop_unlock(a.b.tl);
        out.ordena();
    }
};

// --- O som da saída padrão (ou de um programa só) ---------------------------------

/// O -errno de agora (o pw_* que devolveu null deixou o porquê nele).
fn errnoNeg() i32 {
    return -@as(i32, std.c._errno().*);
}

fn falhaSom(ab: *tela_som.Abertura, passo: tela_som.Passo, codigo: i32, detalhe: []const u8) error{SemPipewire} {
    ab.motivo = .comDetalhe(passo, codigo, detalhe);
    return error.SemPipewire;
}

pub const Som = struct {
    gpa: std.mem.Allocator,
    b: Base,
    stream: ?*Stream = null,
    hook: SpaHook = .{},
    events: StreamEvents = .{},
    situacao: std.atomic.Value(Situacao) = .init(.abrindo),
    /// Para onde vai o que chega (com a trava dela: a thread de voz tira de lá).
    fila: *tela_audio.Fila,
    trava: *tela_audio.Trava,
    /// Do sistema até o pacote, para o registro (core/tela_som.zig `Contagem`).
    cont: *tela_som.Contagem,
    /// A mensagem do erro do stream: escrita uma vez, antes de `situacao` virar `falhou`.
    erro: [80]u8 = undefined,
    erro_len: usize = 0,
    /// O formato combinado (sob `trava`) e o nosso nó, escritos na thread do PipeWire; a da
    /// tela registra quando chegam.
    formato: pod.Audio = .{ .formato = 0, .rate = 0, .canais = 0 },
    formato_novo: std.atomic.Value(bool) = .init(false),
    no: std.atomic.Value(u32) = .init(0),
    /// A situação que a thread da tela já viu (só ela mexe).
    vista: Situacao = .abrindo,
    param: [256]u8 align(8) = undefined,
    /// Com um programa escolhido: o grafo que liga os streams dele no nosso (no heap, à
    /// parte: os ganchos dele não podem mudar de lugar).
    grafo: ?*Grafo = null,

    /// O monitor da saída padrão, na conexão normal com o PipeWire da sessão. Na falha, o
    /// passo e o erro em `ab.motivo`.
    pub fn abre(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava, cont: *tela_som.Contagem, ab: *tela_som.Abertura) !*Som {
        return abreCom(gpa, fila, trava, cont, ab, "");
    }

    /// Só o som do programa `app` (o application.name ou o executável dos streams de saída
    /// dele): um stream nosso que não se liga em nada sozinho, e o grafo liga as portas dele
    /// na nossa entrada, as de agora e as que aparecerem. Sem o monitor de reserva: a pessoa
    /// escolheu um programa, e todo o som não vai no lugar dele sem ela saber.
    pub fn abreApp(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava, cont: *tela_som.Contagem, ab: *tela_som.Abertura, app: []const u8) !*Som {
        return abreCom(gpa, fila, trava, cont, ab, app);
    }

    fn abreCom(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava, cont: *tela_som.Contagem, ab: *tela_som.Abertura, app: []const u8) !*Som {
        const so_app = app.len > 0;
        // O que pedimos (o PipeWire converte o resto); o que ele combinou vai para o registro.
        ab.modo = .{ .tipo = if (so_app) .pipewire_app else .pipewire, .hz = 48000, .canais = 2, .bits = 16, .app = .de(app) };
        const f = api() orelse return falhaSom(ab, .carregar_pipewire, 0, lib_motivo[0..lib_motivo_len]);
        const s = gpa.create(Som) catch return falhaSom(ab, .memoria, 0, "");
        errdefer gpa.destroy(s);
        const g: ?*Grafo = if (so_app) (gpa.create(Grafo) catch return falhaSom(ab, .memoria, 0, "")) else null;
        errdefer if (g) |x| gpa.destroy(x);
        const base = Base.abre(f, "larper-som-tela") catch return falhaSom(ab, .loop, errnoNeg(), "");
        s.* = .{ .gpa = gpa, .b = base, .fila = fila, .trava = trava, .cont = cont, .grafo = g };
        errdefer s.b.fecha(s.stream);
        s.events = .{ .state_changed = estado, .param_changed = mudouParam, .process = processa };
        f.pw_thread_loop_lock(s.b.tl);
        defer f.pw_thread_loop_unlock(s.b.tl);
        s.b.core = f.pw_context_connect(s.b.ctx, null, 0) orelse return falhaSom(ab, .conectar, errnoNeg(), "");
        if (g) |x| {
            x.* = .{ .f = f, .core = s.b.core.?, .pid_nosso = pidNosso(), .app = .de(app) };
            if (!x.liga()) return falhaSom(ab, .registro, errnoNeg(), "");
        }
        // Com um programa, o gerenciador da sessão não liga o nosso stream em nada.
        const props_txt = if (so_app)
            "media.type=Audio media.category=Capture media.role=Music node.autoconnect=false node.latency=480/48000"
        else
            "media.type=Audio media.category=Capture media.role=Music stream.capture.sink=true node.latency=480/48000";
        const props = f.pw_properties_new_string(props_txt) orelse return falhaSom(ab, .propriedades, errnoNeg(), "");
        s.stream = f.pw_stream_new(s.b.core.?, "larperCord (som da tela)", props) orelse return falhaSom(ab, .stream_new, errnoNeg(), "");
        f.pw_stream_add_listener(s.stream.?, &s.hook, &s.events, s);
        // O formato diz os lados (FL, FR): as nossas portas de entrada saem com eles.
        const p = pod.formatoAudio(&s.param) orelse return falhaSom(ab, .pod, 0, "");
        const lista = [_]*const anyopaque{p.ptr};
        const flags = if (so_app) flag_map_buffers else flag_autoconnect | flag_map_buffers;
        const rc = f.pw_stream_connect(s.stream.?, direcao_entrada, id_qualquer, flags, &lista, 1);
        if (rc < 0) return falhaSom(ab, .stream_connect, rc, "");
        const rt = f.pw_thread_loop_start(s.b.tl);
        if (rt < 0) return falhaSom(ab, .thread_start, rt, "");
        return s;
    }

    pub fn fecha(s: *Som) void {
        // Desconectar o core leva junto o registro, os nós e as ligações.
        s.b.fecha(s.stream);
        if (s.grafo) |g| s.gpa.destroy(g);
        s.gpa.destroy(s);
    }

    /// Com um programa escolhido: se algum stream dele toca, está parado ou nenhum existe
    /// (null: todo o som).
    pub fn appEstado(s: *const Som) ?som_app.AppEstado {
        const g = s.grafo orelse return null;
        return som_app.appEstado(g.n_app.load(.acquire), g.n_tocando.load(.acquire), g.n_lig.load(.acquire));
    }

    /// Para o registro: os streams do programa, quantos tocam, as ligações feitas e as
    /// recusadas.
    pub fn contasApp(s: *const Som) ?[4]u32 {
        const g = s.grafo orelse return null;
        return .{ g.n_app.load(.acquire), g.n_tocando.load(.acquire), g.n_lig.load(.acquire), g.recusas.load(.acquire) + g.caidas.load(.acquire) };
    }

    /// Na thread da tela, a cada volta: o formato combinado e o nó no registro quando chegam,
    /// e o porquê se o stream deu erro ou desconectou depois de tocar (null: segue).
    pub fn confere(s: *Som) ?tela_som.Motivo {
        if (s.formato_novo.swap(false, .acq_rel)) {
            s.trava.lock();
            const a = s.formato;
            s.trava.unlock();
            const nosso = a.formato == pod.audio_s16le and a.rate == 48000 and a.canais == 2;
            std.log.info("tela: o som do PipeWire combinou o formato 0x{X} ({s}), {d} Hz, {d} canais{s}", .{ a.formato, if (a.formato == pod.audio_s16le) "S16LE" else "outro", a.rate, a.canais, if (nosso) "" else " (não é o pedido: S16LE 48000 Hz 2 canais)" });
        }
        const sit = s.situacao.load(.acquire);
        if (sit == s.vista) return null;
        s.vista = sit;
        switch (sit) {
            .abrindo => {},
            .tocando => std.log.info("tela: o som do PipeWire está tocando (o nosso nó: {d})", .{s.no.load(.acquire)}),
            .falhou => return .comDetalhe(.stream_erro, 0, s.erro[0..s.erro_len]),
            .acabou => return .de(.desconectou, 0),
        }
        return null;
    }

    fn estado(data: Cb, _: c_int, novo: c_int, msg: ?[*:0]const u8) callconv(.c) void {
        const s: *Som = @ptrCast(@alignCast(data.?));
        if (novo == estado_erro and s.situacao.load(.acquire) != .falhou) {
            // A primeira mensagem fica (a thread da tela lê depois de ver `falhou`).
            if (msg) |mz| {
                const txt = std.mem.span(mz);
                s.erro_len = @min(txt.len, s.erro.len);
                @memcpy(s.erro[0..s.erro_len], txt[0..s.erro_len]);
            }
            s.situacao.store(.falhou, .release);
        }
        if (novo == estado_tocando) {
            if (s.stream) |st| s.no.store(s.b.f.pw_stream_get_node_id(st), .release);
            s.situacao.store(.tocando, .release);
        }
        // Com um programa: o nosso nó existe (pausado até a primeira ligação): agora dá para
        // ligar as portas dele nas nossas.
        if (novo == estado_pausado or novo == estado_tocando) {
            if (s.grafo) |g| if (g.meu_no == id_qualquer) {
                if (s.stream) |st| g.meu_no = s.b.f.pw_stream_get_node_id(st);
                g.religa();
            };
        }
        // O PipeWire caiu (ou o nó sumiu de vez) com o som tocando.
        if (novo == estado_desconectado and s.situacao.load(.acquire) == .tocando) s.situacao.store(.acabou, .release);
    }

    fn mudouParam(data: Cb, id: u32, p: ?*const anyopaque) callconv(.c) void {
        const s: *Som = @ptrCast(@alignCast(data.?));
        if (id != pod.param.format) return;
        const a = pod.leAudio(pod.deMemoria(@ptrCast(p orelse return))) orelse return;
        s.trava.lock();
        s.formato = a;
        s.trava.unlock();
        s.formato_novo.store(true, .release);
    }

    fn processa(data: Cb) callconv(.c) void {
        const s: *Som = @ptrCast(@alignCast(data.?));
        const st = s.stream orelse return;
        while (s.b.f.pw_stream_dequeue_buffer(st)) |b| {
            defer _ = s.b.f.pw_stream_queue_buffer(st, b);
            const sb = b.buffer orelse continue;
            if (sb.n_datas < 1) continue;
            const d = &(sb.datas orelse continue)[0];
            const base: [*]const u8 = @ptrCast(d.data orelse continue);
            const ch = d.chunk orelse continue;
            if (ch.offset >= d.maxsize) continue;
            const n = @min(ch.size, d.maxsize - ch.offset) / 2;
            const amostras: [*]align(1) const i16 = @ptrCast(base + ch.offset);
            s.cont.um(.pacotes);
            s.cont.soma(.quadros, n / 2);
            if (n > 0 and tela_som.tudoZero(amostras[0..n])) s.cont.um(.silenciosos);
            s.trava.lock();
            defer s.trava.unlock();
            var i: usize = 0;
            // Em pedaços (a fila lê de um slice alinhado).
            var tmp: [512]i16 = undefined;
            while (i < n) {
                const k = @min(tmp.len, n - i);
                for (0..k) |j| tmp[j] = amostras[i + j];
                s.fila.poe(tmp[0..k]);
                i += k;
            }
        }
    }
};

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

test "pipewire: buffer de mentira com passo e recorte vira o quadro certo" {
    const gpa = t.allocator;
    // 8×4 BGRx com 16 bytes sobrando por linha, a 64 bytes do começo do bloco.
    const w = 8;
    const h = 4;
    const passo = w * 4 + 16;
    var bloco: [64 + passo * h]u8 = @splat(0);
    for (0..h) |y| for (0..w) |x| {
        const o = 64 + y * passo + x * 4;
        // A metade da direita verde, a da esquerda azul.
        bloco[o] = if (x < 4) 255 else 0;
        bloco[o + 1] = if (x < 4) 0 else 255;
        bloco[o + 2] = 0;
    };
    var chunk: SpaChunk = .{ .offset = 64, .size = passo * h, .stride = passo, .flags = 0 };
    var dados = [_]SpaData{.{ .type = data_memfd, .flags = 0, .fd = 7, .mapoffset = 0, .maxsize = bloco.len, .data = &bloco, .chunk = &chunk }};
    var regiao: SpaRegiao = .{ .x = 4, .y = 0, .w = 4, .h = 4 };
    var metas = [_]SpaMeta{ .{ .type = 1, .size = 32, .data = null }, .{ .type = pod.meta_recorte, .size = 16, .data = &regiao } };
    const sb: SpaBuffer = .{ .n_metas = 2, .n_datas = 1, .metas = &metas, .datas = &dados };
    const fmtv: pod.Video = .{ .formato = .bgrx, .w = w, .h = h };
    const lido = lerBuffer(&sb, fmtv).?;
    try t.expectEqual(@as(u32, passo), lido.q.passo);
    try t.expectEqual(tf.Recorte{ .x = 4, .y = 0, .w = 4, .h = 4 }, lido.recorte.?);
    // Recortado e convertido: só o verde.
    var cv = tf.Conversor.init(gpa);
    defer cv.deinit();
    const fmt = @import("../core/camera_formato.zig");
    var out: [fmt.tamanhoI420(4, 4)]u8 = undefined;
    try cv.converte(lido.q.recortado(lido.recorte), &out, 4, 4);
    for (out[0..16]) |y| try t.expectEqual(fmt.yuv(0, 255, 0)[0], y);
    // Sem passo no chunk: w × 4.
    chunk.stride = 0;
    try t.expectEqual(@as(u32, w * 4), lerBuffer(&sb, fmtv).?.q.passo);
    chunk.stride = passo;
    // RGBx: o azul daqui vira vermelho (as cores trocam de lugar).
    const rgbx = lerBuffer(&sb, .{ .formato = .rgbx, .w = w, .h = h }).?;
    try cv.converte(rgbx.q.recortado(.{ .x = 0, .y = 0, .w = 4, .h = 4 }), &out, 4, 4);
    try t.expectEqual(fmt.yuv(255, 0, 0)[0], out[0]);
    // Vazio (só o cursor mexeu), corrompido, DMA-BUF, menor que o formato: nada.
    chunk.size = 0;
    try t.expect(lerBuffer(&sb, fmtv) == null);
    chunk.size = passo * h;
    chunk.flags = 1;
    try t.expect(lerBuffer(&sb, fmtv) == null);
    chunk.flags = 0;
    dados[0].type = 3;
    try t.expect(lerBuffer(&sb, fmtv) == null);
    dados[0].type = data_memptr;
    try t.expect(lerBuffer(&sb, .{ .formato = .bgrx, .w = w, .h = h + 4 }) == null);
    try t.expect(lerBuffer(&sb, fmtv) != null);
}

var removidos: u32 = 0;
fn contaRemovido(_: *SpaHook) callconv(.c) void {
    removidos += 1;
}

test "pipewire: o gancho sai da lista do proxy antes de o lugar ser reusado" {
    // Uma lista de quem ouve (circular, com a cabeça) e três ganchos, como a do proxy.
    const Elo = extern struct { next: ?*anyopaque, prev: ?*anyopaque };
    var cabeca: Elo = undefined;
    var a: SpaHook = .{};
    var b: SpaHook = .{ .removed = @ptrCast(&contaRemovido) };
    var c: SpaHook = .{};
    cabeca = .{ .next = &a, .prev = &c };
    a.next = &b;
    a.prev = &cabeca;
    b.next = &c;
    b.prev = &a;
    c.next = &cabeca;
    c.prev = &b;
    removidos = 0;
    hookRemove(&b);
    // Os vizinhos passam a apontar um para o outro; o gancho tirado fica solto.
    try t.expectEqual(@as(?*anyopaque, &c), a.next);
    try t.expectEqual(@as(?*anyopaque, &a), c.prev);
    try t.expect(b.next == null and b.prev == null);
    try t.expectEqual(@as(u32, 1), removidos);
    // De novo (o lugar já limpo): a lista não muda; só o aviso.
    hookRemove(&b);
    try t.expectEqual(@as(?*anyopaque, &c), a.next);
    // O de um lugar nunca ligado: nada.
    var solto: SpaHook = .{};
    hookRemove(&solto);
    try t.expect(solto.next == null);
    hookRemove(&a);
    hookRemove(&c);
    try t.expectEqual(@as(?*anyopaque, &cabeca), cabeca.next);
    try t.expectEqual(@as(?*anyopaque, &cabeca), cabeca.prev);
}
