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

    pub fn deinit(g: *Grey, gpa: std.mem.Allocator) void {
        gpa.free(g.data);
        g.* = undefined;
    }
};

/// Imagens menores que isso (no lado maior) dobram de tamanho: letra de print de tela
/// reduzido fica pequena demais para o Tesseract.
pub const upscale_below: u32 = 1000;
/// Teto de pixels que vão para o Tesseract (o tempo cresce junto).
pub const max_pixels: u64 = 6_000_000;

fn lum(p: []const u8) f32 {
    const a = @as(f32, @floatFromInt(p[3])) / 255;
    const y = 0.299 * @as(f32, @floatFromInt(p[0])) + 0.587 * @as(f32, @floatFromInt(p[1])) + 0.114 * @as(f32, @floatFromInt(p[2]));
    // Transparente vira o fundo branco (print com fundo transparente: letra escura no branco).
    return y * a + 255 * (1 - a);
}

/// RGBA (w×h) em tons de cinza, com o tamanho que o Tesseract lê melhor: dobrada se é
/// pequena, reduzida se passa de `max_pixels`.
pub fn toGrey(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32) !Grey {
    if (w == 0 or h == 0 or rgba.len < @as(usize, w) * h * 4) return error.Empty;
    const px = @as(u64, w) * h;
    var scale: f32 = 1;
    if (@max(w, h) < upscale_below and px * 4 <= max_pixels) scale = 2;
    if (px > max_pixels) scale = @sqrt(@as(f32, @floatFromInt(max_pixels)) / @as(f32, @floatFromInt(px)));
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
    return .{ .data = out, .w = ow, .h = oh };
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
