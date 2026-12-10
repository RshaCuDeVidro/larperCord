//! Texto dentro das imagens (OCR), a parte que não depende do Tesseract nem de janela
//! (testada em `zig build test`): a fila de trabalho e o orçamento de CPU, o que fica
//! guardado das imagens que a conversa já baixou, a imagem em tons de cinza que vai
//! para o Tesseract, a limpeza do texto que volta e a escolha dos idiomas.
//!
//! Três tipos de trabalho, todos um de cada vez:
//!   - `auto`: imagens que o app já baixou para mostrar na conversa. Só com o app
//!     parado (ninguém mexendo na janela há `Budget.idle_after_ms`), fora de call e
//!     dentro do orçamento: depois de T ms lendo uma imagem, descansa `rest_factor`×T
//!     (no máximo uns 20% de um núcleo) e no máximo `per_minute` imagens por minuto.
//!   - `index`: "Indexar as imagens deste canal", pedido pela pessoa. Baixa de novo
//!     (é o único que baixa), sem esperar o app parar, mas pausa na call e segue o
//!     orçamento.
//!   - `copy`: "Copiar texto da imagem" no visualizador. Na frente da fila e na hora.
//!     Com `regiao`, só um pedaço da imagem é lido ("Ler um pedaço", o retângulo que a
//!     pessoa arrastou por cima dela).
//!
//! Quem roda: net/ocr_imagens.zig (a thread e o Tesseract) e app_ocr.zig (a interface,
//! o índice da busca).
const std = @import("std");

// --- Endereços --------------------------------------------------------------------------

/// A chave de uma imagem: o endereço sem a parte depois do "?" (o CDN do Discord troca a
/// assinatura `ex/is/hm` e o tamanho pedido, a imagem é a mesma).
pub fn keyOf(url: []const u8) u64 {
    const end = std.mem.indexOfScalar(u8, url, '?') orelse url.len;
    return std.hash.Wyhash.hash(0x0c5, url[0..end]);
}

/// Um anexo de mensagem no CDN do Discord (os outros endereços, como foto de perfil,
/// emoji e imagem de link, não entram).
pub fn isAttachmentUrl(url: []const u8) bool {
    if (!std.mem.startsWith(u8, url, "https://")) return false;
    const end = std.mem.indexOfScalar(u8, url, '?') orelse url.len;
    const path = url[0..end];
    return std.mem.indexOf(u8, path, "/attachments/") != null or std.mem.indexOf(u8, path, "/ephemeral-attachments/") != null;
}

// --- Orçamento ----------------------------------------------------------------------------

pub const Kind = enum(u8) { copy, index, auto };

pub const Budget = struct {
    /// Não começa outra antes disto (o descanso depois da última).
    next_ok_ms: i64 = 0,
    minute_start_ms: i64 = 0,
    minute_count: u8 = 0,

    /// O app parado: ninguém mexeu na janela há esse tempo.
    pub const idle_after_ms: i64 = 20_000;
    /// Depois de T ms lendo uma imagem, descansa isso vezes T.
    pub const rest_factor: i64 = 4;
    pub const min_rest_ms: i64 = 1_000;
    pub const per_minute: u8 = 6;
    /// Numa call, olha de novo a cada tanto.
    pub const call_retry_ms: i64 = 5_000;

    pub const Why = enum { go, in_call, in_use, resting, minute_full };

    /// Pode começar um trabalho deste tipo agora?
    pub fn check(b: *const Budget, now: i64, last_input_ms: i64, in_call: bool, kind: Kind) Why {
        if (kind == .copy) return .go;
        if (in_call) return .in_call;
        if (kind == .auto and now - last_input_ms < idle_after_ms) return .in_use;
        if (now < b.next_ok_ms) return .resting;
        if (now - b.minute_start_ms < 60_000 and b.minute_count >= per_minute) return .minute_full;
        return .go;
    }

    /// Quando vale perguntar de novo (a thread dorme até lá).
    pub fn wakeAt(b: *const Budget, now: i64, last_input_ms: i64, in_call: bool, kind: Kind) i64 {
        return switch (b.check(now, last_input_ms, in_call, kind)) {
            .go => now,
            .in_call => now + call_retry_ms,
            .in_use => @max(last_input_ms + idle_after_ms, b.next_ok_ms),
            .resting => b.next_ok_ms,
            .minute_full => b.minute_start_ms + 60_000,
        };
    }

    /// Uma imagem lida em `ms` (o pedido da pessoa para copiar não conta).
    pub fn spent(b: *Budget, now: i64, ms: i64, kind: Kind) void {
        if (kind == .copy) return;
        b.next_ok_ms = now + @max(ms * rest_factor, min_rest_ms);
        if (now - b.minute_start_ms >= 60_000) {
            b.minute_start_ms = now;
            b.minute_count = 0;
        }
        b.minute_count +|= 1;
    }
};

// --- A fila -------------------------------------------------------------------------------

pub const name_max = 64;

pub const Job = struct {
    kind: Kind,
    msg: u64 = 0,
    chan: u64 = 0,
    /// O anexo na mensagem.
    idx: u8 = 0,
    name_buf: [name_max]u8 = undefined,
    name_len: u8 = 0,
    /// Baixar daqui (`index`, `copy`): da fila, solto com o gpa dela.
    url: []u8 = &.{},
    /// A imagem já baixada (`auto`): idem.
    bytes: []u8 = &.{},
    /// Só este pedaço da imagem (em frações dela), e o número do pedido do visualizador
    /// que espera a resposta (0 = não é um pedaço).
    regiao: ?Regiao = null,
    pedido: u32 = 0,

    pub fn name(j: *const Job) []const u8 {
        return j.name_buf[0..j.name_len];
    }

    pub fn setName(j: *Job, v: []const u8) void {
        var n = @min(v.len, name_max);
        while (n > 0 and n < v.len and (v[n] & 0xC0) == 0x80) n -= 1;
        @memcpy(j.name_buf[0..n], v[0..n]);
        j.name_len = @intCast(n);
    }

    pub fn deinit(j: *Job, gpa: std.mem.Allocator) void {
        if (j.url.len > 0) gpa.free(j.url);
        if (j.bytes.len > 0) gpa.free(j.bytes);
        j.url = &.{};
        j.bytes = &.{};
    }
};

pub const Fila = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList(Job) = .empty,
    budget: Budget = .{},

    pub const max_jobs = 256;
    /// Das automáticas, poucas esperando (cada uma guarda a imagem inteira).
    pub const max_auto = 24;
    pub const max_auto_bytes: usize = 24 << 20;

    pub fn init(gpa: std.mem.Allocator) Fila {
        return .{ .gpa = gpa };
    }

    pub fn deinit(f: *Fila) void {
        f.clear();
        f.items.deinit(f.gpa);
    }

    pub fn clear(f: *Fila) void {
        for (f.items.items) |*j| j.deinit(f.gpa);
        f.items.clearRetainingCapacity();
    }

    pub fn count(f: *const Fila) usize {
        return f.items.items.len;
    }

    pub fn countKind(f: *const Fila, kind: Kind) usize {
        var n: usize = 0;
        for (f.items.items) |*j| n += @intFromBool(j.kind == kind);
        return n;
    }

    fn autoBytes(f: *const Fila) usize {
        var n: usize = 0;
        for (f.items.items) |*j| if (j.kind == .auto) {
            n += j.bytes.len;
        };
        return n;
    }

    /// A mesma imagem da mesma mensagem já está esperando (fora o copiar).
    pub fn has(f: *const Fila, msg: u64, idx: u8) bool {
        for (f.items.items) |*j| if (j.kind != .copy and j.msg == msg and j.idx == idx) return true;
        return false;
    }

    /// Entra na fila (a fila fica com o que o job tem). false: recusado (lotado ou
    /// repetido) e já solto. O copiar vai para a frente; um pedido da pessoa para
    /// indexar passa na frente das automáticas e toma o lugar da mesma imagem.
    pub fn push(f: *Fila, job_in: Job) bool {
        var job = job_in;
        if (job.kind == .copy) {
            f.items.insert(f.gpa, 0, job) catch {
                job.deinit(f.gpa);
                return false;
            };
            return true;
        }
        for (f.items.items, 0..) |*j, i| if (j.kind != .copy and j.msg == job.msg and j.idx == job.idx) {
            if (job.kind == .index and j.kind == .auto) {
                j.deinit(f.gpa);
                _ = f.items.orderedRemove(i);
                break;
            }
            job.deinit(f.gpa);
            return false;
        };
        if (f.items.items.len >= max_jobs) {
            job.deinit(f.gpa);
            return false;
        }
        if (job.kind == .auto and (f.countKind(.auto) >= max_auto or f.autoBytes() + job.bytes.len > max_auto_bytes)) {
            job.deinit(f.gpa);
            return false;
        }
        // Os pedidos da pessoa antes das automáticas, cada grupo na ordem em que chegou.
        var at = f.items.items.len;
        if (job.kind == .index) {
            for (f.items.items, 0..) |*j, i| if (j.kind == .auto) {
                at = i;
                break;
            };
        }
        f.items.insert(f.gpa, at, job) catch {
            job.deinit(f.gpa);
            return false;
        };
        return true;
    }

    /// O próximo que pode começar agora, tirado da fila (quem pega solta com `deinit`).
    pub fn next(f: *Fila, now: i64, last_input_ms: i64, in_call: bool) ?Job {
        for (f.items.items, 0..) |*j, i| {
            if (f.budget.check(now, last_input_ms, in_call, j.kind) == .go) return f.items.orderedRemove(i);
        }
        return null;
    }

    /// Quando algum da fila vai poder começar (maxInt: fila vazia).
    pub fn wakeAt(f: *const Fila, now: i64, last_input_ms: i64, in_call: bool) i64 {
        var at: i64 = std.math.maxInt(i64);
        for (f.items.items) |*j| at = @min(at, f.budget.wakeAt(now, last_input_ms, in_call, j.kind));
        return at;
    }

    /// Tira todos de um tipo (a opção desligou: as automáticas saem).
    pub fn dropKind(f: *Fila, kind: Kind) void {
        var i: usize = 0;
        while (i < f.items.items.len) {
            if (f.items.items[i].kind == kind) {
                f.items.items[i].deinit(f.gpa);
                _ = f.items.orderedRemove(i);
            } else i += 1;
        }
    }
};

