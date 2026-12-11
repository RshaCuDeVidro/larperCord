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
//!    o stream desconectado no meio) chega à thread da tela por `confere`.
//!
//! Os campos das estruturas (spa_buffer, spa_data, spa_chunk, spa_meta, pw_buffer,
//! spa_hook, pw_stream_events) e os números foram conferidos nos cabeçalhos do PipeWire 1.6;
//! os pods vêm de core/pw_pod.zig.
const std = @import("std");
const builtin = @import("builtin");
const pod = @import("../core/pw_pod.zig");
const tf = @import("../core/tela_formato.zig");
const tela_audio = @import("../core/tela_audio.zig");
const tela_som = @import("../core/tela_som.zig");

pub const SpaChunk = extern struct { offset: u32, size: u32, stride: i32, flags: i32 };
pub const SpaData = extern struct { type: u32, flags: u32, fd: i64, mapoffset: u32, maxsize: u32, data: ?*anyopaque, chunk: ?*SpaChunk };
pub const SpaMeta = extern struct { type: u32, size: u32, data: ?*anyopaque };
pub const SpaBuffer = extern struct { n_metas: u32, n_datas: u32, metas: ?[*]SpaMeta, datas: ?[*]SpaData };
pub const PwBuffer = extern struct { buffer: ?*SpaBuffer, user_data: ?*anyopaque, size: u64, requested: u64, time: u64 };
/// spa_meta_region: a posição (x, y) e o tamanho (w, h).
pub const SpaRegiao = extern struct { x: i32, y: i32, w: u32, h: u32 };
pub const SpaHook = extern struct { next: ?*anyopaque = null, prev: ?*anyopaque = null, funcs: ?*const anyopaque = null, data: ?*anyopaque = null, removed: ?*const anyopaque = null, priv: ?*anyopaque = null };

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

// --- O som da saída padrão ------------------------------------------------------------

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

    /// O monitor da saída padrão, na conexão normal com o PipeWire da sessão. Na falha, o
    /// passo e o erro em `ab.motivo`.
    pub fn abre(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava, cont: *tela_som.Contagem, ab: *tela_som.Abertura) !*Som {
        // O que pedimos (o PipeWire converte o resto); o que ele combinou vai para o registro.
        ab.modo = .{ .tipo = .pipewire, .hz = 48000, .canais = 2, .bits = 16 };
        const f = api() orelse return falhaSom(ab, .carregar_pipewire, 0, lib_motivo[0..lib_motivo_len]);
        const s = gpa.create(Som) catch return falhaSom(ab, .memoria, 0, "");
        errdefer gpa.destroy(s);
        const base = Base.abre(f, "larper-som-tela") catch return falhaSom(ab, .loop, errnoNeg(), "");
        s.* = .{ .gpa = gpa, .b = base, .fila = fila, .trava = trava, .cont = cont };
        errdefer s.b.fecha(s.stream);
        s.events = .{ .state_changed = estado, .param_changed = mudouParam, .process = processa };
        f.pw_thread_loop_lock(s.b.tl);
        defer f.pw_thread_loop_unlock(s.b.tl);
        s.b.core = f.pw_context_connect(s.b.ctx, null, 0) orelse return falhaSom(ab, .conectar, errnoNeg(), "");
        const props = f.pw_properties_new_string("media.type=Audio media.category=Capture media.role=Music stream.capture.sink=true node.latency=480/48000") orelse return falhaSom(ab, .propriedades, errnoNeg(), "");
        s.stream = f.pw_stream_new(s.b.core.?, "larperCord (som da tela)", props) orelse return falhaSom(ab, .stream_new, errnoNeg(), "");
        f.pw_stream_add_listener(s.stream.?, &s.hook, &s.events, s);
        const p = pod.formatoAudio(&s.param) orelse return falhaSom(ab, .pod, 0, "");
        const lista = [_]*const anyopaque{p.ptr};
        const rc = f.pw_stream_connect(s.stream.?, direcao_entrada, id_qualquer, flag_autoconnect | flag_map_buffers, &lista, 1);
        if (rc < 0) return falhaSom(ab, .stream_connect, rc, "");
        const rt = f.pw_thread_loop_start(s.b.tl);
        if (rt < 0) return falhaSom(ab, .thread_start, rt, "");
        return s;
    }

    pub fn fecha(s: *Som) void {
        s.b.fecha(s.stream);
        s.gpa.destroy(s);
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
