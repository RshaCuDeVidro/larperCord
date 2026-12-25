//! O trabalho pesado de comprimir um anexo (a janela é ui/comprimir.zig; as contas,
//! core/compressao.zig), um por vez, numa thread só, com andamento e cancelar. A interface
//! nunca espera por ela: `comecar` entrega, `colher` pega o que acabou, `parar` só avisa.
//!
//! Imagem: aberta aqui (stb_image e libwebp), endireitada pela orientação do Exif, reduzida
//! e escrita de novo por nós (JPEG, WebP ou PNG). Como só os pixels passam, nada do que
//! vinha escondido no arquivo (lugar, câmera, miniatura) vai para o novo. GIF animado:
//! quadro a quadro, menor e depois com menos quadros, com o tempo e o fundo vazado. Vídeo:
//! pelo programa ffmpeg (platform/ffmpeg_exe.zig), conferindo o tamanho que saiu e tentando
//! de novo com menos se passar.
//!
//! O original só é lido. O que sai vai para a pasta temporária nossa
//! (platform/temporarios.zig), com o mesmo nome e a extensão nova; uma tentativa que não
//! serviu é apagada na hora.
const std = @import("std");
const c = @import("c");
const cp = @import("../core/compressao.zig");
const lc = @import("../core/legenda_gif.zig");
const ge = @import("../core/gif_escrita.zig");
const ie = @import("../core/imagem_edicao.zig");
const metadados = @import("../core/metadados.zig");
const jpeg_escrita = @import("../core/jpeg_escrita.zig");
const png_escrita = @import("../core/png_escrita.zig");
const media_url = @import("../net/media_url.zig");
const images = @import("images.zig");
const exe = @import("../platform/ffmpeg_exe.zig");
const temporarios = @import("../platform/temporarios.zig");
const platform = @import("../platform/window.zig");

const alloc = std.heap.c_allocator;

/// Maior que isto não abrimos inteiro na memória (imagem e GIF; o vídeo nunca é).
const max_arquivo: u64 = 200 * cp.MiB;
/// Pixels que aceitamos abrir, e a quantos a cópia de trabalho desce.
const max_abrir: u64 = 120_000_000;
const max_guardar: u64 = 40_000_000;
/// O lado maior das prévias.
pub const lado_previa: u32 = 640;

pub const Falha = enum {
    nao_abriu,
    /// Imagem com pixels demais.
    pixels,
    nao_coube,
    /// Vídeo longo demais para o tamanho (`longo_s`: quantos segundos caberiam).
    longo,
    sem_ffmpeg,
    /// Este ffmpeg não tem nenhum codificador H.264 que funcione.
    sem_codificador,
    tempo,
    disco,
    parou,
};

pub const Opcoes = struct {
    alvo: u64 = 0,
    formato: cp.Formato = .automatico,
    /// 0 = a maior que couber.
    qualidade: u8 = 0,
    /// O lado maior da imagem ou do GIF (0 = como está).
    lado: u32 = 0,
    /// O lado menor do vídeo (0 = automático).
    lado_video: u16 = 0,
    fps: u8 = 0,
    ini_ms: u64 = 0,
    fim_ms: u64 = 0,
    som: bool = true,

    pub fn video(o: Opcoes) cp.OpVideo {
        return .{ .alvo = o.alvo, .lado = o.lado_video, .fps = o.fps, .ini_ms = o.ini_ms, .fim_ms = o.fim_ms, .som = o.som };
    }
};

pub const Previa = struct {
    px: []u8,
    w: u32,
    h: u32,

    pub fn soltar(p: Previa) void {
        alloc.free(p.px);
    }
};

/// O que se sabe do arquivo depois de olhar.
pub const Sobre = struct {
    w: u32 = 0,
    h: u32 = 0,
    alfa: bool = false,
    quadros: u32 = 0,
    video: cp.InfoVideo = .{},
};

pub const Pedido = union(enum) {
    /// Abre, mede e faz a prévia do original.
    sondar,
    /// O quadro do vídeo neste momento (ms), para a prévia do corte.
    quadro: u64,
    comprimir: Opcoes,
};

pub const Resultado = struct {
    falha: ?Falha = null,
    longo_s: u32 = 0,
    sobre: Sobre = .{},
    previa: ?Previa = null,
    /// O arquivo novo (c_allocator, na pasta temporária): passa para quem colhe.
    path: ?[:0]u8 = null,
    size: u64 = 0,
    w: u32 = 0,
    h: u32 = 0,
    qualidade: u8 = 0,
    formato: cp.Formato = .automatico,
};