// --- O que a conversa baixou ----------------------------------------------------------------

/// As imagens de anexo que as threads de mídia acabaram de baixar, esperando a interface
/// descobrir de que mensagem são. Poucas e pequenas: passou, a mais velha sai.
pub const Stash = struct {
    gpa: std.mem.Allocator,
    items: [max_items]?Item = @splat(null),
    total: usize = 0,
    seq: u32 = 0,

    pub const max_items = 16;
    pub const max_total: usize = 16 << 20;
    pub const max_one: usize = 4 << 20;

    pub const Item = struct { key: u64, bytes: []u8, seq: u32 = 0 };

    pub fn init(gpa: std.mem.Allocator) Stash {
        return .{ .gpa = gpa };
    }

    pub fn deinit(s: *Stash) void {
        s.clear();
    }

    pub fn clear(s: *Stash) void {
        for (&s.items) |*it| if (it.*) |x| {
            s.gpa.free(x.bytes);
            it.* = null;
        };
        s.total = 0;
    }

    pub fn count(s: *const Stash) usize {
        var n: usize = 0;
        for (s.items) |it| n += @intFromBool(it != null);
        return n;
    }

    fn drop(s: *Stash, i: usize) void {
        const x = s.items[i] orelse return;
        s.gpa.free(x.bytes);
        s.total -= x.bytes.len;
        s.items[i] = null;
    }

    /// Guarda uma cópia. A mesma imagem de novo (outro tamanho): fica a maior.
    pub fn offer(s: *Stash, key: u64, data: []const u8) bool {
        if (data.len == 0 or data.len > max_one) return false;
        for (s.items, 0..) |it, i| if (it) |x| if (x.key == key) {
            if (x.bytes.len >= data.len) return false;
            s.drop(i);
        };
        while (s.total + data.len > max_total or s.count() >= max_items) {
            var oldest: ?usize = null;
            for (s.items, 0..) |it, i| if (it) |x| {
                if (oldest == null or x.seq < s.items[oldest.?].?.seq) oldest = i;
            };
            s.drop(oldest orelse break);
        }
        const copy = s.gpa.dupe(u8, data) catch return false;
        for (&s.items) |*it| if (it.* == null) {
            s.seq +%= 1;
            it.* = .{ .key = key, .bytes = copy, .seq = s.seq };
            s.total += copy.len;
            return true;
        };
        s.gpa.free(copy);
        return false;
    }

    /// Tira todas (quem pega solta os bytes com o mesmo gpa).
    pub fn takeAll(s: *Stash, out: *[max_items]?Item) usize {
        var n: usize = 0;
        for (&s.items) |*it| if (it.*) |x| {
            out[n] = x;
            n += 1;
            it.* = null;
        };
        s.total = 0;
        return n;
    }
};

// --- Um pedaço da imagem ---------------------------------------------------------------------

/// Um retângulo da imagem em frações dela (0 a 1, de cima para baixo e da esquerda para a
/// direita), o que não muda com o zoom nem com o tamanho em que ela foi baixada.
pub const Regiao = struct {
    x0: f32 = 0,
    y0: f32 = 0,
    x1: f32 = 1,
    y1: f32 = 1,

    pub fn largura(r: Regiao) f32 {
        return r.x1 - r.x0;
    }

    pub fn altura(r: Regiao) f32 {
        return r.y1 - r.y0;
    }
};

/// O retângulo arrastado de (ax, ay) a (bx, by), na tela, sobre a imagem desenhada em
/// (ix, iy) com iw × ih: em frações da imagem, em qualquer direção do arrasto e cortado
/// na borda dela.
pub fn regiaoDe(ax: f32, ay: f32, bx: f32, by: f32, ix: f32, iy: f32, iw: f32, ih: f32) Regiao {
    if (iw <= 0 or ih <= 0) return .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
    const fx0 = std.math.clamp((@min(ax, bx) - ix) / iw, 0, 1);
    const fx1 = std.math.clamp((@max(ax, bx) - ix) / iw, 0, 1);
    const fy0 = std.math.clamp((@min(ay, by) - iy) / ih, 0, 1);
    const fy1 = std.math.clamp((@max(ay, by) - iy) / ih, 0, 1);
    return .{ .x0 = fx0, .y0 = fy0, .x1 = fx1, .y1 = fy1 };
}

/// Um retângulo em pixels da imagem decodificada.
pub const Px = struct { x: u32, y: u32, w: u32, h: u32 };

/// Menor pedaço que vale ler (em pixels da imagem): menos que isso não tem uma letra.
pub const min_lado: u32 = 8;

