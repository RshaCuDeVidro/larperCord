//! A câmera no Linux: V4L2 direto, com os ioctls declarados aqui à mão (conferidos com o
//! linux/videodev2.h: tamanhos das structs e números dos pedidos, 64 bits). Sem biblioteca
//! nenhuma além do kernel.
//!
//! Tudo passa por `Io` (abrir, fechar, ioctl, mmap, esperar), para os testes ensaiarem a
//! conversa inteira com uma câmera de mentira: a lista de formatos, tamanhos e intervalos,
//! a escolha do modo, os buffers mapeados e os quadros que saem. O `Io` de verdade
//! (`Sistema`) só é usado quando a pessoa liga a câmera ou abre a lista de câmeras.
//!
//! O fluxo: QUERYCAP (o nome e se captura vídeo em streaming), ENUM_FMT / ENUM_FRAMESIZES /
//! ENUM_FRAMEINTERVALS (os modos), S_FMT e S_PARM (o modo escolhido), REQBUFS, QUERYBUF e
//! mmap (4 buffers), QBUF e STREAMON; cada quadro é um DQBUF (o buffer fica conosco até o
//! próximo pedido) e volta com QBUF.
const std = @import("std");
const fmt = @import("../core/camera_formato.zig");

pub const Fourcc = u32;

// --- As structs do videodev2.h (x86_64 e aarch64) ----------------------------------

pub const Capability = extern struct {
    driver: [16]u8,
    card: [32]u8,
    bus_info: [32]u8,
    version: u32,
    capabilities: u32,
    device_caps: u32,
    reserved: [3]u32,
};

pub const FmtDesc = extern struct {
    index: u32,
    type: u32,
    flags: u32,
    description: [32]u8,
    pixelformat: u32,
    mbus_code: u32,
    reserved: [3]u32,
};

pub const FrmSizeEnum = extern struct {
    index: u32,
    pixel_format: u32,
    type: u32,
    /// Discreto: largura e altura; em degraus: min_w, max_w, step_w, min_h, max_h, step_h.
    u: [6]u32,
    reserved: [2]u32,
};

pub const FrmIvalEnum = extern struct {
    index: u32,
    pixel_format: u32,
    width: u32,
    height: u32,
    type: u32,
    /// Discreto: numerador e denominador (segundos por quadro); em degraus: min, max, passo.
    u: [6]u32,
    reserved: [2]u32,
};

pub const PixFormat = extern struct {
    width: u32,
    height: u32,
    pixelformat: u32,
    field: u32,
    bytesperline: u32,
    sizeimage: u32,
    colorspace: u32,
    priv: u32,
    flags: u32,
    ycbcr_enc: u32,
    quantization: u32,
    xfer_func: u32,
};

pub const Format = extern struct {
    type: u32,
    _pad: u32 = 0,
    pix: PixFormat,
    raw: [200 - @sizeOf(PixFormat)]u8 = @splat(0),
};

pub const StreamParm = extern struct {
    type: u32,
    capability: u32,
    capturemode: u32,
    /// Segundos por quadro.
    num: u32,
    den: u32,
    extendedmode: u32,
    readbuffers: u32,
    reserved: [4]u32,
    raw: [200 - 40]u8 = @splat(0),
};

pub const RequestBuffers = extern struct {
    count: u32,
    type: u32,
    memory: u32,
    capabilities: u32,
    flags: u8,
    reserved: [3]u8,
};

pub const Buffer = extern struct {
    index: u32,
    type: u32,
    bytesused: u32,
    flags: u32,
    field: u32,
    _pad: u32 = 0,
    timestamp: [2]i64,
    timecode: [16]u8,
    sequence: u32,
    memory: u32,
    offset: u64,
    length: u32,
    reserved2: u32,
    request_fd: u32,
    _pad2: u32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(Capability) == 104);
    std.debug.assert(@sizeOf(FmtDesc) == 64);
    std.debug.assert(@sizeOf(FrmSizeEnum) == 44);
    std.debug.assert(@sizeOf(FrmIvalEnum) == 52);
    std.debug.assert(@sizeOf(Format) == 208);
    std.debug.assert(@sizeOf(StreamParm) == 204);
    std.debug.assert(@sizeOf(RequestBuffers) == 20);
    std.debug.assert(@sizeOf(Buffer) == 88);
    std.debug.assert(@offsetOf(Buffer, "sequence") == 56 and @offsetOf(Buffer, "offset") == 64 and @offsetOf(Buffer, "length") == 72);
}