pub const Trabalho = struct {
    id: u32,
    path: [:0]u8,
    /// O nome que o anexo tem.
    nome: []u8,
    tipo: cp.Tipo,
    tamanho: u64,
    sobre: Sobre,
    pedido: Pedido,
    para: std.atomic.Value(bool) = .init(false),
    feito: std.atomic.Value(bool) = .init(false),
    /// 0 a 1000, na passada de agora (0 = a primeira).
    progresso: std.atomic.Value(u32) = .init(0),
    passada: std.atomic.Value(u32) = .init(0),
    res: Resultado = .{},

    fn parou(t: *const Trabalho) bool {
        return t.para.load(.acquire);
    }

    fn andou(t: *Trabalho, feito: u64, total: u64) void {
        t.progresso.store(@intCast(@min(1000, feito *| 1000 / @max(total, 1))), .release);
    }

    /// Solta o trabalho colhido e o que não foi tirado dele.
    pub fn soltar(t: *Trabalho) void {
        if (t.res.previa) |p| p.soltar();
        if (t.res.path) |p| {
            temporarios.apagar(p);
            alloc.free(p);
        }
        alloc.free(t.path);
        alloc.free(t.nome);
        alloc.destroy(t);
    }
};

var atual: ?*Trabalho = null;
var thread: ?*c.SDL_Thread = null;
var wake_type: u32 = 0;

pub fn init(wake: u32) void {
    wake_type = wake;
}

/// O trabalho andando (ou acabado e ainda não colhido).
pub fn andando() ?*Trabalho {
    return atual;
}

pub fn comecar(id: u32, path: []const u8, nome: []const u8, tipo: cp.Tipo, tamanho: u64, sobre: Sobre, pedido: Pedido) bool {
    if (atual != null) return false;
    const t = alloc.create(Trabalho) catch return false;
    const p = alloc.dupeSentinel(u8, path, 0) catch {
        alloc.destroy(t);
        return false;
    };
    const n = alloc.dupe(u8, nome) catch {
        alloc.free(p);
        alloc.destroy(t);
        return false;
    };
    t.* = .{ .id = id, .path = p, .nome = n, .tipo = tipo, .tamanho = tamanho, .sobre = sobre, .pedido = pedido };
    thread = c.SDL_CreateThread(correr, "comprimir", t) orelse {
        t.soltar();
        return false;
    };
    atual = t;
    return true;
}

/// Avisa a thread; ela para no próximo passo e o trabalho ainda é colhido (com `.parou`).
pub fn parar() void {
    if (atual) |t| t.para.store(true, .release);
}

/// O trabalho que acabou, se acabou. Quem pega solta (`Trabalho.soltar`).
pub fn colher() ?*Trabalho {
    const t = atual orelse return null;
    if (!t.feito.load(.acquire)) return null;
    c.SDL_WaitThread(thread, null);
    thread = null;
    atual = null;
    return t;
}

/// Ao fechar o app: para e espera um pouco. Uma imagem enorme no meio de um passo não
/// segura a saída: a thread fica para trás e acaba com o processo.
pub fn shutdown() void {
    if (atual) |t| {
        t.para.store(true, .release);
        const prazo = c.SDL_GetTicks() + 1500;
        while (!t.feito.load(.acquire) and c.SDL_GetTicks() < prazo) c.SDL_Delay(4);
        if (colher()) |x| x.soltar() else {
            c.SDL_DetachThread(thread);
            thread = null;
            atual = null;
            return;
        }
    }
    esquecer();
}

fn correr(ud: ?*anyopaque) callconv(.c) c_int {
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    const t: *Trabalho = @ptrCast(@alignCast(ud.?));
    const r = &t.res;
    r.* = switch (t.pedido) {
        .sondar => sondar(t),
        .quadro => |ms| .{ .sobre = t.sobre, .previa = quadroDoVideo(t, t.sobre.video, ms) },
        .comprimir => |op| switch (t.tipo) {
            .gif => comprimirGif(t, op),
            .video => comprimirVideo(t, op),
            else => comprimirImagem(t, op),
        },
    };
    if (t.parou()) r.falha = .parou;
    if (r.falha != null) if (r.path) |p| {
        temporarios.apagar(p);
        alloc.free(p);
        r.path = null;
    };
    t.feito.store(true, .release);
    platform.Window.wake(wake_type, .media);
    return 0;
}