/// O pedaço em pixels de uma imagem w × h (arredondado para fora, para não cortar a letra
/// da borda), ou null se ficou pequeno demais.
pub fn pixelsDe(r: Regiao, w: u32, h: u32) ?Px {
    if (w == 0 or h == 0) return null;
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const x0: u32 = @intFromFloat(std.math.clamp(@floor(@min(r.x0, r.x1) * fw), 0, fw));
    const y0: u32 = @intFromFloat(std.math.clamp(@floor(@min(r.y0, r.y1) * fh), 0, fh));
    const x1: u32 = @intFromFloat(std.math.clamp(@ceil(@max(r.x0, r.x1) * fw), 0, fw));
    const y1: u32 = @intFromFloat(std.math.clamp(@ceil(@max(r.y0, r.y1) * fh), 0, fh));
    if (x1 < x0 + min_lado or y1 < y0 + min_lado) return null;
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

/// O pedaço `px` de uma imagem RGBA w × h, numa cópia nova (o gpa solta).
pub fn recortar(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32, px: Px) ![]u8 {
    if (px.x + px.w > w or px.y + px.h > h or rgba.len < @as(usize, w) * h * 4) return error.ForaDaImagem;
    const out = try gpa.alloc(u8, @as(usize, px.w) * px.h * 4);
    const linha = @as(usize, px.w) * 4;
    for (0..px.h) |dy| {
        const src = ((@as(usize, px.y) + dy) * w + px.x) * 4;
        @memcpy(out[dy * linha ..][0..linha], rgba[src..][0..linha]);
    }
    return out;
}

// --- A imagem para o Tesseract ---------------------------------------------------------------

pub const Grey = struct {
    data: []u8,
    w: u32,
    h: u32,
    /// Quantas vezes a imagem original foi ampliada (menos de 1: reduzida). O Tesseract
    /// recebe a resolução junto (96 pontos por polegada vezes isso).
    escala: f32 = 1,

    pub fn deinit(g: *Grey, gpa: std.mem.Allocator) void {
        gpa.free(g.data);
        g.* = undefined;
    }

    /// A resolução que vai junto para o Tesseract.
    pub fn dpi(g: *const Grey) c_int {
        return if (g.escala > 1) @intFromFloat(@round(96 * g.escala)) else 96;
    }
};

/// Imagens menores que isso (no lado maior) dobram de tamanho: letra de print de tela
/// reduzido fica pequena demais para o Tesseract.
pub const upscale_below: u32 = 1000;
/// Teto de pixels que vão para o Tesseract (o tempo cresce junto).
pub const max_pixels: u64 = 6_000_000;

/// A imagem inteira (as automáticas, indexar, copiar o texto) ou um pedaço dela, que a
/// pessoa escolheu e espera na hora: o pedaço pode ampliar mais (a letra de um print de
/// interface tem uns 9 pixels de altura, e o Tesseract lê bem a partir de uns 20).
pub const Uso = enum { inteira, pedaco };

/// Quantas vezes ampliar (ou reduzir) uma imagem w × h antes do Tesseract.
pub fn escalaPara(w: u32, h: u32, uso: Uso) f32 {
    const px = @as(u64, w) * h;
    if (px > max_pixels) return @sqrt(@as(f32, @floatFromInt(max_pixels)) / @as(f32, @floatFromInt(px)));
    const lado = @max(w, h);
    if (uso == .pedaco) {
        if (lado < upscale_below and px * 9 <= max_pixels) return 3;
        if (lado < 2 * upscale_below and px * 4 <= max_pixels) return 2;
        return 1;
    }
    if (lado < upscale_below and px * 4 <= max_pixels) return 2;
    return 1;
}

fn lum(p: []const u8) f32 {
    const a = @as(f32, @floatFromInt(p[3])) / 255;
    const y = 0.299 * @as(f32, @floatFromInt(p[0])) + 0.587 * @as(f32, @floatFromInt(p[1])) + 0.114 * @as(f32, @floatFromInt(p[2]));
    // Transparente vira o fundo branco (print com fundo transparente: letra escura no branco).
    return y * a + 255 * (1 - a);
}

/// RGBA (w×h) em tons de cinza, com o tamanho que o Tesseract lê melhor: dobrada se é
/// pequena, reduzida se passa de `max_pixels`.
pub fn toGrey(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32) !Grey {
    return cinzaNaEscala(gpa, rgba, w, h, escalaPara(w, h, .inteira));
}

/// A imagem pronta para o Tesseract: em tons de cinza, no tamanho de `escalaPara`, com a
/// letra escura no fundo claro (um print do modo escuro, letra clara no fundo escuro,
/// sai invertido: é o que o Tesseract lê melhor) e uma margem da cor do fundo em volta
/// (a letra encostada na borda do recorte vira outra letra, ou some).
pub fn prepare(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32, uso: Uso) !Grey {
    var g = try cinzaNaEscala(gpa, rgba, w, h, escalaPara(w, h, uso));
    defer g.deinit(gpa);
    var hist = histograma(g.data);
    if (deveInverter(&hist)) {
        for (g.data) |*p| p.* = 255 - p.*;
        std.mem.reverse(u32, &hist);
    }
    return comMargem(gpa, g, margemPara(g.escala), mediana(&hist));
}

pub fn histograma(data: []const u8) [256]u32 {
    var hist: [256]u32 = @splat(0);
    for (data) |p| hist[p] += 1;
    return hist;
}

/// O tom do meio da imagem (num print, o do fundo: ele ocupa quase tudo).
pub fn mediana(hist: *const [256]u32) u8 {
    var total: u64 = 0;
    for (hist) |n| total += n;
    var acc: u64 = 0;
    for (hist, 0..) |n, i| {
        acc += n;
        if (acc * 2 >= total) return @intCast(i);
    }
    return 255;
}

/// Quão longe do fundo um pixel precisa estar para contar como letra.
const limiar_tinta: usize = 48;

/// A letra é mais clara que o fundo (modo escuro, legenda branca sobre foto escura): o
/// fundo é o tom do meio, e a letra é o que fica bem longe dele, para cima ou para baixo.
/// Imagem lisa (sem nada longe do fundo): não inverte.
pub fn deveInverter(hist: *const [256]u32) bool {
    const fundo: usize = mediana(hist);
    var claros: u64 = 0;
    var escuros: u64 = 0;
    if (fundo + limiar_tinta <= 255) for (hist[fundo + limiar_tinta ..]) |n| {
        claros += n;
    };
    if (fundo >= limiar_tinta) for (hist[0 .. fundo - limiar_tinta + 1]) |n| {
        escuros += n;
    };
    return claros > escuros;
}

/// A margem em volta, em pixels da imagem já ampliada.
pub fn margemPara(escala: f32) u32 {
    return @intFromFloat(@round(10 * @max(escala, 1)));
}

/// Uma cópia de `g` com `m` pixels de `fundo` em cada lado.
pub fn comMargem(gpa: std.mem.Allocator, g: Grey, m: u32, fundo: u8) !Grey {
    const ow = g.w + 2 * m;
    const oh = g.h + 2 * m;
    const out = try gpa.alloc(u8, @as(usize, ow) * oh);
    @memset(out, fundo);
    for (0..g.h) |y| @memcpy(out[(y + m) * ow + m ..][0..g.w], g.data[y * g.w ..][0..g.w]);
    return .{ .data = out, .w = ow, .h = oh, .escala = g.escala };
}

fn cinzaNaEscala(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32, scale: f32) !Grey {
    if (w == 0 or h == 0 or rgba.len < @as(usize, w) * h * 4) return error.Empty;
    const ow: u32 = @max(1, @as(u32, @intFromFloat(@floor(@as(f32, @floatFromInt(w)) * scale))));
    const oh: u32 = @max(1, @as(u32, @intFromFloat(@floor(@as(f32, @floatFromInt(h)) * scale))));
    const out = try gpa.alloc(u8, @as(usize, ow) * oh);
    if (scale == 1) {
        for (0..h) |y| for (0..w) |x| {
            out[y * w + x] = @intFromFloat(@round(lum(rgba[(y * w + x) * 4 ..][0..4])));
        };
    } else if (scale > 1) {
        // Bilinear: as bordas das letras continuam suaves.
        for (0..oh) |oy| {
            const sy = @max(0, (@as(f32, @floatFromInt(oy)) + 0.5) / scale - 0.5);
            const y0: usize = @min(@as(usize, @intFromFloat(sy)), h - 1);
            const y1 = @min(y0 + 1, h - 1);
            const fy = sy - @as(f32, @floatFromInt(y0));
            for (0..ow) |ox| {
                const sx = @max(0, (@as(f32, @floatFromInt(ox)) + 0.5) / scale - 0.5);
                const x0: usize = @min(@as(usize, @intFromFloat(sx)), w - 1);
                const x1 = @min(x0 + 1, w - 1);
                const fx = sx - @as(f32, @floatFromInt(x0));
                const a = lum(rgba[(y0 * w + x0) * 4 ..][0..4]);
                const b = lum(rgba[(y0 * w + x1) * 4 ..][0..4]);
                const c = lum(rgba[(y1 * w + x0) * 4 ..][0..4]);
                const d = lum(rgba[(y1 * w + x1) * 4 ..][0..4]);
                const top = a + (b - a) * fx;
                const bot = c + (d - c) * fx;
                out[oy * ow + ox] = @intFromFloat(std.math.clamp(@round(top + (bot - top) * fy), 0, 255));
            }
        }
    } else {
        // Reduzindo: a média de cada bloco.
        for (0..oh) |oy| {
            const ya: usize = oy * h / oh;
            const yb: usize = @max((oy + 1) * h / oh, ya + 1);
            for (0..ow) |ox| {
                const xa: usize = ox * w / ow;
                const xb: usize = @max((ox + 1) * w / ow, xa + 1);
                var sum: f32 = 0;
                for (ya..yb) |y| for (xa..xb) |x| {
                    sum += lum(rgba[(y * w + x) * 4 ..][0..4]);
                };
                out[oy * ow + ox] = @intFromFloat(std.math.clamp(@round(sum / @as(f32, @floatFromInt((yb - ya) * (xb - xa)))), 0, 255));
            }
        }
    }
    return .{ .data = out, .w = ow, .h = oh, .escala = scale };
}

// --- O texto que volta ------------------------------------------------------------------------

/// Texto guardado por imagem.
pub const max_text: usize = 1000;

/// Letra ou número (fora do ASCII, qualquer coisa que não seja espaço conta: japonês,
/// russo, acentos).
fn wordish(cp: u21) bool {
    if (cp < 0x80) return std.ascii.isAlphanumeric(@intCast(cp));
    return cp != 0xA0 and cp != 0x3000 and cp != 0xFEFF and cp != 0xFFFD;
}

/// O texto do Tesseract pronto para guardar: espaços repetidos viram um, linhas vazias e
/// linhas que são só ruído (menos de duas letras ou números) saem, e o fim é cortado em
/// `out.len` sem partir um caractere.
pub fn cleanText(out: []u8, raw: []const u8) []const u8 {
    var n: usize = 0;
    var lines = std.mem.splitAny(u8, raw, "\n\r\x0c");
    while (lines.next()) |line_raw| {
        // Quantas letras e números a linha tem (UTF-8 quebrado não conta).
        var letters: usize = 0;
        var view = std.unicode.Utf8View.init(line_raw) catch continue;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| letters += @intFromBool(wordish(cp));
        if (letters < 2) continue;
        if (n > 0) {
            if (n + 1 > out.len) break;
            out[n] = '\n';
            n += 1;
        }
        var space = false;
        var started = false;
        var i: usize = 0;
        var full = false;
        while (i < line_raw.len) {
            const ch = line_raw[i];
            if (ch == ' ' or ch == '\t') {
                space = started;
                i += 1;
                continue;
            }
            const len = std.unicode.utf8ByteSequenceLength(ch) catch 1;
            const need = len + @intFromBool(space);
            if (n + need > out.len) {
                full = true;
                break;
            }
            if (space) {
                out[n] = ' ';
                n += 1;
                space = false;
            }
            @memcpy(out[n..][0..len], line_raw[i..][0..len]);
            n += len;
            i += len;
            started = true;
        }
        if (full) break;
    }
    // Uma quebra sobrando no fim (a linha seguinte não coube).
    while (n > 0 and out[n - 1] == '\n') n -= 1;
    return out[0..n];
}

/// O texto de um pedaço da imagem: maior que o da imagem inteira (ele não vai para a
/// busca, e o cartão do visualizador rola).
pub const max_text_pedaco: usize = 4000;

// --- A ordem de leitura de um pedaço -----------------------------------------------------------

/// Uma palavra que o Tesseract achou, com a caixa dela em pixels da imagem que ele leu.
pub const Palavra = struct {
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
    texto: []const u8,

    fn alt(p: Palavra) f32 {
        return @floatFromInt(@max(p.y1 - p.y0, 1));
    }

    fn larg(p: Palavra) f32 {
        return @floatFromInt(@max(p.x1 - p.x0, 1));
    }

    fn meio(p: Palavra) f32 {
        return @as(f32, @floatFromInt(p.y0 + p.y1)) / 2;
    }
};

/// O texto de um pedaço na ordem em que se lê um print: linha por linha, de cima para
/// baixo, e em cada linha da esquerda para a direita (da direita para a esquerda em árabe
/// e hebraico). As palavras na mesma altura viram uma linha só, mesmo quando o Tesseract
/// as pôs em blocos diferentes: num painel de configurações, cada botão de uma fileira
/// vira um bloco, e a ordem dos blocos pulava de um lado para o outro do pedaço. Duas
/// colunas de verdade (a lista da esquerda e o conteúdo) saem uma depois da outra
/// (`corredor`). O que é só desenho sai (`ruido`). O texto é do `gpa`.
pub fn ordenar(gpa: std.mem.Allocator, palavras: []const Palavra) ![]u8 {
    var ord: std.ArrayList(u32) = .empty;
    defer ord.deinit(gpa);
    for (palavras, 0..) |p, i| if (aparado(p.texto).len > 0) try ord.append(gpa, @intCast(i));
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try emitirGrupo(gpa, palavras, ord.items, &out, 0);
    return out.toOwnedSlice(gpa);
}

/// Um grupo de palavras: em colunas, se há um corredor entre elas (cada lado de novo, até
/// quatro níveis), ou linha por linha.
fn emitirGrupo(gpa: std.mem.Allocator, ps: []const Palavra, idx: []u32, out: *std.ArrayList(u8), nivel: u8) !void {
    if (nivel < 4) if (try corredor(gpa, ps, idx)) |x| {
        // A coluna da esquerda na frente, cada uma na ordem em que estava.
        const tmp = try gpa.dupe(u32, idx);
        defer gpa.free(tmp);
        var n: usize = 0;
        for (tmp) |i| if (@as(f32, @floatFromInt(ps[i].x1)) <= x) {
            idx[n] = i;
            n += 1;
        };
        const n_esq = n;
        for (tmp) |i| if (@as(f32, @floatFromInt(ps[i].x1)) > x) {
            idx[n] = i;
            n += 1;
        };
        // Árabe e hebraico: a coluna da direita é a primeira.
        const rtl = direitaParaEsquerdaIdx(ps, idx);
        const a = if (rtl) idx[n_esq..] else idx[0..n_esq];
        const b = if (rtl) idx[0..n_esq] else idx[n_esq..];
        try emitirGrupo(gpa, ps, a, out, nivel + 1);
        try emitirGrupo(gpa, ps, b, out, nivel + 1);
        return;
    };
    try emitirLinhas(gpa, ps, idx, out);
}

/// Põe `idx` na ordem do meio de cada palavra e diz de que linha cada uma é (`linha_de`, na
/// mesma ordem). Cada palavra entra na linha de agora se o meio dela fica a menos de meia
/// altura do meio da linha (a maior das duas alturas: o ponto do meio entre duas palavras e
/// o botão redondo maior que a letra continuam na linha), ou começa outra. Uma palavra de
/// uma linha anterior nunca chega depois de começar a seguinte (elas vêm pelo meio).
/// Devolve quantas linhas.
fn agrupar(ps: []const Palavra, idx: []u32, linha_de: []u32) u32 {
    std.sort.pdq(u32, idx, ps, struct {
        fn menor(v: []const Palavra, a: u32, b: u32) bool {
            const ma = v[a].y0 + v[a].y1;
            const mb = v[b].y0 + v[b].y1;
            return if (ma != mb) ma < mb else v[a].x0 < v[b].x0;
        }
    }.menor);
    var linhas: u32 = 0;
    var meio_l: f32 = 0;
    var alt_l: f32 = 0;
    var n_l: f32 = 0;
    for (idx, 0..) |pi, k| {
        const p = ps[pi];
        if (linhas > 0 and @abs(p.meio() - meio_l) <= 0.5 * @max(p.alt(), alt_l)) {
            meio_l = (meio_l * n_l + p.meio()) / (n_l + 1);
            alt_l = (alt_l * n_l + p.alt()) / (n_l + 1);
            n_l += 1;
        } else {
            linhas += 1;
            meio_l = p.meio();
            alt_l = p.alt();
            n_l = 1;
        }
        linha_de[k] = linhas;
    }
    return linhas;
}

fn emitirLinhas(gpa: std.mem.Allocator, ps: []const Palavra, idx: []u32, out: *std.ArrayList(u8)) !void {
    const linha_de = try gpa.alloc(u32, idx.len);
    defer gpa.free(linha_de);
    _ = agrupar(ps, idx, linha_de);
    const linha = try gpa.alloc(Palavra, idx.len);
    defer gpa.free(linha);
    var ini: usize = 0;
    while (ini < idx.len) {
        var fim = ini + 1;
        while (fim < idx.len and linha_de[fim] == linha_de[ini]) fim += 1;
        const grupo = linha[0 .. fim - ini];
        for (idx[ini..fim], grupo) |pi, *g| g.* = ps[pi];
        if (direitaParaEsquerda(grupo)) {
            std.sort.pdq(Palavra, grupo, {}, struct {
                fn menor(_: void, a: Palavra, b: Palavra) bool {
                    return a.x1 > b.x1;
                }
            }.menor);
        } else std.sort.pdq(Palavra, grupo, {}, struct {
            fn menor(_: void, a: Palavra, b: Palavra) bool {
                return a.x0 < b.x0;
            }
        }.menor);
        var primeira = true;
        for (grupo, 0..) |p, i| {
            if (ruido(grupo, i)) continue;
            if (!primeira) try out.append(gpa, ' ') else if (out.items.len > 0) try out.append(gpa, '\n');
            try out.appendSlice(gpa, aparado(p.texto));
            primeira = false;
        }
        ini = fim;
    }
}

/// O corredor entre duas colunas: a faixa vertical mais larga sem palavra nenhuma, de alto a
/// baixo do grupo. Vale como colunas (devolve o x do meio dele) só quando é larga (uma vez e
/// meia a altura das palavras, bem mais que o espaço entre duas palavras), cada lado tem
/// três linhas ou mais (uma palavra solta na ponta de uma fileira não vira coluna) e as
/// linhas dos dois lados não estão alinhadas: num formulário ou numa tabela ("Nome" e o
/// valor do lado), as linhas da esquerda e da direita caem na mesma altura, e ali a leitura
/// é linha por linha; duas colunas que não têm nada a ver uma com a outra só coincidem de
/// vez em quando, e desencontradas.
fn corredor(gpa: std.mem.Allocator, ps: []const Palavra, idx: []const u32) !?f32 {
    if (idx.len < 6) return null;
    const Faixa = struct { x0: i32, x1: i32 };
    const fx = try gpa.alloc(Faixa, idx.len);
    defer gpa.free(fx);
    const alts = try gpa.alloc(f32, idx.len);
    defer gpa.free(alts);
    for (idx, fx, alts) |i, *f, *a| {
        f.* = .{ .x0 = ps[i].x0, .x1 = ps[i].x1 };
        a.* = ps[i].alt();
    }
    std.sort.pdq(Faixa, fx, {}, struct {
        fn menor(_: void, a: Faixa, b: Faixa) bool {
            return a.x0 < b.x0;
        }
    }.menor);
    var fim = fx[0].x1;
    var largura: i32 = 0;
    var meio: f32 = 0;
    for (fx[1..]) |f| {
        if (f.x0 > fim and f.x0 - fim > largura) {
            largura = f.x0 - fim;
            meio = @as(f32, @floatFromInt(fim + f.x0)) / 2;
        }
        fim = @max(fim, f.x1);
    }
    const alt = mediana32(alts);
    if (@as(f32, @floatFromInt(largura)) < 1.5 * alt) return null;
    // Linhas de cada lado.
    const ord = try gpa.dupe(u32, idx);
    defer gpa.free(ord);
    const linha_de = try gpa.alloc(u32, idx.len);
    defer gpa.free(linha_de);
    var n_esq: usize = 0;
    for (ord) |i| {
        if (@as(f32, @floatFromInt(ps[i].x1)) <= meio) {
            ord[n_esq] = i;
            n_esq += 1;
        }
    }
    if (agrupar(ps, ord[0..n_esq], linha_de[0..n_esq]) < 3) return null;
    var n_dir: usize = 0;
    for (idx) |i| if (@as(f32, @floatFromInt(ps[i].x1)) > meio) {
        ord[n_dir] = i;
        n_dir += 1;
    };
    if (agrupar(ps, ord[0..n_dir], linha_de[0..n_dir]) < 3) return null;
    // As linhas do grupo inteiro que têm palavras dos dois lados: quão desencontradas estão
    // (o menor entre a diferença do topo, do meio e do pé, em alturas de linha).
    @memcpy(ord, idx);
    _ = agrupar(ps, ord, linha_de);
    const desvios = try gpa.alloc(f32, idx.len);
    defer gpa.free(desvios);
    var nd: usize = 0;
    var ini: usize = 0;
    while (ini < ord.len) {
        var f = ini + 1;
        while (f < ord.len and linha_de[f] == linha_de[ini]) f += 1;
        var lado: [2]struct { topo: f32 = 0, pe: f32 = 0, alt: f32 = 0, n: f32 = 0 } = .{ .{}, .{} };
        for (ord[ini..f]) |i| {
            const k: usize = @intFromBool(@as(f32, @floatFromInt(ps[i].x1)) > meio);
            lado[k].topo += @floatFromInt(ps[i].y0);
            lado[k].pe += @floatFromInt(ps[i].y1);
            lado[k].alt += ps[i].alt();
            lado[k].n += 1;
        }
        if (lado[0].n > 0 and lado[1].n > 0) {
            const t0 = lado[0].topo / lado[0].n;
            const t1 = lado[1].topo / lado[1].n;
            const p0 = lado[0].pe / lado[0].n;
            const p1 = lado[1].pe / lado[1].n;
            const h = (lado[0].alt + lado[1].alt) / (lado[0].n + lado[1].n);
            desvios[nd] = @min(@abs(t0 - t1), @min(@abs(p0 - p1), @abs((t0 + p0) - (t1 + p1)) / 2)) / h;
            nd += 1;
        }
        ini = f;
    }
    if (nd > 0 and mediana32(desvios[0..nd]) < 0.1) return null;
    return meio;
}

fn aparado(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// Letra ou número de verdade: fora do ASCII, a pontuação, as setas, a matemática, as
/// formas geométricas e os emojis não contam (o `wordish` da limpeza conta tudo).
fn letraOuNumero(cp: u21) bool {
    if (cp < 0x80) return std.ascii.isAlphanumeric(@intCast(cp));
    if (cp < 0xC0 or cp == 0xD7 or cp == 0xF7) return false;
    if (cp >= 0x2000 and cp <= 0x2BFF) return false;
    if (cp >= 0x3000 and cp <= 0x303F) return false;
    if (cp >= 0xFE30 and cp <= 0xFE4F) return false;
    if (cp >= 0xFF00 and cp <= 0xFF0F) return false;
    if (cp >= 0xFFF0 and cp <= 0xFFFF) return false;
    return cp < 0x1F000;
}

fn contaLetras(tx: []const u8) usize {
    var view = std.unicode.Utf8View.init(tx) catch return 0;
    var it = view.iterator();
    var n: usize = 0;
    while (it.nextCodepoint()) |cp| n += @intFromBool(letraOuNumero(cp));
    return n;
}

/// O que um botão redondo de opção (o "○ Numa call") vira no Tesseract. Sozinho e com o
/// formato dele (`ruido`): uma letra "O" de verdade, como o artigo, fica.
fn pareceBolinha(tx: []const u8) bool {
    const formas = [_][]const u8{ "O", "o", "0", "○", "◯", "●", "◉", "⊙", "QO", "OQ", "Q0", "()" };
    for (formas) |f| if (std.mem.eql(u8, tx, f)) return true;
    return false;
}

/// Uma palavra que dá as medidas da linha: duas letras ou mais, e não uma bolinha.
fn deVerdade(tx: []const u8) bool {
    return contaLetras(tx) >= 2 and !pareceBolinha(tx);
}

/// Alguma letra desce abaixo da linha de base (g, j, p, q, y).
fn temPerninha(tx: []const u8) bool {
    return std.mem.indexOfAny(u8, tx, "gjpqyQ,;") != null;
}

/// Alguma letra sobe até a altura das maiúsculas (as maiúsculas, os números, b d f h k l t,
/// e as letras dos idiomas sem minúscula, como o japonês).
fn temAlta(tx: []const u8) bool {
    var view = std.unicode.Utf8View.init(tx) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 0x80) {
            const ch: u8 = @intCast(cp);
            if (std.ascii.isUpper(ch) or std.ascii.isDigit(ch) or std.mem.indexOfScalar(u8, "bdfhklt", ch) != null) return true;
        } else if ((cp >= 0x0410 and cp <= 0x042F) or cp >= 0x2E80) return true;
    }
    return false;
}