pub const QUERYCAP: u32 = 0x80685600;
pub const ENUM_FMT: u32 = 0xc0405602;
pub const S_FMT: u32 = 0xc0d05605;
pub const REQBUFS: u32 = 0xc0145608;
pub const QUERYBUF: u32 = 0xc0585609;
pub const QBUF: u32 = 0xc058560f;
pub const DQBUF: u32 = 0xc0585611;
pub const STREAMON: u32 = 0x40045612;
pub const STREAMOFF: u32 = 0x40045613;
pub const S_PARM: u32 = 0xc0cc5616;
pub const ENUM_FRAMESIZES: u32 = 0xc02c564a;
pub const ENUM_FRAMEINTERVALS: u32 = 0xc034564b;

pub const CAP_VIDEO_CAPTURE: u32 = 0x1;
pub const CAP_STREAMING: u32 = 0x04000000;
pub const CAP_DEVICE_CAPS: u32 = 0x80000000;
pub const BUF_TYPE_CAPTURE: u32 = 1;
pub const MEMORY_MMAP: u32 = 1;
pub const FIELD_NONE: u32 = 1;
pub const SIZE_DISCRETE: u32 = 1;
pub const IVAL_DISCRETE: u32 = 1;
pub const CAP_TIMEPERFRAME: u32 = 0x1000;

/// Os tamanhos comuns que uma câmera "em degraus" provavelmente aceita (os que caem dentro
/// da faixa e do passo dela entram como modos).
const tamanhos_comuns = [_][2]u16{ .{ 320, 240 }, .{ 640, 360 }, .{ 640, 480 }, .{ 848, 480 }, .{ 960, 540 }, .{ 1280, 720 }, .{ 1920, 1080 } };
const qps_comuns = [_]u8{ 15, 24, 30, 60 };

pub const max_modos = 96;
pub const n_buffers = 4;

pub const Erro = error{ NaoAbriu, NaoEhCamera, SemModo, NaoConfigurou, SemBuffers, Mmap, NaoIniciou, Leitura };