// --- O original na memória ------------------------------------------------------------------

/// A imagem aberta (ou os bytes do GIF) do último arquivo, para mexer nas opções sem abrir
/// de novo. Só a thread mexe enquanto há trabalho; a interface, só sem nenhum.
var fonte: ?struct { chave: u64, px: []u8, w: u32, h: u32, alfa: bool } = null;
var bytes_gif: ?struct { chave: u64, dados: []const u8 } = null;

/// Solta a imagem guardada, se não há trabalho andando.
pub fn esquecer() void {
    if (atual != null) return;
    esquecerFonte();
}

fn esquecerFonte() void {
    if (fonte) |f| alloc.free(f.px);
    fonte = null;
    if (bytes_gif) |b| c.SDL_free(@constCast(b.dados.ptr));
    bytes_gif = null;
}

fn chaveDe(t: *const Trabalho) u64 {
    return std.hash.Wyhash.hash(t.tamanho, t.path);
}

/// O arquivo inteiro (SDL_free), conferindo o tamanho antes.
fn ler(t: *const Trabalho) ?[]const u8 {
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(t.path.ptr, &info) or info.type != c.SDL_PATHTYPE_FILE or info.size > max_arquivo) return null;
    var n: usize = 0;
    const p = c.SDL_LoadFile(t.path.ptr, &n) orelse return null;
    if (n < 12 or n > max_arquivo) {
        c.SDL_free(p);
        return null;
    }
    return @as([*]const u8, @ptrCast(p))[0..n];
}

fn abrirImagem(t: *Trabalho) ?Falha {
    const chave = chaveDe(t);
    if (fonte) |f| if (f.chave == chave) return null;
    esquecerFonte();
    if (t.tamanho > max_arquivo) return .pixels;
    const dados = ler(t) orelse return .nao_abriu;
    defer c.SDL_free(@constCast(dados.ptr));
    if (t.parou()) return .parou;
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const webp = std.mem.eql(u8, dados[0..4], "RIFF");
    // As dimensões antes de abrir: um arquivo pequeno pode dizer que tem bilhões de pixels.
    if (webp) {
        if (c.WebPGetInfo(dados.ptr, dados.len, &w, &h) == 0) return .nao_abriu;
    } else if (c.stbi_info_from_memory(dados.ptr, @intCast(dados.len), &w, &h, &comp) == 0) return .nao_abriu;
    if (w <= 0 or h <= 0) return .nao_abriu;
    if (@as(u64, @intCast(w)) * @as(u64, @intCast(h)) > max_abrir) return .pixels;
    const cru: [*]u8 = (if (webp)
        c.WebPDecodeRGBA(dados.ptr, dados.len, &w, &h)
    else
        c.stbi_load_from_memory(dados.ptr, @intCast(dados.len), &w, &h, &comp, 4)) orelse return .nao_abriu;
    defer if (webp) c.WebPFree(cru) else c.stbi_image_free(cru);
    if (w <= 0 or h <= 0) return .nao_abriu;
    const sw: u32 = @intCast(w);
    const sh: u32 = @intCast(h);
    const src = cru[0 .. @as(usize, sw) * sh * 4];
    if (t.parou()) return .parou;
    // Uma foto de 100 megapixels desce antes para o que dá para trabalhar.
    var dims = [2]u32{ sw, sh };
    if (@as(u64, sw) * sh > max_guardar) {
        const k = @sqrt(@as(f64, @floatFromInt(max_guardar)) / @as(f64, @floatFromInt(@as(u64, sw) * sh)));
        dims = cp.caberNoLado(sw, sh, @intFromFloat(@as(f64, @floatFromInt(@max(sw, sh))) * k));
    }
    const o = metadados.orientacao(dados);
    const n = @as(usize, dims[0]) * dims[1] * 4;
    var px = alloc.alloc(u8, n) catch return .pixels;
    cp.reduzir(alloc, src, sw, sh, px, dims[0], dims[1]) catch {
        alloc.free(px);
        return .pixels;
    };
    if (o != 1) {
        const de_pe = alloc.alloc(u8, n) catch {
            alloc.free(px);
            return .pixels;
        };
        ie.orientar(px, dims[0], dims[1], o, de_pe);
        alloc.free(px);
        px = de_pe;
        dims = ie.tamanhoOrientado(dims[0], dims[1], o);
    }
    fonte = .{ .chave = chave, .px = px, .w = dims[0], .h = dims[1], .alfa = cp.temAlfa(px) };
    return null;
}

