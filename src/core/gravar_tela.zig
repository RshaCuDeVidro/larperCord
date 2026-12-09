//! O gravador de tela da documentação (LARPER_RECORD): o roteiro de uma cena
//! (app_cena.zig) liga com `grava` e desliga com `para`, e cada quadro desenhado no meio
//! pode virar uma imagem. O que é puro: o estado, que quadros vão para o disco, o recorte e
//! os nomes.
//!
//! O app desenha no ritmo que der (fora da tela, sem GPU, salvando PNG), então o tempo não
//! é fixo: o quadro sai quando já passou 1/fps do anterior, e cada um vai para
//! `tempos.txt` com quanto tempo depois do primeiro foi desenhado. tools/gravar_novidades.sh
//! usa esses tempos para a duração de cada quadro no WebP, e o clipe anda na velocidade de
//! verdade mesmo numa máquina lenta.
const std = @import("std");

pub const Recorte = struct { x: f32, y: f32, w: f32, h: f32 };

pub const Estado = enum { esperando, gravando, acabou };

pub const Gravador = struct {
    estado: Estado = .esperando,
    /// Quadros por segundo no máximo (o WebP sai com 15 a 20).
    fps: u32 = 20,
    /// Teto de quadros de uma gravação (um roteiro que esqueceu o `para`).
    max: u32 = 400,
    /// Quadros salvos até agora.
    n: u32 = 0,
    inicio_ms: i64 = 0,
    ultimo_ms: i64 = 0,
    recorte: ?Recorte = null,

    /// `grava`: começa agora (de novo, se já tinha acabado: continua a numeração).
    pub fn comecar(g: *Gravador, agora_ms: i64, recorte: ?Recorte) void {
        if (g.estado == .gravando) return;
        g.estado = .gravando;
        g.recorte = recorte;
        if (g.n == 0) g.inicio_ms = agora_ms;
        g.ultimo_ms = std.math.minInt(i64);
    }

    /// `para`.
    pub fn parar(g: *Gravador) void {
        if (g.estado == .gravando) g.estado = .acabou;
    }

    /// Este quadro vai para o disco? Só gravando, e no máximo `fps` por segundo.
    pub fn quer(g: *const Gravador, agora_ms: i64) bool {
        if (g.estado != .gravando) return false;
        if (g.ultimo_ms == std.math.minInt(i64)) return true;
        const passo: i64 = @divTrunc(1000, @max(g.fps, 1));
        return agora_ms - g.ultimo_ms >= passo;
    }

    /// O quadro foi salvo: devolve o tempo dele (ms desde o primeiro), para `tempos.txt`.
    /// No teto, a gravação acaba sozinha.
    pub fn salvou(g: *Gravador, agora_ms: i64) i64 {
        g.ultimo_ms = agora_ms;
        g.n += 1;
        if (g.n >= g.max) g.estado = .acabou;
        return agora_ms - g.inicio_ms;
    }
};

/// "x,y,w,h" (pontos da interface, como as marcas do QA). Vazio: a janela inteira.
pub fn recorteDe(s: []const u8) ?Recorte {
    if (s.len == 0) return null;
    var it = std.mem.splitScalar(u8, s, ',');
    var v: [4]f32 = undefined;
    for (&v) |*x| x.* = std.fmt.parseFloat(f32, std.mem.trim(u8, it.next() orelse return null, " ")) catch return null;
    if (it.next() != null or v[2] < 8 or v[3] < 8 or v[0] < 0 or v[1] < 0) return null;
    return .{ .x = v[0], .y = v[1], .w = v[2], .h = v[3] };
}

/// O recorte em pixels inteiros da imagem (`escala`: pixels por ponto), dentro de
/// `largura`×`altura`; pares, que o codificador de vídeo prefere.
pub fn emPixels(r: Recorte, escala: f32, largura: i32, altura: i32) [4]i32 {
    const x: i32 = @intFromFloat(@max(0, @round(r.x * escala)));
    const y: i32 = @intFromFloat(@max(0, @round(r.y * escala)));
    var w: i32 = @intFromFloat(@round(r.w * escala));
    var h: i32 = @intFromFloat(@round(r.h * escala));
    w = @min(w, largura - x);
    h = @min(h, altura - y);
    return .{ x, y, w & ~@as(i32, 1), h & ~@as(i32, 1) };
}

/// O arquivo do quadro `n`: BMP, sem compressão (salvar não atrasa o quadro seguinte; quem
/// comprime é o WebP no fim).
pub fn nomeQuadro(buf: []u8, n: u32) []const u8 {
    return std.fmt.bufPrint(buf, "{d:0>4}.bmp", .{n}) catch "";
}

/// Uma linha de `tempos.txt`: "0007.bmp 350".
pub fn linhaTempo(buf: []u8, n: u32, ms: i64) []const u8 {
    var nb: [16]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s} {d}\n", .{ nomeQuadro(&nb, n), ms }) catch "";
}

const t = std.testing;

test "gravador de tela: estado, ritmo e teto" {
    var g: Gravador = .{ .fps = 20, .max = 3 };
    // Antes do `grava`, nada vai para o disco.
    try t.expect(!g.quer(0));
    g.comecar(1000, null);
    try t.expectEqual(Estado.gravando, g.estado);
    try t.expect(g.quer(1000));
    try t.expectEqual(@as(i64, 0), g.salvou(1000));
    // 20 por segundo: 50 ms entre um e outro.
    try t.expect(!g.quer(1030));
    try t.expect(g.quer(1050));
    try t.expectEqual(@as(i64, 60), g.salvou(1060));
    // `grava` de novo no meio não reinicia nada.
    g.comecar(1070, .{ .x = 1, .y = 1, .w = 10, .h = 10 });
    try t.expect(g.recorte == null);
    try t.expectEqual(@as(i64, 120), g.salvou(1120));
    // No teto acaba sozinho.
    try t.expectEqual(Estado.acabou, g.estado);
    try t.expect(!g.quer(5000));
}

test "gravador de tela: parar e continuar" {
    var g: Gravador = .{ .fps = 10 };
    g.parar();
    try t.expectEqual(Estado.esperando, g.estado);
    g.comecar(0, null);
    _ = g.salvou(0);
    g.parar();
    try t.expectEqual(Estado.acabou, g.estado);
    try t.expect(!g.quer(1000));
    // Um segundo `grava` continua a numeração e o relógio do primeiro.
    g.comecar(2000, null);
    try t.expect(g.quer(2000));
    try t.expectEqual(@as(i64, 2000), g.salvou(2000));
    try t.expectEqual(@as(u32, 2), g.n);
}

test "gravador de tela: recorte" {
    const r = recorteDe("10, 20,640,400").?;
    try t.expectEqual(@as(f32, 640), r.w);
    try t.expect(recorteDe("") == null);
    try t.expect(recorteDe("1,2,3") == null);
    try t.expect(recorteDe("1,2,3,4,5") == null);
    try t.expect(recorteDe("0,0,4,400") == null);
    try t.expect(recorteDe("a,0,40,40") == null);
    // Em pixels: escala 1,5, dentro da imagem, par.
    const p = emPixels(.{ .x = 10, .y = 10, .w = 101, .h = 1000 }, 1.5, 1920, 1200);
    try t.expectEqual([4]i32{ 15, 15, 152, 1184 }, p);
    var b: [32]u8 = undefined;
    try t.expectEqualStrings("0007.bmp 350\n", linhaTempo(&b, 7, 350));
}