fn mediana32(v: []f32) f32 {
    std.sort.pdq(f32, v, {}, std.sort.asc(f32));
    const m = v.len / 2;
    return if (v.len % 2 == 1) v[m] else (v[m - 1] + v[m]) / 2;
}

/// As medidas da linha, sem a palavra `i`: a altura do meio das palavras, o pé das letras
/// (a linha de base, pelas palavras sem perninha) e o topo das maiúsculas.
const Medidas = struct { alt: f32, base: f32, topo: f32 };

fn medidas(linha: []const Palavra, i: usize) ?Medidas {
    const max = 64;
    var alts: [max]f32 = undefined;
    var bases: [max]f32 = undefined;
    var topos: [max]f32 = undefined;
    var todos: [max]f32 = undefined;
    var na: usize = 0;
    var nb: usize = 0;
    var nt: usize = 0;
    var menor_pe: f32 = std.math.floatMax(f32);
    for (linha, 0..) |q, j| {
        if (j == i or !deVerdade(aparado(q.texto))) continue;
        if (na == max) break;
        const tx = aparado(q.texto);
        alts[na] = q.alt();
        todos[na] = @floatFromInt(q.y0);
        na += 1;
        menor_pe = @min(menor_pe, @as(f32, @floatFromInt(q.y1)));
        if (!temPerninha(tx)) {
            bases[nb] = @floatFromInt(q.y1);
            nb += 1;
        }
        if (temAlta(tx)) {
            topos[nt] = @floatFromInt(q.y0);
            nt += 1;
        }
    }
    if (na == 0) return null;
    return .{
        .alt = mediana32(alts[0..na]),
        .base = if (nb > 0) mediana32(bases[0..nb]) else menor_pe,
        .topo = if (nt > 0) mediana32(topos[0..nt]) else mediana32(todos[0..na]),
    };
}