fn abrirGif(t: *Trabalho) ?Falha {
    const chave = chaveDe(t);
    if (bytes_gif) |b| if (b.chave == chave) return null;
    esquecerFonte();
    if (t.tamanho > max_arquivo) return .pixels;
    const dados = ler(t) orelse return .nao_abriu;
    if (!media_url.gifSizeAllowed(dados)) {
        c.SDL_free(@constCast(dados.ptr));
        return .pixels;
    }
    bytes_gif = .{ .chave = chave, .dados = dados };
    return null;
}

fn previaDe(px: []const u8, w: u32, h: u32) ?Previa {
    const d = cp.caberNoLado(w, h, lado_previa);
    const out = alloc.alloc(u8, @as(usize, d[0]) * d[1] * 4) catch return null;
    cp.reduzir(alloc, px, w, h, out, d[0], d[1]) catch {
        alloc.free(out);
        return null;
    };
    return .{ .px = out, .w = d[0], .h = d[1] };
}

// --- Sondar ---------------------------------------------------------------------------------

fn sondar(t: *Trabalho) Resultado {
    switch (t.tipo) {
        .gif => {
            if (abrirGif(t)) |f| return .{ .falha = f };
            const dados = bytes_gif.?.dados;
            const it = c.larper_gif_open(dados.ptr, @intCast(dados.len)) orelse return .{ .falha = .nao_abriu };
            defer c.larper_gif_close(it);
            var r: Resultado = .{};
            var w: c_int = 0;
            var h: c_int = 0;
            var ms: c_int = 0;
            while (c.larper_gif_next(it, &w, &h, &ms)) |p| {
                if (t.parou() or w <= 0 or h <= 0) break;
                const px = p[0 .. @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4];
                if (r.sobre.quadros == 0) {
                    r.sobre.w = @intCast(w);
                    r.sobre.h = @intCast(h);
                    r.previa = previaDe(px, r.sobre.w, r.sobre.h);
                }
                if (!r.sobre.alfa) r.sobre.alfa = cp.temAlfa(px);
                r.sobre.quadros += 1;
            }
            if (r.sobre.quadros == 0) r.falha = .nao_abriu;
            return r;
        },
        .video => {
            var eb: [640]u8 = undefined;
            const prog = exe.achar(&eb) orelse return .{ .falha = .sem_ffmpeg };
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            var texto: Texto = .{};
            defer texto.l.deinit(alloc);
            const args = cp.argsInfo(arena.allocator(), prog, t.path) catch return .{ .falha = .nao_abriu };
            switch (exe.rodar(args, .{ .com_erros = true }, &t.para, &texto, Texto.comer)) {
                .nao_abriu => return .{ .falha = .sem_ffmpeg },
                .tempo => return .{ .falha = .tempo },
                else => {},
            }
            var info = cp.lerInfo(texto.l.items);
            if (info.w == 0) return .{ .falha = .nao_abriu };
            if (info.dur_ms == 0) {
                // Gravações de tela e do navegador não dizem quanto duram.
                var a: cp.Andamento = .{};
                const ad = cp.argsDuracao(arena.allocator(), prog, t.path) catch return .{ .falha = .nao_abriu };
                _ = exe.rodar(ad, .{ .total_ms = 5 * 60_000 }, &t.para, &a, comerAndamento);
                info.dur_ms = a.ms;
                if (info.dur_ms == 0) return .{ .falha = .nao_abriu };
            }
            return .{ .sobre = .{ .w = info.w, .h = info.h, .video = info }, .previa = quadroDoVideo(t, info, 0) };
        },
        else => {
            if (abrirImagem(t)) |f| return .{ .falha = f };
            const f = fonte.?;
            return .{ .sobre = .{ .w = f.w, .h = f.h, .alfa = f.alfa }, .previa = previaDe(f.px, f.w, f.h) };
        },
    }
}

/// O texto que o ffmpeg escreve, até um teto.
const Texto = struct {
    l: std.ArrayList(u8) = .empty,

    fn comer(s: *Texto, dados: []const u8) bool {
        if (s.l.items.len + dados.len > 512 * 1024) return false;
        s.l.appendSlice(alloc, dados) catch return false;
        return true;
    }
};

fn comerAndamento(a: *cp.Andamento, dados: []const u8) bool {
    a.comer(dados);
    return true;
}