/// Uma câmera aberta, sobre o `Io` dado.
pub fn Camera(comptime Io: type) type {
    return struct {
        const Self = @This();

        io: Io,
        fd: i32,
        nome: [32]u8 = @splat(0),
        modos: [max_modos]fmt.Modo = undefined,
        n_modos: usize = 0,
        /// O modo em uso e o que o driver disse do formato.
        modo: fmt.Modo = undefined,
        bytesperline: u32 = 0,
        mapas: [n_buffers][]u8 = undefined,
        n_mapas: usize = 0,
        /// O buffer que está conosco (devolvido no próximo `quadro`).
        com_a_gente: ?u32 = null,
        ligada: bool = false,

        /// Abre e confere que captura vídeo. `caminho`: /dev/videoN.
        pub fn abre(io: Io, caminho: [:0]const u8) Erro!Self {
            const fd = io.abre(caminho) orelse return error.NaoAbriu;
            var s: Self = .{ .io = io, .fd = fd };
            var cap: Capability = std.mem.zeroes(Capability);
            if (io.ioctl(fd, QUERYCAP, &cap) != 0 or !capturaVideo(&cap)) {
                io.fecha(fd);
                return error.NaoEhCamera;
            }
            @memcpy(&s.nome, &cap.card);
            return s;
        }

        pub fn nomeSlice(s: *const Self) []const u8 {
            return std.mem.sliceTo(&s.nome, 0);
        }

        /// Todos os modos dos formatos que sabemos usar.
        pub fn listaModos(s: *Self) void {
            s.n_modos = 0;
            var i: u32 = 0;
            while (i < 64) : (i += 1) {
                var d = std.mem.zeroes(FmtDesc);
                d.index = i;
                d.type = BUF_TYPE_CAPTURE;
                if (s.io.ioctl(s.fd, ENUM_FMT, &d) != 0) break;
                const f = fmt.Formato.deFourcc(d.pixelformat) orelse continue;
                s.tamanhos(f, d.pixelformat);
            }
        }

        fn tamanhos(s: *Self, f: fmt.Formato, cc: u32) void {
            var i: u32 = 0;
            while (i < 64) : (i += 1) {
                var z = std.mem.zeroes(FrmSizeEnum);
                z.index = i;
                z.pixel_format = cc;
                if (s.io.ioctl(s.fd, ENUM_FRAMESIZES, &z) != 0) break;
                if (z.type == SIZE_DISCRETE) {
                    s.intervalos(f, cc, z.u[0], z.u[1]);
                    continue;
                }
                // Contínuo ou em degraus: os tamanhos comuns que cabem.
                const min_w = z.u[0];
                const max_w = z.u[1];
                const passo_w = @max(z.u[2], 1);
                const min_h = z.u[3];
                const max_h = z.u[4];
                const passo_h = @max(z.u[5], 1);
                for (tamanhos_comuns) |tc| {
                    if (tc[0] < min_w or tc[0] > max_w or tc[1] < min_h or tc[1] > max_h) continue;
                    if ((tc[0] - min_w) % passo_w != 0 or (tc[1] - min_h) % passo_h != 0) continue;
                    s.intervalos(f, cc, tc[0], tc[1]);
                }
                break;
            }
        }

        fn intervalos(s: *Self, f: fmt.Formato, cc: u32, w: u32, h: u32) void {
            if (w > 4096 or h > 4096) return;
            var i: u32 = 0;
            var algum = false;
            while (i < 32) : (i += 1) {
                var v = std.mem.zeroes(FrmIvalEnum);
                v.index = i;
                v.pixel_format = cc;
                v.width = w;
                v.height = h;
                if (s.io.ioctl(s.fd, ENUM_FRAMEINTERVALS, &v) != 0) break;
                if (v.type == IVAL_DISCRETE) {
                    if (v.u[0] == 0) continue;
                    s.poe(.{ .formato = f, .w = @intCast(w), .h = @intCast(h), .fps = @intCast(@min(v.u[1] / v.u[0], 240)) });
                    algum = true;
                    continue;
                }
                // Faixa: os qps comuns dentro dela (min e max em segundos por quadro).
                const min_s = @as(f64, @floatFromInt(v.u[0])) / @as(f64, @floatFromInt(@max(v.u[1], 1)));
                const max_s = @as(f64, @floatFromInt(v.u[2])) / @as(f64, @floatFromInt(@max(v.u[3], 1)));
                for (qps_comuns) |q| {
                    const sq = 1.0 / @as(f64, @floatFromInt(q));
                    if (sq + 1e-9 >= min_s and sq - 1e-9 <= max_s) s.poe(.{ .formato = f, .w = @intCast(w), .h = @intCast(h), .fps = q });
                }
                algum = true;
                break;
            }
            // Sem intervalos (drivers velhos): supõe 30.
            if (!algum) s.poe(.{ .formato = f, .w = @intCast(w), .h = @intCast(h), .fps = 30 });
        }

        fn poe(s: *Self, m: fmt.Modo) void {
            for (s.modos[0..s.n_modos]) |x| if (std.meta.eql(x, m)) return;
            if (s.n_modos == max_modos) return;
            s.modos[s.n_modos] = m;
            s.n_modos += 1;
        }

        pub fn modosSlice(s: *const Self) []const fmt.Modo {
            return s.modos[0..s.n_modos];
        }

        /// Configura o modo, mapeia os buffers e começa a capturar.
        pub fn inicia(s: *Self, m: fmt.Modo) Erro!void {
            var f = std.mem.zeroes(Format);
            f.type = BUF_TYPE_CAPTURE;
            f.pix.width = m.w;
            f.pix.height = m.h;
            f.pix.pixelformat = m.formato.fourcc();
            f.pix.field = FIELD_NONE;
            if (s.io.ioctl(s.fd, S_FMT, &f) != 0) return error.NaoConfigurou;
            // O driver pode trocar o tamanho; vale o que ele disse.
            const formato = fmt.Formato.deFourcc(f.pix.pixelformat) orelse return error.NaoConfigurou;
            if (f.pix.width < 16 or f.pix.height < 16 or f.pix.width > 4096 or f.pix.height > 4096) return error.NaoConfigurou;
            s.modo = .{ .formato = formato, .w = @intCast(f.pix.width), .h = @intCast(f.pix.height), .fps = m.fps };
            s.bytesperline = if (f.pix.bytesperline != 0) f.pix.bytesperline else switch (formato) {
                .yuyv => f.pix.width * 2,
                else => f.pix.width,
            };
            var p = std.mem.zeroes(StreamParm);
            p.type = BUF_TYPE_CAPTURE;
            p.num = 1;
            p.den = m.fps;
            // Nem toda câmera deixa escolher os qps: segue com o que ela tiver.
            _ = s.io.ioctl(s.fd, S_PARM, &p);
            var rb = std.mem.zeroes(RequestBuffers);
            rb.count = n_buffers;
            rb.type = BUF_TYPE_CAPTURE;
            rb.memory = MEMORY_MMAP;
            if (s.io.ioctl(s.fd, REQBUFS, &rb) != 0 or rb.count == 0) return error.SemBuffers;
            const n = @min(rb.count, n_buffers);
            errdefer s.desmapeia();
            for (0..n) |i| {
                var b = std.mem.zeroes(Buffer);
                b.index = @intCast(i);
                b.type = BUF_TYPE_CAPTURE;
                b.memory = MEMORY_MMAP;
                if (s.io.ioctl(s.fd, QUERYBUF, &b) != 0 or b.length == 0) return error.SemBuffers;
                s.mapas[i] = s.io.mapeia(s.fd, b.length, b.offset) orelse return error.Mmap;
                s.n_mapas = i + 1;
                if (s.io.ioctl(s.fd, QBUF, &b) != 0) return error.SemBuffers;
            }
            var tipo: u32 = BUF_TYPE_CAPTURE;
            if (s.io.ioctl(s.fd, STREAMON, &tipo) != 0) return error.NaoIniciou;
            s.ligada = true;
        }

        pub const Quadro = struct { dados: []const u8, sequencia: u32 };

        /// O próximo quadro (o buffer fica conosco até a próxima chamada). null: nada em
        /// `espera_ms`, ou erro de leitura (`erro` diz qual).
        pub fn quadro(s: *Self, espera_ms: i32) Erro!?Quadro {
            if (!s.ligada) return error.Leitura;
            if (s.com_a_gente) |i| {
                var b = std.mem.zeroes(Buffer);
                b.index = i;
                b.type = BUF_TYPE_CAPTURE;
                b.memory = MEMORY_MMAP;
                s.com_a_gente = null;
                if (s.io.ioctl(s.fd, QBUF, &b) != 0) return error.Leitura;
            }
            if (!s.io.espera(s.fd, espera_ms)) return null;
            var b = std.mem.zeroes(Buffer);
            b.type = BUF_TYPE_CAPTURE;
            b.memory = MEMORY_MMAP;
            const rc = s.io.ioctl(s.fd, DQBUF, &b);
            // EAGAIN: acordou sem quadro.
            if (rc == -11) return null;
            if (rc != 0 or b.index >= s.n_mapas) return error.Leitura;
            s.com_a_gente = b.index;
            const m = s.mapas[b.index];
            return .{ .dados = m[0..@min(b.bytesused, m.len)], .sequencia = b.sequence };
        }

        fn desmapeia(s: *Self) void {
            for (s.mapas[0..s.n_mapas]) |m| s.io.desmapeia(m);
            s.n_mapas = 0;
        }

        pub fn fecha(s: *Self) void {
            if (s.ligada) {
                var tipo: u32 = BUF_TYPE_CAPTURE;
                _ = s.io.ioctl(s.fd, STREAMOFF, &tipo);
                s.ligada = false;
            }
            s.desmapeia();
            s.io.fecha(s.fd);
        }
    };
}