/// A palavra `i` da linha é desenho e não texto: sem letra nem número e bem mais alta que
/// as palavras do lado (a alça de um controle deslizante, os colchetes de uma caixinha), ou
/// uma bolinha de opção (um "O" quase quadrado que passa do topo das maiúsculas e desce
/// abaixo da linha de base, coisa que a letra O não faz). Sozinha na linha, fica: sem as
/// palavras do lado não há com o que comparar.
pub fn ruido(linha: []const Palavra, i: usize) bool {
    const p = linha[i];
    const tx = aparado(p.texto);
    const m = medidas(linha, i) orelse return false;
    if (contaLetras(tx) == 0) return p.alt() >= 1.5 * m.alt;
    if (!pareceBolinha(tx)) return false;
    const forma = p.larg() / p.alt();
    if (forma < 0.75 or forma > 1.35) return false;
    const cap = m.base - m.topo;
    if (cap <= 0) return false;
    const y0: f32 = @floatFromInt(p.y0);
    const y1: f32 = @floatFromInt(p.y1);
    return y0 < m.topo - 0.1 * cap and y1 > m.base + 0.1 * cap and p.alt() >= 1.15 * cap;
}

/// Árabe ou hebraico (a primeira letra forte de cada palavra decide; a maioria ganha).
fn direitaParaEsquerda(linha: []const Palavra) bool {
    return contaDirecao(linha, null);
}

fn direitaParaEsquerdaIdx(ps: []const Palavra, idx: []const u32) bool {
    return contaDirecao(ps, idx);
}

fn contaDirecao(ps: []const Palavra, idx: ?[]const u32) bool {
    var rtl: usize = 0;
    var ltr: usize = 0;
    const n = if (idx) |v| v.len else ps.len;
    for (0..n) |k| {
        const p = ps[if (idx) |v| v[k] else k];
        var view = std.unicode.Utf8View.init(p.texto) catch continue;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if ((cp >= 0x0590 and cp <= 0x08FF) or (cp >= 0xFB1D and cp <= 0xFDFF) or (cp >= 0xFE70 and cp <= 0xFEFF)) {
                rtl += 1;
                break;
            }
            if (letraOuNumero(cp) and !(cp >= '0' and cp <= '9')) {
                ltr += 1;
                break;
            }
        }
    }
    return rtl > ltr;
}

// --- Idiomas ----------------------------------------------------------------------------------

/// "por.traineddata" → "por". Os que não são idioma (osd, equ) ficam de fora.
pub fn langFromFile(name: []const u8) ?[]const u8 {
    const ext = ".traineddata";
    if (!std.mem.endsWith(u8, name, ext) or name.len == ext.len) return null;
    const code = name[0 .. name.len - ext.len];
    if (std.mem.eql(u8, code, "osd") or std.mem.eql(u8, code, "equ")) return null;
    for (code) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-')) return null;
    return code;
}

/// O código do Tesseract para o idioma da interface ("pt" → "por").
pub fn tessCode(ui: []const u8) ?[]const u8 {
    const base = ui[0 .. std.mem.indexOfAny(u8, ui, "-_") orelse ui.len];
    const table = [_][2][]const u8{
        .{ "pt", "por" }, .{ "en", "eng" }, .{ "ja", "jpn" },     .{ "ru", "rus" }, .{ "es", "spa" }, .{ "fr", "fra" },
        .{ "de", "deu" }, .{ "it", "ita" }, .{ "zh", "chi_sim" }, .{ "ko", "kor" }, .{ "pl", "pol" }, .{ "tr", "tur" },
        .{ "uk", "ukr" }, .{ "nl", "nld" }, .{ "cs", "ces" },     .{ "sv", "swe" }, .{ "ar", "ara" }, .{ "he", "heb" },
    };
    for (table) |row| if (std.ascii.eqlIgnoreCase(base, row[0])) return row[1];
    return null;
}

fn contains(list: []const []const u8, code: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, code)) return true;
    return false;
}

/// Os idiomas para o Tesseract ("por+eng"): o da interface, se instalado, e o inglês; sem
/// nenhum dos dois, o primeiro instalado. Vazio: nenhum instalado.
pub fn pickLangs(buf: []u8, available: []const []const u8, ui: []const u8) []const u8 {
    var parts: [2][]const u8 = undefined;
    var n: usize = 0;
    if (tessCode(ui)) |mine| if (contains(available, mine)) {
        parts[n] = mine;
        n += 1;
    };
    if (contains(available, "eng") and (n == 0 or !std.mem.eql(u8, parts[0], "eng"))) {
        parts[n] = "eng";
        n += 1;
    }
    if (n == 0 and available.len > 0) {
        parts[0] = available[0];
        n = 1;
    }
    var w: usize = 0;
    for (parts[0..n], 0..) |p, i| {
        const sep: usize = @intFromBool(i > 0);
        if (w + sep + p.len > buf.len) break;
        if (sep == 1) buf[w] = '+';
        w += sep;
        @memcpy(buf[w..][0..p.len], p);
        w += p.len;
    }
    return buf[0..w];
}

// --- Testes ---------------------------------------------------------------------------------

const t = std.testing;

test "ocr: orçamento — parado, fora da call, descanso proporcional e teto por minuto" {
    var b: Budget = .{};
    const t0: i64 = 1_000_000;
    // Mexendo na janela: as automáticas esperam; o pedido da pessoa não.
    try t.expectEqual(Budget.Why.in_use, b.check(t0, t0 - 5_000, false, .auto));
    try t.expectEqual(Budget.Why.go, b.check(t0, t0 - 5_000, false, .index));
    try t.expectEqual(Budget.Why.go, b.check(t0, t0 - 5_000, true, .copy));
    try t.expectEqual(t0 - 5_000 + Budget.idle_after_ms, b.wakeAt(t0, t0 - 5_000, false, .auto));
    // Numa call, só o copiar.
    try t.expectEqual(Budget.Why.in_call, b.check(t0, 0, true, .auto));
    try t.expectEqual(Budget.Why.in_call, b.check(t0, 0, true, .index));
    // Parado: vai. Leu em 800 ms: descansa 3,2 s.
    try t.expectEqual(Budget.Why.go, b.check(t0, 0, false, .auto));
    b.spent(t0, 800, .auto);
    try t.expectEqual(Budget.Why.resting, b.check(t0 + 3_000, 0, false, .auto));
    try t.expectEqual(t0 + 3_200, b.wakeAt(t0 + 3_000, 0, false, .auto));
    try t.expectEqual(Budget.Why.go, b.check(t0 + 3_200, 0, false, .auto));
    // Rapidinhas: o descanso mínimo, e o minuto enche com `per_minute`.
    var now = t0 + 3_200;
    for (1..Budget.per_minute) |_| {
        try t.expectEqual(Budget.Why.go, b.check(now, 0, false, .index));
        b.spent(now, 10, .index);
        now += Budget.min_rest_ms;
    }
    try t.expectEqual(Budget.Why.minute_full, b.check(now, 0, false, .index));
    try t.expectEqual(t0 + 60_000, b.wakeAt(now, 0, false, .index));
    try t.expectEqual(Budget.Why.go, b.check(t0 + 60_000, 0, false, .index));
    // O copiar não gasta o orçamento.
    var c: Budget = .{};
    c.spent(t0, 5_000, .copy);
    try t.expectEqual(Budget.Why.go, c.check(t0, 0, false, .auto));
}