fn quadroDoVideo(t: *Trabalho, info: cp.InfoVideo, ms: u64) ?Previa {
    if (info.w == 0 or info.h == 0) return null;
    var eb: [640]u8 = undefined;
    const prog = exe.achar(&eb) orelse return null;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const d = cp.caberNoLado(info.w, info.h, lado_previa);
    const args = cp.argsQuadro(arena.allocator(), prog, t.path, ms, d[0], d[1]) catch return null;
    const Junta = struct {
        px: []u8,
        n: usize = 0,
        fn f(j: *@This(), dados: []const u8) bool {
            const k = @min(dados.len, j.px.len - j.n);
            @memcpy(j.px[j.n..][0..k], dados[0..k]);
            j.n += k;
            return true;
        }
    };
    var j: Junta = .{ .px = alloc.alloc(u8, @as(usize, d[0]) * d[1] * 4) catch return null };
    _ = exe.rodar(args, .{}, &t.para, &j, Junta.f);
    if (j.n < j.px.len) {
        alloc.free(j.px);
        return null;
    }
    return .{ .px = j.px, .w = d[0], .h = d[1] };
}

// --- Gravar ---------------------------------------------------------------------------------

fn gravar(t: *Trabalho, dados: []const u8, ext: []const u8, r: *Resultado) void {
    const path = caminhoNovo(t, ext) orelse {
        r.falha = .disco;
        return;
    };
    if (!c.SDL_SaveFile(path.ptr, dados.ptr, dados.len)) {
        temporarios.apagar(path);
        alloc.free(path);
        r.falha = .disco;
        return;
    }
    r.path = path;
    r.size = dados.len;
}

fn caminhoNovo(t: *const Trabalho, ext: []const u8) ?[:0]u8 {
    var nb: [256]u8 = undefined;
    var pb: [1100]u8 = undefined;
    const p = temporarios.novo(&pb, cp.nomeCom(&nb, t.nome, ext)) orelse return null;
    return alloc.dupeSentinel(u8, p, 0) catch {
        temporarios.apagar(p);
        return null;
    };
}

// --- Imagem ---------------------------------------------------------------------------------

const Codifica = struct {
    t: *Trabalho,
    px: []const u8,
    w: u32,
    h: u32,
    formato: cp.Formato,
    alvo: u64,
    /// O maior que coube até agora, e o tamanho do último que não coube.
    bom: ?[]u8 = null,
    q: u8 = 0,
    passou: u64 = 0,
    passos: u32 = 0,

    fn tentar(k: *Codifica, q: u8) ?bool {
        if (k.t.parou()) return null;
        const dados = (switch (k.formato) {
            .png => png_escrita.codificar(alloc, k.px, k.w, k.h, @as(usize, k.w) * 4) catch null,
            .webp => codificarWebp(k.t, k.px, k.w, k.h, q) catch {
                // Detalhe demais para o formato neste tamanho: só com menos pixels.
                if (k.passou == 0) k.passou = k.alvo + k.alvo / 4;
                return false;
            },
            else => jpeg_escrita.codificar(alloc, k.px, k.w, k.h, @as(usize, k.w) * 4, q) catch null,
        }) orelse return null;
        k.passos += 1;
        k.t.andou(@min(200 + @as(u64, k.passos) * 110, 950), 1000);
        if (dados.len > k.alvo) {
            k.passou = dados.len;
            alloc.free(dados);
            return false;
        }
        if (k.bom) |b| alloc.free(b);
        k.bom = dados;
        k.q = q;
        return true;
    }
};

/// null: parou ou deu errado. `error.Detalhe`: o WebP guarda o começo de cada bloco num
/// pedaço de até 512 KB, e uma foto enorme e cheia de detalhe passa dele mesmo no aperto.
fn codificarWebp(t: *Trabalho, px: []const u8, w: u32, h: u32, q: u8) error{Detalhe}!?[]u8 {
    var estourou = false;
    if (webpCom(t, px, w, h, q, 0, &estourou)) |b| return b;
    if (!estourou or t.parou()) return null;
    if (webpCom(t, px, w, h, q, 100, &estourou)) |b| return b;
    if (t.parou()) return null;
    return if (estourou) error.Detalhe else null;
}