/// Captura vídeo em streaming? (O nó de metadados de uma câmera UVC não captura.)
pub fn capturaVideo(cap: *const Capability) bool {
    const caps = if (cap.capabilities & CAP_DEVICE_CAPS != 0) cap.device_caps else cap.capabilities;
    return caps & CAP_VIDEO_CAPTURE != 0 and caps & CAP_STREAMING != 0;
}

/// O `Io` de verdade (o kernel). Só no Linux.
pub const Sistema = struct {
    const linux = std.os.linux;

    pub fn abre(_: Sistema, caminho: [:0]const u8) ?i32 {
        const rc = linux.open(caminho.ptr, .{ .ACCMODE = .RDWR, .NONBLOCK = true, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return null;
        return @intCast(rc);
    }

    pub fn fecha(_: Sistema, fd: i32) void {
        _ = linux.close(fd);
    }

    pub fn ioctl(_: Sistema, fd: i32, pedido: u32, arg: *anyopaque) i32 {
        while (true) {
            const rc = linux.ioctl(fd, pedido, @intFromPtr(arg));
            const e = linux.errno(rc);
            if (e == .INTR) continue;
            if (e == .SUCCESS) return 0;
            return -@as(i32, @intCast(@intFromEnum(e)));
        }
    }

    pub fn mapeia(_: Sistema, fd: i32, len: u32, offset: u64) ?[]u8 {
        const rc = linux.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, @intCast(offset));
        if (linux.errno(rc) != .SUCCESS) return null;
        return @as([*]u8, @ptrFromInt(rc))[0..len];
    }

    pub fn desmapeia(_: Sistema, m: []u8) void {
        _ = linux.munmap(m.ptr, m.len);
    }

    pub fn espera(_: Sistema, fd: i32, ms: i32) bool {
        var p = [1]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        const rc = linux.poll(&p, 1, ms);
        if (linux.errno(rc) != .SUCCESS) return false;
        return rc > 0 and p[0].revents & linux.POLL.IN != 0;
    }
};

/// Uma câmera da lista: o caminho e o nome que o driver dá.
pub const Item = struct {
    caminho: [24]u8 = @splat(0),
    nome: [32]u8 = @splat(0),

    pub fn caminhoZ(i: *const Item) [:0]const u8 {
        const n = std.mem.indexOfScalar(u8, &i.caminho, 0) orelse i.caminho.len - 1;
        return i.caminho[0..n :0];
    }
    pub fn nomeSlice(i: *const Item) []const u8 {
        return std.mem.sliceTo(&i.nome, 0);
    }
};

/// As câmeras de /dev/video0 a /dev/video63 (só as que capturam). Abre cada uma o tempo
/// de perguntar o nome; não liga nenhuma.
pub fn lista(io: anytype, out: []Item) usize {
    var n: usize = 0;
    for (0..64) |i| {
        if (n == out.len) break;
        var b: [24]u8 = @splat(0);
        const caminho = std.fmt.bufPrintSentinel(&b, "/dev/video{d}", .{i}, 0) catch continue;
        var c = Camera(@TypeOf(io)).abre(io, caminho) catch continue;
        defer io.fecha(c.fd);
        out[n] = .{};
        @memcpy(out[n].caminho[0..caminho.len], caminho);
        @memcpy(&out[n].nome, &c.nome);
        n += 1;
    }
    return n;
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

/// Uma câmera de mentira: responde aos ioctls como uma webcam UVC (MJPEG em degraus e YUYV
/// discreto), entrega quadros YUYV sintéticos e conta o que foi pedido. Nenhum aparelho.
const Falsa = struct {
    estado: *Estado,

    const Estado = struct {
        abertos: u32 = 0,
        fechados: u32 = 0,
        streamon: bool = false,
        fila: [n_buffers]bool = @splat(false),
        buffers: [n_buffers][1024]u8 = undefined,
        mapeados: u32 = 0,
        seq: u32 = 0,
        fmt_pedido: PixFormat = undefined,
        qps_pedido: u32 = 0,
    };

    pub fn abre(f: Falsa, caminho: [:0]const u8) ?i32 {
        if (std.mem.eql(u8, caminho, "/dev/video0")) {
            f.estado.abertos += 1;
            return 100;
        }
        if (std.mem.eql(u8, caminho, "/dev/video1")) {
            f.estado.abertos += 1;
            return 101;
        }
        return null;
    }

    pub fn fecha(f: Falsa, _: i32) void {
        f.estado.fechados += 1;
    }

    pub fn ioctl(f: Falsa, fd: i32, pedido: u32, arg: *anyopaque) i32 {
        const e = f.estado;
        switch (pedido) {
            QUERYCAP => {
                const c: *Capability = @ptrCast(@alignCast(arg));
                @memcpy(c.card[0..13], "Câmera Teste");
                c.capabilities = CAP_DEVICE_CAPS | CAP_VIDEO_CAPTURE | CAP_STREAMING | 0x00800000;
                // O nó de metadados captura metadados, não vídeo.
                c.device_caps = if (fd == 100) CAP_VIDEO_CAPTURE | CAP_STREAMING else 0x00800000 | CAP_STREAMING;
                return 0;
            },
            ENUM_FMT => {
                const d: *FmtDesc = @ptrCast(@alignCast(arg));
                const lista_f = [_]u32{ fmt.cc("MJPG"), fmt.cc("YUYV"), fmt.cc("H264") };
                if (d.index >= lista_f.len) return -22;
                d.pixelformat = lista_f[d.index];
                return 0;
            },
            ENUM_FRAMESIZES => {
                const z: *FrmSizeEnum = @ptrCast(@alignCast(arg));
                if (z.pixel_format == fmt.cc("MJPG")) {
                    if (z.index > 0) return -22;
                    z.type = 3;
                    z.u = .{ 160, 1280, 16, 120, 720, 8 };
                    return 0;
                }
                const discretos = [_][2]u32{ .{ 640, 480 }, .{ 1280, 720 } };
                if (z.index >= discretos.len) return -22;
                z.type = SIZE_DISCRETE;
                z.u[0] = discretos[z.index][0];
                z.u[1] = discretos[z.index][1];
                return 0;
            },
            ENUM_FRAMEINTERVALS => {
                const v: *FrmIvalEnum = @ptrCast(@alignCast(arg));
                if (v.pixel_format == fmt.cc("MJPG")) {
                    if (v.index > 0) return -22;
                    // Faixa de 1/30 a 1/5 s.
                    v.type = 3;
                    v.u = .{ 1, 30, 1, 5, 1, 30 };
                    return 0;
                }
                // YUYV: 30 qps em 640×480, só 10 em 1280×720.
                if (v.index > 0) return -22;
                v.type = IVAL_DISCRETE;
                v.u[0] = 1;
                v.u[1] = if (v.width == 640) 30 else 10;
                return 0;
            },
            S_FMT => {
                const p: *Format = @ptrCast(@alignCast(arg));
                e.fmt_pedido = p.pix;
                // O driver arredonda para o que tem e diz o passo da linha.
                p.pix.bytesperline = p.pix.width * 2 + 32;
                p.pix.sizeimage = p.pix.bytesperline * p.pix.height;
                return 0;
            },
            S_PARM => {
                const p: *StreamParm = @ptrCast(@alignCast(arg));
                e.qps_pedido = p.den;
                return 0;
            },
            REQBUFS => {
                const r: *RequestBuffers = @ptrCast(@alignCast(arg));
                if (r.memory != MEMORY_MMAP) return -22;
                r.count = 3;
                return 0;
            },
            QUERYBUF => {
                const b: *Buffer = @ptrCast(@alignCast(arg));
                b.length = 1024;
                b.offset = @as(u64, b.index) * 4096;
                return 0;
            },
            QBUF => {
                const b: *Buffer = @ptrCast(@alignCast(arg));
                if (e.fila[b.index]) return -22;
                e.fila[b.index] = true;
                return 0;
            },
            DQBUF => {
                const b: *Buffer = @ptrCast(@alignCast(arg));
                const i = for (e.fila, 0..) |x, k| {
                    if (x) break k;
                } else return -11;
                e.fila[i] = false;
                b.index = @intCast(i);
                // Um quadro YUYV 4×2 com o número da sequência no primeiro Y.
                @memset(&e.buffers[i], 0x80);
                e.buffers[i][0] = @truncate(e.seq);
                b.bytesused = 16;
                b.sequence = e.seq;
                e.seq += 1;
                return 0;
            },
            STREAMON => {
                e.streamon = true;
                return 0;
            },
            STREAMOFF => {
                e.streamon = false;
                return 0;
            },
            else => return -25,
        }
    }

    pub fn mapeia(f: Falsa, _: i32, len: u32, offset: u64) ?[]u8 {
        const i: usize = @intCast(offset / 4096);
        f.estado.mapeados += 1;
        return f.estado.buffers[i][0..len];
    }

    pub fn desmapeia(f: Falsa, _: []u8) void {
        f.estado.mapeados -= 1;
    }

    pub fn espera(_: Falsa, _: i32, _: i32) bool {
        return true;
    }
};

test "câmera V4L2: lista só quem captura, com o nome do QUERYCAP" {
    var e: Falsa.Estado = .{};
    const io: Falsa = .{ .estado = &e };
    var itens: [8]Item = undefined;
    const n = lista(io, &itens);
    try t.expectEqual(@as(usize, 1), n);
    try t.expectEqualStrings("/dev/video0", itens[0].caminhoZ());
    try t.expectEqualStrings("Câmera Teste", itens[0].nomeSlice());
    // Abriu as duas e fechou as duas.
    try t.expectEqual(@as(u32, 2), e.abertos);
    try t.expectEqual(e.abertos, e.fechados);
}

test "câmera V4L2: modos dos degraus e dos discretos, escolha e captura com buffers mapeados" {
    var e: Falsa.Estado = .{};
    const io: Falsa = .{ .estado = &e };
    var c = try Camera(Falsa).abre(io, "/dev/video0");
    c.listaModos();
    const modos = c.modosSlice();
    // O H264 que a câmera também oferece fica de fora; o MJPEG em degraus vira os tamanhos
    // comuns que caem no passo dela (o 1920×1080 passa do máximo).
    var tem_mjpeg_720_30 = false;
    var tem_yuyv_720_10 = false;
    var tem_1080 = false;
    for (modos) |m| {
        if (m.formato == .mjpeg and m.w == 1280 and m.h == 720 and m.fps == 30) tem_mjpeg_720_30 = true;
        if (m.formato == .yuyv and m.w == 1280 and m.h == 720 and m.fps == 10) tem_yuyv_720_10 = true;
        if (m.h == 1080) tem_1080 = true;
    }
    try t.expect(tem_mjpeg_720_30 and tem_yuyv_720_10 and !tem_1080);
    const escolhido = fmt.escolhe(modos, fmt.alvo(1, 1)).?;
    try t.expectEqual(fmt.Formato.mjpeg, escolhido.formato);
    const m480 = fmt.escolhe(modos, fmt.alvo(0, 1)).?;
    try t.expectEqual(fmt.Modo{ .formato = .yuyv, .w = 640, .h = 480, .fps = 30 }, m480);
    try c.inicia(m480);
    try t.expect(e.streamon);
    try t.expectEqual(@as(u32, 640), e.fmt_pedido.width);
    try t.expectEqual(fmt.cc("YUYV"), e.fmt_pedido.pixelformat);
    try t.expectEqual(@as(u32, 30), e.qps_pedido);
    try t.expectEqual(@as(u32, 640 * 2 + 32), c.bytesperline);
    // O driver deu 3 buffers (pedimos 4): os três mapeados e na fila.
    try t.expectEqual(@as(usize, 3), c.n_mapas);
    try t.expectEqual(@as(u32, 3), e.mapeados);
    // Cada quadro devolve o anterior para a fila antes de pegar o próximo.
    for (0..7) |k| {
        const q = (try c.quadro(10)).?;
        try t.expectEqual(@as(u32, @intCast(k)), q.sequencia);
        try t.expectEqual(@as(u8, @intCast(k)), q.dados[0]);
        try t.expectEqual(@as(usize, 16), q.dados.len);
    }
    c.fecha();
    try t.expect(!e.streamon);
    try t.expectEqual(@as(u32, 0), e.mapeados);
    try t.expectEqual(e.abertos, e.fechados);
    // O nó de metadados não é câmera.
    try t.expectError(error.NaoEhCamera, Camera(Falsa).abre(io, "/dev/video1"));
    try t.expectError(error.NaoAbriu, Camera(Falsa).abre(io, "/dev/video9"));
}