fn mkJob(gpa: std.mem.Allocator, kind: Kind, msg: u64, idx: u8, size: usize) !Job {
    var j: Job = .{ .kind = kind, .msg = msg, .idx = idx };
    j.setName("print.png");
    if (size > 0) {
        j.bytes = try gpa.alloc(u8, size);
        @memset(j.bytes, 7);
    } else j.url = try gpa.dupe(u8, "https://cdn.discordapp.com/attachments/1/2/print.png");
    return j;
}

test "ocr: fila — copiar na frente, pedidos antes das automáticas, sem repetir, com teto" {
    const gpa = t.allocator;
    var f = Fila.init(gpa);
    defer f.deinit();
    try t.expect(f.push(try mkJob(gpa, .auto, 1, 0, 100)));
    try t.expect(f.push(try mkJob(gpa, .auto, 2, 0, 100)));
    try t.expect(f.push(try mkJob(gpa, .index, 3, 0, 0)));
    // A mesma imagem de novo: recusada (e solta: o alocador de teste confere).
    try t.expect(!f.push(try mkJob(gpa, .auto, 1, 0, 100)));
    // A pessoa pedindo a mesma que já esperava sozinha: toma o lugar.
    try t.expect(f.push(try mkJob(gpa, .index, 2, 0, 0)));
    try t.expect(f.push(try mkJob(gpa, .copy, 9, 1, 0)));
    try t.expectEqual(@as(usize, 4), f.count());
    try t.expectEqual(Kind.copy, f.items.items[0].kind);
    try t.expectEqual(@as(u64, 3), f.items.items[1].msg);
    try t.expectEqual(@as(u64, 2), f.items.items[2].msg);
    try t.expectEqual(Kind.index, f.items.items[2].kind);
    try t.expectEqual(@as(u64, 1), f.items.items[3].msg);
    try t.expect(f.has(1, 0) and !f.has(1, 1));
    // Mexendo na janela e numa call: só o copiar sai.
    const now: i64 = 500_000;
    var j1 = f.next(now, now, true).?;
    defer j1.deinit(gpa);
    try t.expectEqual(Kind.copy, j1.kind);
    try t.expect(f.next(now, now, true) == null);
    try t.expectEqual(now + Budget.call_retry_ms, f.wakeAt(now, now, true));
    // Fora da call, mexendo: o pedido sai, a automática espera.
    var j2 = f.next(now, now, false).?;
    defer j2.deinit(gpa);
    try t.expectEqual(@as(u64, 3), j2.msg);
    f.budget.spent(now, 10, .index);
    try t.expect(f.next(now, now, false) == null);
    // Desligou a opção: as automáticas saem.
    f.dropKind(.auto);
    try t.expectEqual(@as(usize, 1), f.count());
    // Teto das automáticas: em quantidade e em bytes.
    for (0..Fila.max_auto) |i| try t.expect(f.push(try mkJob(gpa, .auto, 100 + i, 0, 16)));
    try t.expect(!f.push(try mkJob(gpa, .auto, 999, 0, 16)));
    f.dropKind(.auto);
    try t.expect(f.push(try mkJob(gpa, .auto, 1000, 0, Fila.max_auto_bytes - 10)));
    try t.expect(!f.push(try mkJob(gpa, .auto, 1001, 0, 20)));
    try t.expectEqual(std.math.maxInt(i64), (Fila{ .gpa = gpa }).wakeAt(now, 0, false));
}

test "ocr: o que a conversa baixou — só uma cópia por imagem, a maior, e a mais velha sai" {
    const gpa = t.allocator;
    var s = Stash.init(gpa);
    defer s.deinit();
    const small: [10]u8 = @splat(1);
    const big: [20]u8 = @splat(2);
    try t.expect(s.offer(1, &small));
    try t.expect(s.offer(1, &big));
    try t.expect(!s.offer(1, &small));
    try t.expectEqual(@as(usize, 1), s.count());
    try t.expectEqual(@as(usize, 20), s.total);
    try t.expect(!s.offer(2, ""));
    for (0..Stash.max_items + 3) |i| try t.expect(s.offer(10 + i, &small));
    try t.expectEqual(@as(usize, Stash.max_items), s.count());
    var out: [Stash.max_items]?Stash.Item = undefined;
    const n = s.takeAll(&out);
    try t.expectEqual(@as(usize, Stash.max_items), n);
    var has_first = false;
    for (out[0..n]) |it| {
        if (it.?.key == 1) has_first = true;
        gpa.free(it.?.bytes);
    }
    // A primeira (a mais velha) saiu para dar lugar.
    try t.expect(!has_first);
    try t.expectEqual(@as(usize, 0), s.count());
    // Grande demais para guardar.
    const huge = try gpa.alloc(u8, Stash.max_one + 1);
    defer gpa.free(huge);
    try t.expect(!s.offer(3, huge));
}

test "ocr: endereços de anexo e a chave sem a assinatura" {
    try t.expect(isAttachmentUrl("https://cdn.discordapp.com/attachments/1/2/a.png?ex=1&is=2&hm=3"));
    try t.expect(isAttachmentUrl("https://media.discordapp.net/attachments/1/2/a.png?width=400"));
    try t.expect(!isAttachmentUrl("https://cdn.discordapp.com/avatars/1/abc.png"));
    try t.expect(!isAttachmentUrl("https://images-ext-1.discordapp.net/external/x/https/site/attachments/a.png"[0..40]));
    try t.expect(!isAttachmentUrl("demo:3"));
    try t.expectEqual(keyOf("https://x/attachments/1/a.png?ex=1"), keyOf("https://x/attachments/1/a.png?ex=2&width=300"));
    try t.expect(keyOf("https://x/attachments/1/a.png") != keyOf("https://x/attachments/1/b.png"));
}

test "ocr: tons de cinza com fundo branco, dobrada se pequena e reduzida se grande" {
    const gpa = t.allocator;
    // 2×1: vermelho opaco e um pixel transparente.
    const px = [_]u8{ 255, 0, 0, 255, 0, 0, 0, 0 };
    var g = try toGrey(gpa, &px, 2, 1);
    defer g.deinit(gpa);
    try t.expectEqual(@as(u32, 4), g.w);
    try t.expectEqual(@as(u32, 2), g.h);
    try t.expectEqual(@as(u8, 76), g.data[0]);
    try t.expectEqual(@as(u8, 255), g.data[3]);
    // Grande: cabe no teto, a média do bloco.
    const w: u32 = 3000;
    const h: u32 = 2500;
    const big = try gpa.alloc(u8, @as(usize, w) * h * 4);
    defer gpa.free(big);
    for (0..big.len / 4) |k| @memcpy(big[k * 4 ..][0..4], &[_]u8{ 200, 200, 200, 255 });
    var gb = try toGrey(gpa, big, w, h);
    defer gb.deinit(gpa);
    try t.expect(@as(u64, gb.w) * gb.h <= max_pixels);
    try t.expect(gb.w > 2000);
    try t.expectEqual(@as(u8, 200), gb.data[gb.data.len / 2]);
    // Do tamanho certo: igual.
    const mid = try gpa.alloc(u8, 1200 * 10 * 4);
    defer gpa.free(mid);
    @memset(mid, 255);
    var gm = try toGrey(gpa, mid, 1200, 10);
    defer gm.deinit(gpa);
    try t.expectEqual(@as(u32, 1200), gm.w);
    try t.expectError(error.Empty, toGrey(gpa, &px, 0, 1));
}

test "ocr: um pedaço da imagem — do arrasto na tela aos pixels dela" {
    // A imagem desenhada em (100, 50) com 400 × 200 na tela; o arrasto de baixo para cima e
    // da direita para a esquerda, passando da borda direita.
    const r = regiaoDe(600, 150, 200, 100, 100, 50, 400, 200);
    try t.expectApproxEqAbs(@as(f32, 0.25), r.x0, 1e-6);
    try t.expectApproxEqAbs(@as(f32, 1), r.x1, 1e-6);
    try t.expectApproxEqAbs(@as(f32, 0.25), r.y0, 1e-6);
    try t.expectApproxEqAbs(@as(f32, 0.5), r.y1, 1e-6);
    // Ampliada (ela desenhada com o dobro do tamanho), o mesmo pedaço da imagem dá a mesma fração.
    const z = regiaoDe(100 + 800 * 0.25, 50 + 400 * 0.25, 100 + 800 * 0.5, 50 + 400 * 0.5, 100, 50, 800, 400);
    try t.expectApproxEqAbs(@as(f32, 0.25), z.x0, 1e-6);
    try t.expectApproxEqAbs(@as(f32, 0.5), z.y1, 1e-6);
    // Nos pixels da imagem baixada (1000 × 500), arredondado para fora.
    const px = pixelsDe(.{ .x0 = 0.2501, .y0 = 0.1, .x1 = 0.5, .y1 = 0.30001 }, 1000, 500).?;
    try t.expectEqual(Px{ .x = 250, .y = 50, .w = 250, .h = 101 }, px);
    // Pequeno demais, ou fora da imagem: não lê.
    try t.expect(pixelsDe(.{ .x0 = 0.5, .y0 = 0.5, .x1 = 0.501, .y1 = 0.9 }, 1000, 500) == null);
    try t.expect(pixelsDe(regiaoDe(0, 0, 50, 40, 100, 50, 400, 200), 1000, 500) == null);
    try t.expect(pixelsDe(.{}, 0, 0) == null);
}

test "ocr: recorta o pedaço da imagem" {
    // 4 × 3, cada pixel com o número dele no vermelho.
    var img: [4 * 3 * 4]u8 = undefined;
    for (0..12) |i| img[i * 4 ..][0..4].* = .{ @intCast(i), 0, 0, 255 };
    const out = try recortar(t.allocator, &img, 4, 3, .{ .x = 1, .y = 1, .w = 2, .h = 2 });
    defer t.allocator.free(out);
    try t.expectEqual(@as(usize, 16), out.len);
    try t.expectEqual(@as(u8, 5), out[0]);
    try t.expectEqual(@as(u8, 6), out[4]);
    try t.expectEqual(@as(u8, 9), out[8]);
    try t.expectEqual(@as(u8, 10), out[12]);
    try t.expectError(error.ForaDaImagem, recortar(t.allocator, &img, 4, 3, .{ .x = 3, .y = 0, .w = 2, .h = 1 }));
}