fn webpCom(t: *Trabalho, px: []const u8, w: u32, h: u32, q: u8, aperto: c_int, estourou: *bool) ?[]u8 {
    estourou.* = false;
    var cfg: c.WebPConfig = undefined;
    if (c.WebPConfigInit(&cfg) == 0) return null;
    cfg.quality = @floatFromInt(q);
    // Quanto maior a imagem, menos ele procura (uma foto grande levaria um minuto).
    const n = @as(u64, w) * h;
    cfg.method = if (n > 12_000_000) 1 else if (n > 3_000_000) 2 else 4;
    cfg.partition_limit = aperto;
    cfg.thread_level = 1;
    if (c.WebPValidateConfig(&cfg) == 0) return null;
    var pic: c.WebPPicture = undefined;
    if (c.WebPPictureInit(&pic) == 0) return null;
    defer c.WebPPictureFree(&pic);
    pic.width = @intCast(w);
    pic.height = @intCast(h);
    if (c.WebPPictureImportRGBA(&pic, px.ptr, @intCast(w * 4)) == 0) return null;
    var mem: c.WebPMemoryWriter = undefined;
    c.WebPMemoryWriterInit(&mem);
    defer c.WebPMemoryWriterClear(&mem);
    pic.writer = c.WebPMemoryWrite;
    pic.custom_ptr = &mem;
    const Anda = struct {
        fn f(_: c_int, p: [*c]const c.WebPPicture) callconv(.c) c_int {
            const x: *const Trabalho = @ptrCast(@alignCast(p.*.user_data.?));
            return @intFromBool(!x.parou());
        }
    };
    pic.progress_hook = Anda.f;
    pic.user_data = t;
    if (c.WebPEncode(&cfg, &pic) == 0) {
        estourou.* = pic.error_code == c.VP8_ENC_ERROR_PARTITION0_OVERFLOW;
        if (!t.parou() and !estourou.*) std.log.warn("comprimir: o WebP não saiu (erro {d})", .{pic.error_code});
        return null;
    }
    if (mem.size == 0) return null;
    return alloc.dupe(u8, mem.mem[0..mem.size]) catch null;
}

fn comprimirImagem(t: *Trabalho, op: Opcoes) Resultado {
    if (abrirImagem(t)) |f| return .{ .falha = f };
    t.andou(200, 1000);
    const f = fonte.?;
    const formato = op.formato.resolver(f.alfa);
    var r: Resultado = .{ .sobre = .{ .w = f.w, .h = f.h, .alfa = f.alfa }, .formato = formato };
    var lado = @max(f.w, f.h);
    if (op.lado > 0) lado = @min(lado, op.lado);
    if (formato == .webp) lado = @min(lado, cp.lado_webp);
    if (formato == .jpeg) lado = @min(lado, 65535);
    var volta: u32 = 0;
    while (volta < 12) : (volta += 1) {
        const dims = cp.caberNoLado(f.w, f.h, lado);
        // O JPEG não guarda transparência: por cima do branco, numa cópia.
        const branco = formato == .jpeg and f.alfa;
        var copia: ?[]u8 = null;
        defer if (copia) |x| alloc.free(x);
        if (branco or dims[0] != f.w or dims[1] != f.h) {
            const x = alloc.alloc(u8, @as(usize, dims[0]) * dims[1] * 4) catch return .{ .falha = .pixels };
            copia = x;
            cp.reduzir(alloc, f.px, f.w, f.h, x, dims[0], dims[1]) catch return .{ .falha = .pixels };
            if (branco) cp.sobreBranco(x);
        }
        const px: []const u8 = copia orelse f.px;
        var k: Codifica = .{ .t = t, .px = px, .w = dims[0], .h = dims[1], .formato = formato, .alvo = op.alvo };
        defer if (k.bom) |b| alloc.free(b);
        if (formato == .png) {
            _ = k.tentar(100);
        } else if (op.qualidade > 0) {
            _ = k.tentar(op.qualidade);
        } else {
            _ = cp.procurarQualidade(&k, Codifica.tentar, cp.qualidade_piso, cp.qualidade_teto);
        }
        if (t.parou()) return .{ .falha = .parou };
        if (k.bom) |dados| {
            r.w = dims[0];
            r.h = dims[1];
            r.qualidade = if (formato == .png) 0 else k.q;
            // A prévia sai do arquivo aberto de volta: é o que os outros vão ver.
            r.previa = previaDoArquivo(dados, formato, px, dims) orelse return .{ .falha = .nao_abriu };
            gravar(t, dados, formato.ext(), &r);
            return r;
        }
        if (k.passou == 0) return .{ .falha = .pixels };
        lado = cp.proximoLado(@max(dims[0], dims[1]), k.passou, op.alvo) orelse break;
    }
    return .{ .falha = .nao_coube, .sobre = r.sobre };
}