test "ocr: limpa o texto — espaços, ruído, linhas vazias e o corte sem partir letra" {
    var buf: [200]u8 = undefined;
    try t.expectEqualStrings("Erro 500\nInternal Server Error", cleanText(&buf, "  Erro    500  \n\n|\n- .\nInternal \t Server Error\x0c"));
    try t.expectEqualStrings("Ошибка сервера\nエラー", cleanText(&buf, "Ошибка   сервера\r\n\r\nエラー\n"));
    // Corte: não parte o "é".
    var small: [5]u8 = undefined;
    try t.expectEqualStrings("abcd", cleanText(&small, "abcdé fgh"));
    try t.expectEqualStrings("", cleanText(&buf, "| . ; \n \n"));
}

test "ocr: preparo do pedaço — escala, inverte o modo escuro e põe margem da cor do fundo" {
    // Pedaço pequeno amplia 3×, médio 2×, grande fica; a imagem inteira continua 2× no máximo.
    try t.expectEqual(@as(f32, 3), escalaPara(740, 430, .pedaco));
    try t.expectEqual(@as(f32, 2), escalaPara(1400, 800, .pedaco));
    try t.expectEqual(@as(f32, 1), escalaPara(2400, 1500, .pedaco));
    try t.expectEqual(@as(f32, 2), escalaPara(740, 430, .inteira));
    try t.expectEqual(@as(f32, 1), escalaPara(1400, 800, .inteira));
    try t.expect(escalaPara(4000, 3000, .pedaco) < 1);
    // Fundo escuro com letra clara inverte; fundo claro com letra escura não; fundo do meio
    // segue a letra; liso não.
    var h: [256]u32 = @splat(0);
    h[30] = 900;
    h[220] = 100;
    try t.expect(deveInverter(&h));
    h = @splat(0);
    h[240] = 900;
    h[20] = 100;
    try t.expect(!deveInverter(&h));
    h = @splat(0);
    h[120] = 900;
    h[10] = 100;
    try t.expect(!deveInverter(&h));
    h[10] = 0;
    h[250] = 100;
    try t.expect(deveInverter(&h));
    h = @splat(0);
    h[128] = 1000;
    try t.expect(!deveInverter(&h));
    try t.expectEqual(@as(u8, 128), mediana(&h));

    const gpa = t.allocator;
    // 20 × 10 de modo escuro (30) com uma coluna de letra clara (220) no meio.
    var img: [20 * 10 * 4]u8 = undefined;
    for (0..10) |y| for (0..20) |x| {
        const v: u8 = if (x >= 8 and x < 12) 220 else 30;
        img[(y * 20 + x) * 4 ..][0..4].* = .{ v, v, v, 255 };
    };
    var g = try prepare(gpa, &img, 20, 10, .pedaco);
    defer g.deinit(gpa);
    const m = margemPara(3);
    try t.expectEqual(@as(u32, 30), m);
    try t.expectEqual(@as(u32, 60 + 2 * m), g.w);
    try t.expectEqual(@as(u32, 30 + 2 * m), g.h);
    try t.expectEqual(@as(c_int, 288), g.dpi());
    // A margem é o fundo invertido, a letra fica escura.
    try t.expectEqual(@as(u8, 255 - 30), g.data[0]);
    try t.expectEqual(@as(u8, 255 - 30), g.data[g.data.len - 1]);
    try t.expectEqual(@as(u8, 255 - 220), g.data[(m + 15) * g.w + m + 30]);
    try t.expectEqual(@as(u8, 255 - 30), g.data[(m + 15) * g.w + m + 3]);
    // Claro com letra escura: igual, com a margem clara.
    for (0..10) |y| for (0..20) |x| {
        const v: u8 = if (x >= 8 and x < 12) 20 else 240;
        img[(y * 20 + x) * 4 ..][0..4].* = .{ v, v, v, 255 };
    };
    var g2 = try prepare(gpa, &img, 20, 10, .inteira);
    defer g2.deinit(gpa);
    try t.expectEqual(@as(u32, 40 + 2 * margemPara(2)), g2.w);
    try t.expectEqual(@as(c_int, 192), g2.dpi());
    try t.expectEqual(@as(u8, 240), g2.data[0]);
    try t.expectEqual(@as(u8, 20), g2.data[(margemPara(2) + 10) * g2.w + margemPara(2) + 20]);
}

/// As palavras de um print de Configurações → Mascote (o pedaço de "Personalizar" até "Sem
/// som", ampliado 2×), na ordem dos blocos que o Tesseract 5 devolveu de verdade.
const painel = [_]Palavra{
    .{ .x0 = 0, .y0 = 16, .x1 = 121, .y1 = 32, .texto = "CUSTOMIZE" },
    .{ .x0 = 569, .y0 = 112, .x1 = 625, .y1 = 128, .texto = "LOOK" },
    .{ .x0 = 569, .y0 = 152, .x1 = 686, .y1 = 179, .texto = "Default" },
    .{ .x0 = 569, .y0 = 210, .x1 = 654, .y1 = 226, .texto = "Terminal" },
    .{ .x0 = 664, .y0 = 218, .x1 = 666, .y1 = 220, .texto = "-" },
    .{ .x0 = 676, .y0 = 210, .x1 = 730, .y1 = 226, .texto = "Smile" },
    .{ .x0 = 602, .y0 = 294, .x1 = 691, .y1 = 312, .texto = "Random" },
    .{ .x0 = 700, .y0 = 294, .x1 = 744, .y1 = 312, .texto = "look" },
    .{ .x0 = 828, .y0 = 290, .x1 = 885, .y1 = 322, .texto = "Undo" },
    .{ .x0 = 968, .y0 = 294, .x1 = 1048, .y1 = 312, .texto = "Default" },
    .{ .x0 = 569, .y0 = 379, .x1 = 633, .y1 = 412, .texto = "Name" },
    .{ .x0 = 766, .y0 = 382, .x1 = 799, .y1 = 400, .texto = "No" },
    .{ .x0 = 810, .y0 = 386, .x1 = 876, .y1 = 400, .texto = "name" },
    .{ .x0 = 569, .y0 = 451, .x1 = 609, .y1 = 477, .texto = "Eye" },
    .{ .x0 = 617, .y0 = 450, .x1 = 686, .y1 = 477, .texto = "height" },
    .{ .x0 = 915, .y0 = 441, .x1 = 937, .y1 = 483, .texto = "'" },
    .{ .x0 = 569, .y0 = 519, .x1 = 639, .y1 = 539, .texto = "Mouth" },
    .{ .x0 = 647, .y0 = 518, .x1 = 716, .y1 = 545, .texto = "height" },
    .{ .x0 = 939, .y0 = 505, .x1 = 948, .y1 = 555, .texto = "[" },
    .{ .x0 = 955, .y0 = 509, .x1 = 966, .y1 = 551, .texto = "]" },
    .{ .x0 = 582, .y0 = 588, .x1 = 594, .y1 = 606, .texto = ">" },
    .{ .x0 = 617, .y0 = 587, .x1 = 676, .y1 = 607, .texto = "More" },
    .{ .x0 = 681, .y0 = 587, .x1 = 765, .y1 = 607, .texto = "tweaks" },
    .{ .x0 = 569, .y0 = 676, .x1 = 588, .y1 = 692, .texto = "IN" },
    .{ .x0 = 594, .y0 = 676, .x1 = 633, .y1 = 692, .texto = "THE" },
    .{ .x0 = 639, .y0 = 676, .x1 = 728, .y1 = 692, .texto = "PREVIEW" },
    .{ .x0 = 750, .y0 = 734, .x1 = 821, .y1 = 758, .texto = "Happy" },
    .{ .x0 = 894, .y0 = 732, .x1 = 995, .y1 = 758, .texto = "Laughing" },
    .{ .x0 = 597, .y0 = 812, .x1 = 672, .y1 = 836, .texto = "Asleep" },
    .{ .x0 = 744, .y0 = 810, .x1 = 805, .y1 = 836, .texto = "Dizzy" },
    .{ .x0 = 867, .y0 = 809, .x1 = 893, .y1 = 835, .texto = "O" },
    .{ .x0 = 906, .y0 = 812, .x1 = 989, .y1 = 830, .texto = "Inacall" },
    .{ .x0 = 1128, .y0 = 293, .x1 = 1186, .y1 = 313, .texto = "Save" },
    .{ .x0 = 1192, .y0 = 297, .x1 = 1219, .y1 = 313, .texto = "as" },
    .{ .x0 = 1223, .y0 = 292, .x1 = 1260, .y1 = 313, .texto = "file" },
    .{ .x0 = 1067, .y0 = 730, .x1 = 1155, .y1 = 762, .texto = "Startled" },
    .{ .x0 = 1227, .y0 = 734, .x1 = 1293, .y1 = 758, .texto = "Angry" },
    .{ .x0 = 1051, .y0 = 809, .x1 = 1077, .y1 = 835, .texto = "O" },
    .{ .x0 = 1090, .y0 = 812, .x1 = 1159, .y1 = 830, .texto = "Muted" },
    .{ .x0 = 1365, .y0 = 734, .x1 = 1407, .y1 = 752, .texto = "Sad" },
};