fn previaDoArquivo(dados: []const u8, formato: cp.Formato, px: []const u8, dims: [2]u32) ?Previa {
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    switch (formato) {
        // Sem perda: os pixels são os mesmos.
        .png => return previaDe(px, dims[0], dims[1]),
        .webp => {
            const p = c.WebPDecodeRGBA(dados.ptr, dados.len, &w, &h) orelse return null;
            defer c.WebPFree(p);
            if (w != dims[0] or h != dims[1]) return null;
            return previaDe(p[0..px.len], dims[0], dims[1]);
        },
        else => {
            const p = c.stbi_load_from_memory(dados.ptr, @intCast(dados.len), &w, &h, &comp, 4) orelse return null;
            defer c.stbi_image_free(p);
            if (w != dims[0] or h != dims[1]) return null;
            return previaDe(p[0..px.len], dims[0], dims[1]);
        },
    }
}

// --- GIF ------------------------------------------------------------------------------------

const FazGif = struct {
    t: *Trabalho,
    op: Opcoes,
    base: [2]u32,
    r: Resultado,

    fn passar(g: *FazGif, plano: lc.Plano, n: u32) lc.Passo {
        const t = g.t;
        t.passada.store(n, .release);
        t.progresso.store(0, .release);
        const d = lc.escalar(g.base, plano.escala);
        if (d[0] > 65535 or d[1] > 65535) return .falhou;
        const dados = bytes_gif.?.dados;
        const it = c.larper_gif_open(dados.ptr, @intCast(dados.len)) orelse return .falhou;
        defer c.larper_gif_close(it);
        var esc = ge.Escritor.init(alloc, @intCast(d[0]), @intCast(d[1]), .{ .tolerancia = 3, .transparente = t.sobre.alfa }) catch return .falhou;
        defer esc.deinit();
        const tam = @as(usize, d[0]) * d[1] * 4;
        const pend = alloc.alloc(u8, tam) catch return .falhou;
        defer alloc.free(pend);
        const total = @max(t.sobre.quadros, 1);
        var saltos: lc.Saltos = .{ .passo = plano.passo };
        var vistos: u32 = 0;
        var pend_ms: u32 = 0;
        var tem = false;
        var primeiro: ?Previa = null;
        defer if (primeiro) |p| p.soltar();
        var w: c_int = 0;
        var h: c_int = 0;
        var ms: c_int = 0;
        while (c.larper_gif_next(it, &w, &h, &ms)) |p| {
            if (t.parou() or w <= 0 or h <= 0) return .falhou;
            vistos += 1;
            t.andou(vistos, total);
            const dur = images.gifDelay(ms);
            if (saltos.entra()) {
                if (tem) esc.quadro(pend, pend_ms, .nenhuma) catch return .falhou;
                // Já passou: o resto só gastaria tempo.
                if (esc.tamanho() > g.op.alvo) return .{ .bytes = lc.estimar(esc.tamanho(), vistos, @max(total, vistos)) };
                const sw: u32 = @intCast(w);
                const sh: u32 = @intCast(h);
                cp.reduzir(alloc, p[0 .. @as(usize, sw) * sh * 4], sw, sh, pend, d[0], d[1]) catch return .falhou;
                if (!tem) primeiro = previaDe(pend, d[0], d[1]);
                tem = true;
                pend_ms = dur;
            } else pend_ms +|= dur;
        }
        if (!tem) return .falhou;
        esc.quadro(pend, pend_ms, .nenhuma) catch return .falhou;
        const gif = esc.fim() catch return .falhou;
        defer alloc.free(gif);
        if (gif.len > g.op.alvo) return .{ .bytes = gif.len };
        g.r.w = d[0];
        g.r.h = d[1];
        g.r.previa = primeiro;
        primeiro = null;
        gravar(t, gif, "gif", &g.r);
        return if (g.r.falha == null) .pronto else .falhou;
    }
};

fn comprimirGif(t: *Trabalho, op: Opcoes) Resultado {
    if (abrirGif(t)) |f| return .{ .falha = f };
    var g: FazGif = .{ .t = t, .op = op, .base = cp.caberNoLado(t.sobre.w, t.sobre.h, op.lado), .r = .{ .sobre = t.sobre } };
    switch (lc.reduzirAteCaber(&g, FazGif.passar, op.alvo, @max(g.base[0], g.base[1]))) {
        .pronto => {},
        .falhou => if (g.r.falha == null) {
            g.r.falha = .nao_abriu;
        },
        .grande => g.r.falha = .nao_coube,
    }
    return g.r;
}

// --- Vídeo ----------------------------------------------------------------------------------

const Conversao = struct {
    t: *Trabalho,
    a: cp.Andamento = .{},
    dur_ms: u64,

    fn comer(k: *Conversao, dados: []const u8) bool {
        k.a.comer(dados);
        k.t.andou(k.a.ms, k.dur_ms);
        return true;
    }
};

fn comprimirVideo(t: *Trabalho, op: Opcoes) Resultado {
    var eb: [640]u8 = undefined;
    const prog = exe.achar(&eb) orelse return .{ .falha = .sem_ffmpeg };
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();
    var texto: Texto = .{};
    defer texto.l.deinit(alloc);
    const ae = cp.argsCodificadores(ar, prog) catch return .{ .falha = .nao_abriu };
    if (exe.rodar(ae, .{}, &t.para, &texto, Texto.comer) == .nao_abriu) return .{ .falha = .sem_ffmpeg };
    const tem = cp.lerCodificadores(texto.l.items);
    // Metade dos núcleos: o app e o resto do computador continuam respondendo.
    const threads: u32 = @intCast(std.math.clamp(@divTrunc(c.SDL_GetNumLogicalCPUCores(), 2), 1, 8));
    const info = t.sobre.video;
    var r: Resultado = .{ .sobre = t.sobre };
    var falha: Falha = .sem_codificador;
    var n: u32 = 0;
    for (std.enums.values(cp.Codificador)) |cod| {
        if (!tem.contains(cod)) continue;
        var fator: f64 = 1;
        var tent: u32 = 0;
        while (tent < 5) : (tent += 1) {
            if (t.parou()) return .{ .falha = .parou };
            const p = switch (cp.planejar(info, t.tamanho, op.video(), fator)) {
                .ok => |p| p,
                .longo => |seg| return .{ .falha = .longo, .longo_s = seg, .sobre = t.sobre },
                .nada => return .{ .falha = .nao_abriu },
            };
            t.passada.store(n, .release);
            t.progresso.store(0, .release);
            n += 1;
            const saida = caminhoNovo(t, "mp4") orelse return .{ .falha = .disco };
            var guardar = false;
            defer if (!guardar) {
                temporarios.apagar(saida);
                alloc.free(saida);
            };
            const args = cp.argsVideo(ar, prog, t.path, saida, p, cod, threads, op.alvo + 256 * 1024) catch return .{ .falha = .nao_abriu };
            var k: Conversao = .{ .t = t, .dur_ms = p.dur_ms };
            // O tempo todo: 20 vezes a duração, entre 10 minutos e 6 horas.
            const total = std.math.clamp(p.dur_ms * 20, 10 * 60_000, 6 * 3600 * 1000);
            switch (exe.rodar(args, .{ .calado_ms = 2 * 60_000, .total_ms = total }, &t.para, &k, Conversao.comer)) {
                .saiu => |codigo| if (codigo != 0) break,
                .parado => return .{ .falha = .parou },
                .tempo => {
                    falha = .tempo;
                    break;
                },
                .nao_abriu => return .{ .falha = .sem_ffmpeg },
            }
            const bytes = @import("../platform/sys.zig").fileSize(saida.ptr) orelse 0;
            if (bytes == 0) break;
            if (bytes > op.alvo) {
                falha = .nao_coube;
                fator = cp.proximoFator(fator, bytes, op.alvo);
                continue;
            }
            // Abre de volta: um arquivo que não abre não vai para a bandeja.
            texto.l.clearRetainingCapacity();
            const av = cp.argsInfo(ar, prog, saida) catch return .{ .falha = .nao_abriu };
            _ = exe.rodar(av, .{ .com_erros = true }, &t.para, &texto, Texto.comer);
            const novo = cp.lerInfo(texto.l.items);
            if (novo.w == 0 or novo.dur_ms == 0) break;
            guardar = true;
            r.path = saida;
            r.size = bytes;
            r.w = novo.w;
            r.h = novo.h;
            return r;
        }
        // Coube em nenhuma tentativa, ou demorou demais: outro codificador não muda isso.
        if (falha != .sem_codificador) break;
    }
    r.falha = falha;
    return r;
}