test "ocr: ordem de leitura de um pedaço — linha por linha, as fileiras de botões juntas, sem os desenhos" {
    const gpa = t.allocator;
    const txt = try ordenar(gpa, &painel);
    defer gpa.free(txt);
    try t.expectEqualStrings(
        \\CUSTOMIZE
        \\LOOK
        \\Default
        \\Terminal - Smile
        \\Random look Undo Default Save as file
        \\Name No name
        \\Eye height
        \\Mouth height
        \\> More tweaks
        \\IN THE PREVIEW
        \\Happy Laughing Startled Angry Sad
        \\Asleep Dizzy Inacall Muted
    , txt);
    // A ordem de chegada não muda nada.
    var rev = painel;
    std.mem.reverse(Palavra, &rev);
    const txt2 = try ordenar(gpa, &rev);
    defer gpa.free(txt2);
    try t.expectEqualStrings(txt, txt2);
    // O ponto do meio mais alto que o meio das palavras (minúsculas com perninha) fica na linha.
    const ponto = [_]Palavra{
        .{ .x0 = 0, .y0 = 105, .x1 = 60, .y1 = 123, .texto = "happy" },
        .{ .x0 = 66, .y0 = 110, .x1 = 70, .y1 = 112, .texto = "·" },
        .{ .x0 = 76, .y0 = 105, .x1 = 130, .y1 = 123, .texto = "grape" },
        .{ .x0 = 0, .y0 = 135, .x1 = 50, .y1 = 153, .texto = "next" },
    };
    const txt3 = try ordenar(gpa, &ponto);
    defer gpa.free(txt3);
    try t.expectEqualStrings("happy · grape\nnext", txt3);
    const vazio = try ordenar(gpa, &.{});
    defer gpa.free(vazio);
    try t.expectEqualStrings("", vazio);
}

test "ocr: ordem de leitura — duas colunas de verdade uma depois da outra, formulário linha por linha" {
    const gpa = t.allocator;
    // A lista da esquerda (uma linha a cada 20) e o conteúdo (a cada 23, a partir de 7): as
    // linhas às vezes caem na mesma altura, desencontradas.
    const colunas = [_]Palavra{
        .{ .x0 = 0, .y0 = 0, .x1 = 70, .y1 = 14, .texto = "Account" },
        .{ .x0 = 0, .y0 = 20, .x1 = 60, .y1 = 34, .texto = "Privacy" },
        .{ .x0 = 0, .y0 = 40, .x1 = 66, .y1 = 54, .texto = "Devices" },
        .{ .x0 = 0, .y0 = 60, .x1 = 50, .y1 = 74, .texto = "Voice" },
        .{ .x0 = 0, .y0 = 80, .x1 = 44, .y1 = 94, .texto = "Chat" },
        .{ .x0 = 0, .y0 = 100, .x1 = 80, .y1 = 114, .texto = "Network" },
        .{ .x0 = 200, .y0 = 7, .x1 = 300, .y1 = 21, .texto = "Customize" },
        .{ .x0 = 200, .y0 = 30, .x1 = 270, .y1 = 44, .texto = "Default" },
        .{ .x0 = 200, .y0 = 53, .x1 = 270, .y1 = 67, .texto = "Random" },
        .{ .x0 = 276, .y0 = 53, .x1 = 310, .y1 = 67, .texto = "look" },
        .{ .x0 = 200, .y0 = 76, .x1 = 250, .y1 = 90, .texto = "Name" },
        .{ .x0 = 200, .y0 = 99, .x1 = 240, .y1 = 113, .texto = "Eye" },
        .{ .x0 = 246, .y0 = 99, .x1 = 300, .y1 = 113, .texto = "height" },
    };
    const txt = try ordenar(gpa, &colunas);
    defer gpa.free(txt);
    try t.expectEqualStrings("Account\nPrivacy\nDevices\nVoice\nChat\nNetwork\nCustomize\nDefault\nRandom look\nName\nEye height", txt);
    // O mesmo corredor num formulário (cada rótulo com o valor na mesma altura): linha por linha.
    const form = [_]Palavra{
        .{ .x0 = 0, .y0 = 0, .x1 = 50, .y1 = 14, .texto = "Name" },
        .{ .x0 = 200, .y0 = 0, .x1 = 230, .y1 = 14, .texto = "No" },
        .{ .x0 = 236, .y0 = 0, .x1 = 280, .y1 = 14, .texto = "name" },
        .{ .x0 = 0, .y0 = 30, .x1 = 40, .y1 = 44, .texto = "Eye" },
        .{ .x0 = 46, .y0 = 30, .x1 = 100, .y1 = 44, .texto = "height" },
        .{ .x0 = 200, .y0 = 31, .x1 = 230, .y1 = 44, .texto = "low" },
        .{ .x0 = 0, .y0 = 60, .x1 = 60, .y1 = 74, .texto = "Mouth" },
        .{ .x0 = 66, .y0 = 60, .x1 = 120, .y1 = 74, .texto = "height" },
        .{ .x0 = 200, .y0 = 60, .x1 = 240, .y1 = 74, .texto = "high" },
    };
    const txt2 = try ordenar(gpa, &form);
    defer gpa.free(txt2);
    try t.expectEqualStrings("Name No name\nEye height low\nMouth height high", txt2);
}

test "ocr: ruído — a bolinha de opção sai, a letra O, o, 0 e Q de verdade ficam" {
    // A bolinha do "○ In a call": passa do topo das maiúsculas e desce da linha de base.
    const radio = [_]Palavra{
        .{ .x0 = 597, .y0 = 812, .x1 = 672, .y1 = 836, .texto = "Asleep" },
        .{ .x0 = 867, .y0 = 809, .x1 = 893, .y1 = 835, .texto = "QO" },
        .{ .x0 = 906, .y0 = 812, .x1 = 989, .y1 = 830, .texto = "Inacall" },
    };
    try t.expect(ruido(&radio, 1));
    try t.expect(!ruido(&radio, 0));
    // "O carro chegou": o O no topo das maiúsculas e no pé da linha.
    const artigo = [_]Palavra{
        .{ .x0 = 0, .y0 = 100, .x1 = 14, .y1 = 118, .texto = "O" },
        .{ .x0 = 22, .y0 = 105, .x1 = 70, .y1 = 118, .texto = "carro" },
        .{ .x0 = 78, .y0 = 100, .x1 = 140, .y1 = 123, .texto = "chegou" },
    };
    try t.expect(!ruido(&artigo, 0));
    // Sem palavra alta do lado (o topo é o das minúsculas): o pé na linha salva o O.
    try t.expect(!ruido(artigo[0..2], 0));
    const minuscula = [_]Palavra{
        .{ .x0 = 0, .y0 = 105, .x1 = 12, .y1 = 118, .texto = "o" },
        .{ .x0 = 20, .y0 = 105, .x1 = 70, .y1 = 118, .texto = "carro" },
    };
    try t.expect(!ruido(&minuscula, 0));
    const zero = [_]Palavra{
        .{ .x0 = 0, .y0 = 100, .x1 = 15, .y1 = 118, .texto = "0" },
        .{ .x0 = 20, .y0 = 105, .x1 = 130, .y1 = 123, .texto = "mensagens" },
    };
    try t.expect(!ruido(&zero, 0));
    // O Q desce da linha e passa do topo das minúsculas, mas não é bolinha.
    const q = [_]Palavra{
        .{ .x0 = 0, .y0 = 100, .x1 = 15, .y1 = 122, .texto = "Q" },
        .{ .x0 = 25, .y0 = 105, .x1 = 60, .y1 = 118, .texto = "e" },
        .{ .x0 = 70, .y0 = 105, .x1 = 120, .y1 = 118, .texto = "uma" },
    };
    try t.expect(!ruido(&q, 0));
    // Sozinha na linha: fica (não há com o que comparar).
    try t.expect(!ruido(radio[1..2], 0));
    // Pontuação do tamanho da letra fica; a alça do controle deslizante sai.
    const sinais = [_]Palavra{
        .{ .x0 = 0, .y0 = 451, .x1 = 40, .y1 = 477, .texto = "Eye" },
        .{ .x0 = 48, .y0 = 450, .x1 = 117, .y1 = 477, .texto = "height" },
        .{ .x0 = 125, .y0 = 448, .x1 = 133, .y1 = 478, .texto = "(" },
        .{ .x0 = 140, .y0 = 462, .x1 = 150, .y1 = 465, .texto = "—" },
        .{ .x0 = 300, .y0 = 441, .x1 = 322, .y1 = 483, .texto = "'" },
    };
    try t.expect(!ruido(&sinais, 2));
    try t.expect(!ruido(&sinais, 3));
    try t.expect(ruido(&sinais, 4));
}

test "ocr: ordem de leitura em hebraico e árabe — da direita para a esquerda" {
    const gpa = t.allocator;
    const he = [_]Palavra{
        .{ .x0 = 100, .y0 = 10, .x1 = 160, .y1 = 30, .texto = "עולם" },
        .{ .x0 = 200, .y0 = 11, .x1 = 260, .y1 = 30, .texto = "שלום" },
        .{ .x0 = 40, .y0 = 60, .x1 = 120, .y1 = 80, .texto = "مرحبا" },
        .{ .x0 = 140, .y0 = 60, .x1 = 200, .y1 = 80, .texto = "بك" },
    };
    const txt = try ordenar(gpa, &he);
    defer gpa.free(txt);
    try t.expectEqualStrings("שלום עולם\nبك مرحبا", txt);
}

test "ocr: idiomas instalados e a escolha pela interface" {
    try t.expectEqualStrings("por", langFromFile("por.traineddata").?);
    try t.expect(langFromFile("osd.traineddata") == null);
    try t.expect(langFromFile("leia-me.txt") == null);
    try t.expect(langFromFile(".traineddata") == null);
    try t.expectEqualStrings("chi_sim", tessCode("zh-CN").?);
    try t.expect(tessCode("xx") == null);
    var buf: [32]u8 = undefined;
    const all = [_][]const u8{ "deu", "eng", "por" };
    try t.expectEqualStrings("por+eng", pickLangs(&buf, &all, "pt"));
    try t.expectEqualStrings("eng", pickLangs(&buf, &all, "en"));
    try t.expectEqualStrings("eng", pickLangs(&buf, &all, "ja"));
    const only = [_][]const u8{"deu"};
    try t.expectEqualStrings("deu", pickLangs(&buf, &only, "pt"));
    try t.expectEqualStrings("", pickLangs(&buf, &.{}, "pt"));
}
