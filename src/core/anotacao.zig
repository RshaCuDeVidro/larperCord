//! O que o editor de imagem da bandeja (ui/editor_imagem.zig) guarda enquanto está
//! aberto: o corte, os pedaços escondidos, as anotações (caneta, marca-texto, seta,
//! retângulo, elipse e texto, cada uma um objeto que dá para mover e apagar até o Pronto),
//! os giros, e o que Desfazer e Refazer voltam.
//!
//! As anotações ficam em pixels da imagem inteira (já girada), não da tela: no Pronto
//! cada uma é desenhada no tamanho de verdade do arquivo que sai (core/desenho.zig), por
//! cima dos pedaços escondidos, como aparece na tela.
//!
//! Cada passo da história troca um pedaço do estado com o que ele guarda: fazer, desfazer
//! e refazer são a mesma troca, e quem guarda a memória de um objeto (o documento ou o
//! passo) fica sempre claro.
const std = @import("std");
const ie = @import("imagem_edicao.zig");
const dw = @import("desenho.zig");

pub const P = dw.P;
pub const Cor = dw.Cor;
pub const Ret = ie.Ret;

pub const Tipo = enum { caneta, marca_texto, seta, retangulo, elipse, texto };

/// O alfa do marca-texto e o do preenchimento das formas (a cor da paleta vai com eles).
pub const alfa_marca: u8 = 102;
pub const alfa_cheio: u8 = 77;

pub const Objeto = struct {
    tipo: Tipo,
    cor: Cor = .{ 0, 0, 0, 255 },
    /// A espessura do traço, em pixels da imagem.
    esp: f32 = 4,
    /// Qual das espessuras (ou dos tamanhos de texto) da barra: para ela mostrar a do
    /// objeto escolhido.
    nivel: u2 = 1,
    /// Retângulo e elipse com o miolo pintado (translúcido).
    cheio: bool = false,
    /// Seta: de `a` até `b`; retângulo e elipse: os dois cantos; texto: o canto de cima à
    /// esquerda.
    a: P = .{},
    b: P = .{},
    /// Caneta e marca-texto: o caminho (do objeto).
    pts: []P = &.{},
    /// Texto (do objeto), o tamanho da letra e o fundo.
    texto: []u8 = &.{},
    tam: f32 = 0,
    estilo: dw.EstiloTexto = .contorno,
    /// A largura e a altura do texto em pixels da imagem (medidas na tela, ver
    /// ui/editor_imagem.zig): para clicar nele e para ele girar em volta do meio.
    caixa: P = .{},

    pub fn deinit(o: *Objeto, gpa: std.mem.Allocator) void {
        if (o.pts.len > 0) gpa.free(o.pts);
        if (o.texto.len > 0) gpa.free(o.texto);
        o.pts = &.{};
        o.texto = &.{};
    }

    pub fn clonar(o: Objeto, gpa: std.mem.Allocator) !Objeto {
        var n = o;
        n.pts = if (o.pts.len > 0) try gpa.dupe(P, o.pts) else &.{};
        errdefer if (n.pts.len > 0) gpa.free(n.pts);
        n.texto = if (o.texto.len > 0) try gpa.dupe(u8, o.texto) else &.{};
        return n;
    }

    pub fn mover(o: *Objeto, dx: f32, dy: f32) void {
        const d: P = .{ .x = dx, .y = dy };
        o.a = o.a.mais(d);
        o.b = o.b.mais(d);
        for (o.pts) |*p| p.* = p.mais(d);
    }

    /// A caixa (x0, y0, x1, y1) com a espessura do traço e a ponta da seta.
    pub fn limites(o: *const Objeto) [4]f32 {
        var b: [4]f32 = .{ std.math.inf(f32), std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
        switch (o.tipo) {
            .caneta, .marca_texto => for (o.pts) |p| incluir(&b, p),
            .texto => {
                incluir(&b, o.a);
                incluir(&b, o.a.mais(o.caixa));
                return b;
            },
            .seta => {
                incluir(&b, o.a);
                for (dw.pontaSeta(o.a, o.b, o.esp).tri) |p| incluir(&b, p);
            },
            .retangulo, .elipse => {
                incluir(&b, o.a);
                incluir(&b, o.b);
            },
        }
        const m = o.esp / 2;
        return .{ b[0] - m, b[1] - m, b[2] + m, b[3] + m };
    }

    /// A distância de `p` ao objeto (0 dentro de um texto ou de uma forma cheia).
    pub fn distancia(o: *const Objeto, p: P) f32 {
        const meia = o.esp / 2;
        switch (o.tipo) {
            .caneta, .marca_texto => return @max(0, dw.distLinha(p, o.pts, false) - meia),
            .seta => {
                const s = dw.pontaSeta(o.a, o.b, o.esp);
                if (dw.dentroPoligono(p, &s.tri)) return 0;
                return @max(0, dw.distSegmento(p, o.a, o.b) - meia);
            },
            .texto => {
                const x1 = o.a.x + o.caixa.x;
                const y1 = o.a.y + o.caixa.y;
                const dx = @max(o.a.x - p.x, 0, p.x - x1);
                const dy = @max(o.a.y - p.y, 0, p.y - y1);
                return @sqrt(dx * dx + dy * dy);
            },
            .retangulo => {
                const x0 = @min(o.a.x, o.b.x);
                const y0 = @min(o.a.y, o.b.y);
                const x1 = @max(o.a.x, o.b.x);
                const y1 = @max(o.a.y, o.b.y);
                const dentro = p.x >= x0 and p.x <= x1 and p.y >= y0 and p.y <= y1;
                if (dentro and o.cheio) return 0;
                const cantos = [_]P{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } };
                return @max(0, dw.distLinha(p, &cantos, true) - meia);
            },
            .elipse => {
                const c: P = .{ .x = (o.a.x + o.b.x) / 2, .y = (o.a.y + o.b.y) / 2 };
                const rx = @max(@abs(o.b.x - o.a.x) / 2, 0.5);
                const ry = @max(@abs(o.b.y - o.a.y) / 2, 0.5);
                const nx = (p.x - c.x) / rx;
                const ny = (p.y - c.y) / ry;
                const v = nx * nx + ny * ny;
                if (v <= 1 and o.cheio) return 0;
                // A distância até a borda, aproximada: o raio na direção do ponto.
                const r = @sqrt(v);
                const lado = @min(rx, ry) + (@max(rx, ry) - @min(rx, ry)) * @abs(if (rx > ry) nx else ny) / @max(r, 1e-6);
                return @max(0, @abs(r - 1) * lado - meia);
            },
        }
    }

    /// O objeto depois de girar ou espelhar a imagem (`iw`×`ih` antes do giro). O texto
    /// continua de pé: gira o meio dele.
    pub fn girar(o: *Objeto, g: ie.Giro, iw: f32, ih: f32) void {
        if (o.tipo == .texto) {
            const c = girarPonto(o.a.mais(o.caixa.vezes(0.5)), g, iw, ih);
            o.a = c.menos(o.caixa.vezes(0.5));
            return;
        }
        o.a = girarPonto(o.a, g, iw, ih);
        o.b = girarPonto(o.b, g, iw, ih);
        for (o.pts) |*p| p.* = girarPonto(p.*, g, iw, ih);
    }

    /// Desenha o objeto em `img`, que mostra a imagem a partir do ponto (`ox`, `oy`) (o
    /// canto do corte). O texto fica com quem tem a fonte (`desenho.escrever`).
    pub fn rasterizar(o: *const Objeto, gpa: std.mem.Allocator, img: dw.Imagem, ox: f32, oy: f32) !void {
        const d: P = .{ .x = -ox, .y = -oy };
        switch (o.tipo) {
            .texto => {},
            .caneta, .marca_texto => {
                const pts = try gpa.alloc(P, o.pts.len);
                defer gpa.free(pts);
                for (pts, o.pts) |*q, p| q.* = p.mais(d);
                const marca = o.tipo == .marca_texto;
                const cor: Cor = if (marca) .{ o.cor[0], o.cor[1], o.cor[2], alfa_marca } else o.cor;
                // O marca-texto tem as pontas retas, como na tela (lá as redondas passariam a
                // cor translúcida duas vezes).
                try dw.pintar(gpa, img, &.{.{ .traco = .{ .pts = pts, .esp = o.esp, .retas = marca } }}, cor);
            },
            .seta => {
                const a = o.a.mais(d);
                const b = o.b.mais(d);
                const s = dw.pontaSeta(a, b, o.esp);
                try dw.pintar(gpa, img, &.{ .{ .traco = .{ .pts = &.{ a, s.base }, .esp = o.esp } }, .{ .poligono = &s.tri } }, o.cor);
            },
            .retangulo => {
                const a = o.a.mais(d);
                const b = o.b.mais(d);
                if (o.cheio) try dw.pintar(gpa, img, &.{.{ .retangulo = .{ .a = a, .b = b } }}, .{ o.cor[0], o.cor[1], o.cor[2], alfa_cheio });
                try dw.pintar(gpa, img, &.{.{ .retangulo = .{ .a = a, .b = b, .esp = o.esp } }}, o.cor);
            },
            .elipse => {
                const c = o.a.mais(o.b).vezes(0.5).mais(d);
                const rx = @abs(o.b.x - o.a.x) / 2;
                const ry = @abs(o.b.y - o.a.y) / 2;
                if (o.cheio) try dw.pintar(gpa, img, &.{.{ .elipse = .{ .c = c, .rx = rx, .ry = ry } }}, .{ o.cor[0], o.cor[1], o.cor[2], alfa_cheio });
                const pts = try gpa.alloc(P, dw.ladosElipse(rx, ry));
                defer gpa.free(pts);
                try dw.pintar(gpa, img, &.{.{ .traco = .{ .pts = dw.pontosElipse(c, rx, ry, pts), .esp = o.esp, .fechado = true } }}, o.cor);
            },
        }
    }
};

fn incluir(b: *[4]f32, p: P) void {
    b[0] = @min(b[0], p.x);
    b[1] = @min(b[1], p.y);
    b[2] = @max(b[2], p.x);
    b[3] = @max(b[3], p.y);
}

/// O ponto depois do giro de uma imagem `iw`×`ih` (as medidas de antes), em coordenadas
/// contínuas (o canto de um pixel, não o meio): bate com `Ret.girado`.
pub fn girarPonto(p: P, g: ie.Giro, iw: f32, ih: f32) P {
    return switch (g) {
        .direita => .{ .x = ih - p.y, .y = p.x },
        .esquerda => .{ .x = p.y, .y = iw - p.x },
        .horizontal => .{ .x = iw - p.x, .y = p.y },
        .vertical => .{ .x = p.x, .y = ih - p.y },
    };
}

// --- O documento e a história ---------------------------------------------------------

/// O que Recomeçar troca de uma vez.
pub const Estado = struct {
    corte: Ret,
    pos: ie.Posicao,
    areas: std.ArrayList(ie.Area),
    objs: std.ArrayList(Objeto),
};

/// Um passo da história. Aplicar troca o estado com o que o passo guarda; aplicar de
/// novo desfaz.
pub const Passo = union(enum) {
    /// O outro corte.
    corte: Ret,
    /// Um pedaço escondido na posição `i`: `no_doc` diz onde ele está agora.
    area: struct { i: usize, area: ie.Area, no_doc: bool },
    /// Um objeto na posição `i` (novo ou apagado), com o mesmo `no_doc`.
    objeto: struct { i: usize, obj: Objeto, no_doc: bool },
    /// Mover o objeto `i`.
    mover: struct { i: usize, dx: f32, dy: f32 },
    /// O objeto `i` como era (ou como vai ficar): cor, espessura, texto.
    trocar: struct { i: usize, obj: Objeto },
    giro: ie.Giro,
    recomeco: Estado,

    /// Solta o que só o passo guarda.
    fn deinit(p: *Passo, gpa: std.mem.Allocator) void {
        switch (p.*) {
            .objeto => |*o| if (!o.no_doc) o.obj.deinit(gpa),
            .trocar => |*t| t.obj.deinit(gpa),
            .recomeco => |*e| {
                for (e.objs.items) |*o| o.deinit(gpa);
                e.objs.deinit(gpa);
                e.areas.deinit(gpa);
            },
            else => {},
        }
    }
};

/// Quantos passos a história guarda (os mais velhos saem).
pub const max_passos = 500;

pub const Documento = struct {
    /// A imagem de pé, antes dos giros.
    w0: u32,
    h0: u32,
    pos: ie.Posicao = .{},
    corte: Ret,
    areas: std.ArrayList(ie.Area) = .empty,
    objs: std.ArrayList(Objeto) = .empty,
    feitos: std.ArrayList(Passo) = .empty,
    desfeitos: std.ArrayList(Passo) = .empty,
    /// Muda quando a imagem por baixo das anotações muda (um pedaço escondido ou um
    /// giro): quem mostra refaz a prévia.
    versao: u32 = 0,

    pub fn init(w: u32, h: u32) Documento {
        return .{ .w0 = w, .h0 = h, .corte = .{ .w = w, .h = h } };
    }

    pub fn deinit(d: *Documento, gpa: std.mem.Allocator) void {
        for (d.objs.items) |*o| o.deinit(gpa);
        d.objs.deinit(gpa);
        d.areas.deinit(gpa);
        limpar(&d.feitos, gpa);
        limpar(&d.desfeitos, gpa);
        d.feitos.deinit(gpa);
        d.desfeitos.deinit(gpa);
    }

    fn limpar(l: *std.ArrayList(Passo), gpa: std.mem.Allocator) void {
        for (l.items) |*p| p.deinit(gpa);
        l.clearRetainingCapacity();
    }

    /// As medidas depois dos giros.
    pub fn dims(d: *const Documento) [2]u32 {
        return ie.tamanhoOrientado(d.w0, d.h0, d.pos.exif());
    }

    pub fn inteira(d: *const Documento) Ret {
        const w, const h = d.dims();
        return .{ .w = w, .h = h };
    }

    /// Algo muda no arquivo que sai.
    pub fn mudou(d: *const Documento) bool {
        return !d.corte.eql(d.inteira()) or d.areas.items.len > 0 or d.objs.items.len > 0 or !d.pos.eql(.{});
    }

    pub fn podeDesfazer(d: *const Documento) bool {
        return d.feitos.items.len > 0;
    }
    pub fn podeRefazer(d: *const Documento) bool {
        return d.desfeitos.items.len > 0;
    }

    /// Aplica o passo e guarda na história; o que dava para refazer sai. Sem memória, nada
    /// muda (e o que o passo trazia é solto).
    pub fn fazer(d: *Documento, gpa: std.mem.Allocator, passo: Passo) !void {
        var p = passo;
        d.feitos.ensureUnusedCapacity(gpa, 1) catch |err| {
            p.deinit(gpa);
            return err;
        };
        d.aplicar(gpa, &p) catch |err| {
            p.deinit(gpa);
            return err;
        };
        if (d.feitos.items.len >= max_passos) {
            var velho = d.feitos.orderedRemove(0);
            velho.deinit(gpa);
        }
        d.feitos.appendAssumeCapacity(p);
        limpar(&d.desfeitos, gpa);
    }

    pub fn desfazer(d: *Documento, gpa: std.mem.Allocator) !bool {
        return d.passar(gpa, &d.feitos, &d.desfeitos);
    }

    pub fn refazer(d: *Documento, gpa: std.mem.Allocator) !bool {
        return d.passar(gpa, &d.desfeitos, &d.feitos);
    }

    fn passar(d: *Documento, gpa: std.mem.Allocator, de: *std.ArrayList(Passo), para: *std.ArrayList(Passo)) !bool {
        if (de.items.len == 0) return false;
        try para.ensureUnusedCapacity(gpa, 1);
        const p = &de.items[de.items.len - 1];
        try d.aplicar(gpa, p);
        para.appendAssumeCapacity(de.pop().?);
        return true;
    }

    /// A troca de cada passo, e depois o corte e os pedaços presos na imagem de agora
    /// (`prender`). Só falha antes de mudar qualquer coisa.
    fn aplicar(d: *Documento, gpa: std.mem.Allocator, p: *Passo) !void {
        try d.trocarPasso(gpa, p);
        d.prender();
    }

    /// O corte e os pedaços escondidos dentro da imagem, nas medidas de agora (um corte
    /// vazio vira a imagem inteira). Tudo o que muda o documento passa por aqui
    /// (`aplicar`), e o Pronto também, antes de recortar: um corte que sobrasse para fora
    /// (o de antes de um giro desfeito no meio de um arrasto) faria o recorte ler além da
    /// imagem.
    pub fn prender(d: *Documento) void {
        const tudo = d.inteira();
        d.corte = d.corte.dentro(tudo);
        if (d.corte.w == 0 or d.corte.h == 0) d.corte = tudo;
        for (d.areas.items) |*a| a.r = a.r.dentro(tudo);
    }

    fn trocarPasso(d: *Documento, gpa: std.mem.Allocator, p: *Passo) !void {
        switch (p.*) {
            .corte => |*r| std.mem.swap(Ret, &d.corte, r),
            .area => |*a| {
                if (a.no_doc) {
                    a.area = d.areas.orderedRemove(a.i);
                } else try d.areas.insert(gpa, a.i, a.area);
                a.no_doc = !a.no_doc;
                d.versao +%= 1;
            },
            .objeto => |*o| {
                if (o.no_doc) {
                    o.obj = d.objs.orderedRemove(o.i);
                } else try d.objs.insert(gpa, o.i, o.obj);
                o.no_doc = !o.no_doc;
            },
            .mover => |*m| {
                d.objs.items[m.i].mover(m.dx, m.dy);
                m.dx = -m.dx;
                m.dy = -m.dy;
            },
            .trocar => |*t| std.mem.swap(Objeto, &d.objs.items[t.i], &t.obj),
            .giro => |*g| {
                d.girarTudo(g.*);
                g.* = g.inverso();
                d.versao +%= 1;
            },
            .recomeco => |*e| {
                std.mem.swap(Ret, &d.corte, &e.corte);
                std.mem.swap(ie.Posicao, &d.pos, &e.pos);
                std.mem.swap(std.ArrayList(ie.Area), &d.areas, &e.areas);
                std.mem.swap(std.ArrayList(Objeto), &d.objs, &e.objs);
                d.versao +%= 1;
            },
        }
    }

    fn girarTudo(d: *Documento, g: ie.Giro) void {
        const w, const h = d.dims();
        d.corte = d.corte.girado(g, w, h);
        for (d.areas.items) |*a| a.r = a.r.girado(g, w, h);
        for (d.objs.items) |*o| o.girar(g, @floatFromInt(w), @floatFromInt(h));
        d.pos = d.pos.aplicar(g);
    }

    // Os passos prontos.

    /// O pedaço `a`, na parte dele que cai na imagem (fora dela, nada).
    pub fn esconder(d: *Documento, gpa: std.mem.Allocator, a: ie.Area) !void {
        var b = a;
        b.r = a.r.dentro(d.inteira());
        if (b.r.w == 0 or b.r.h == 0) return;
        try d.fazer(gpa, .{ .area = .{ .i = d.areas.items.len, .area = b, .no_doc = false } });
    }

    /// O objeto (com a memória dele) entra por cima de todos; devolve onde ficou.
    pub fn novo(d: *Documento, gpa: std.mem.Allocator, o: Objeto) !usize {
        const i = d.objs.items.len;
        try d.fazer(gpa, .{ .objeto = .{ .i = i, .obj = o, .no_doc = false } });
        return i;
    }

    pub fn apagar(d: *Documento, gpa: std.mem.Allocator, i: usize) !void {
        try d.fazer(gpa, .{ .objeto = .{ .i = i, .obj = undefined, .no_doc = true } });
    }

    pub fn mover(d: *Documento, gpa: std.mem.Allocator, i: usize, dx: f32, dy: f32) !void {
        try d.fazer(gpa, .{ .mover = .{ .i = i, .dx = dx, .dy = dy } });
    }

    /// O objeto `i` passa a ser `o` (a memória de `o` fica com o documento).
    pub fn trocar(d: *Documento, gpa: std.mem.Allocator, i: usize, o: Objeto) !void {
        try d.fazer(gpa, .{ .trocar = .{ .i = i, .obj = o } });
    }

    /// O corte passa a ser a parte de `r` que cai na imagem.
    pub fn cortar(d: *Documento, gpa: std.mem.Allocator, r: Ret) !void {
        const p = r.dentro(d.inteira());
        if (p.w == 0 or p.h == 0 or p.eql(d.corte)) return;
        try d.fazer(gpa, .{ .corte = p });
    }

    pub fn girar(d: *Documento, gpa: std.mem.Allocator, g: ie.Giro) !void {
        try d.fazer(gpa, .{ .giro = g });
    }

    /// Volta à imagem de pé e inteira, sem nada: dá para desfazer.
    pub fn recomecar(d: *Documento, gpa: std.mem.Allocator) !void {
        if (!d.mudou()) return;
        try d.fazer(gpa, .{ .recomeco = .{ .corte = .{ .w = d.w0, .h = d.h0 }, .pos = .{}, .areas = .empty, .objs = .empty } });
    }

    /// O objeto de cima que fica a até `tol` de `p`.
    pub fn objetoEm(d: *const Documento, p: P, tol: f32) ?usize {
        var i = d.objs.items.len;
        while (i > 0) {
            i -= 1;
            if (d.objs.items[i].distancia(p) <= tol) return i;
        }
        return null;
    }
};

// --- Testes ------------------------------------------------------------------------

const testing = std.testing;

fn seta(a: P, b: P) Objeto {
    return .{ .tipo = .seta, .a = a, .b = b, .esp = 4, .cor = .{ 255, 0, 0, 255 } };
}

test "anotacao: fazer, desfazer e refazer novos, movidos, trocados e apagados" {
    const gpa = testing.allocator;
    var d = Documento.init(100, 50);
    defer d.deinit(gpa);
    try testing.expect(!d.mudou() and !d.podeDesfazer());
    const pts = try gpa.dupe(P, &.{ .{ .x = 1, .y = 1 }, .{ .x = 9, .y = 9 } });
    _ = try d.novo(gpa, .{ .tipo = .caneta, .pts = pts, .esp = 2 });
    _ = try d.novo(gpa, seta(.{ .x = 10, .y = 10 }, .{ .x = 50, .y = 10 }));
    try testing.expectEqual(@as(usize, 2), d.objs.items.len);
    try d.mover(gpa, 1, 5, 7);
    try testing.expectEqual(@as(f32, 15), d.objs.items[1].a.x);
    try testing.expectEqual(@as(f32, 17), d.objs.items[1].b.y);
    var azul = d.objs.items[1];
    azul.cor = .{ 0, 0, 255, 255 };
    try d.trocar(gpa, 1, azul);
    try d.apagar(gpa, 0);
    try testing.expectEqual(@as(usize, 1), d.objs.items.len);
    try testing.expectEqual(Tipo.seta, d.objs.items[0].tipo);
    // Desfaz tudo, na ordem contrária.
    try testing.expect(try d.desfazer(gpa));
    try testing.expectEqual(@as(usize, 2), d.objs.items.len);
    try testing.expectEqual(@as(f32, 9), d.objs.items[0].pts[1].x);
    try testing.expect(try d.desfazer(gpa));
    try testing.expectEqual(@as(u8, 255), d.objs.items[1].cor[0]);
    try testing.expect(try d.desfazer(gpa));
    try testing.expectEqual(@as(f32, 10), d.objs.items[1].a.x);
    try testing.expect(try d.desfazer(gpa));
    try testing.expect(try d.desfazer(gpa));
    try testing.expectEqual(@as(usize, 0), d.objs.items.len);
    try testing.expect(!try d.desfazer(gpa));
    try testing.expect(!d.mudou());
    // E refaz até o fim.
    for (0..5) |_| try testing.expect(try d.refazer(gpa));
    try testing.expect(!try d.refazer(gpa));
    try testing.expectEqual(@as(usize, 1), d.objs.items.len);
    try testing.expectEqual(@as(u8, 255), d.objs.items[0].cor[2]);
    try testing.expectEqual(@as(f32, 15), d.objs.items[0].a.x);
    // Desfazer dois e fazer outra coisa: o que dava para refazer sai (e a memória dele).
    _ = try d.desfazer(gpa);
    _ = try d.desfazer(gpa);
    try testing.expect(d.podeRefazer());
    _ = try d.novo(gpa, seta(.{}, .{ .x = 3, .y = 3 }));
    try testing.expect(!d.podeRefazer());
    try testing.expectEqual(@as(usize, 3), d.objs.items.len);
}

test "anotacao: pedaços escondidos, corte e recomeçar entram na história" {
    const gpa = testing.allocator;
    var d = Documento.init(80, 60);
    defer d.deinit(gpa);
    const v0 = d.versao;
    try d.esconder(gpa, .{ .r = .{ .x = 1, .y = 1, .w = 10, .h = 10 }, .modo = .desfoque, .bloco = 4 });
    try testing.expect(d.versao != v0);
    try d.cortar(gpa, .{ .x = 5, .y = 5, .w = 20, .h = 20 });
    _ = try d.novo(gpa, seta(.{}, .{ .x = 9, .y = 9 }));
    try d.recomecar(gpa);
    try testing.expect(!d.mudou());
    try testing.expectEqual(@as(usize, 0), d.areas.items.len);
    try testing.expect(try d.desfazer(gpa));
    try testing.expectEqual(@as(usize, 1), d.areas.items.len);
    try testing.expectEqual(@as(usize, 1), d.objs.items.len);
    try testing.expectEqual(@as(u32, 20), d.corte.w);
    _ = try d.desfazer(gpa);
    _ = try d.desfazer(gpa);
    try testing.expect(d.corte.eql(d.inteira()));
    _ = try d.desfazer(gpa);
    try testing.expectEqual(@as(usize, 0), d.areas.items.len);
    try testing.expect(!d.mudou());
    // Refazer o recomeço solta de novo o que ele levou (o teste confere a memória).
    for (0..4) |_| _ = try d.refazer(gpa);
    try testing.expect(!d.mudou());
    try testing.expect(d.podeDesfazer());
}

test "anotacao: girar leva o corte, os pedaços e os objetos junto, e desfazer volta" {
    const gpa = testing.allocator;
    var d = Documento.init(100, 40);
    defer d.deinit(gpa);
    try d.cortar(gpa, .{ .x = 10, .y = 5, .w = 30, .h = 20 });
    try d.esconder(gpa, .{ .r = .{ .x = 0, .y = 0, .w = 10, .h = 4 }, .modo = .tarja });
    _ = try d.novo(gpa, seta(.{ .x = 0, .y = 0 }, .{ .x = 100, .y = 40 }));
    _ = try d.novo(gpa, .{ .tipo = .texto, .a = .{ .x = 10, .y = 10 }, .caixa = .{ .x = 20, .y = 6 } });
    try d.girar(gpa, .direita);
    try testing.expectEqual([2]u32{ 40, 100 }, d.dims());
    // O corte de (10, 5) 30×20 girado para a direita numa imagem 100×40.
    try testing.expect(d.corte.eql(.{ .x = 15, .y = 10, .w = 20, .h = 30 }));
    try testing.expect(d.areas.items[0].r.eql(.{ .x = 36, .y = 0, .w = 4, .h = 10 }));
    try testing.expectEqual(P{ .x = 40, .y = 0 }, d.objs.items[0].a);
    try testing.expectEqual(P{ .x = 0, .y = 100 }, d.objs.items[0].b);
    // O texto continua de pé, com o meio no lugar girado: (20, 13) → (27, 20).
    try testing.expectEqual(P{ .x = 17, .y = 17 }, d.objs.items[1].a);
    try d.girar(gpa, .horizontal);
    try d.girar(gpa, .vertical);
    try d.girar(gpa, .esquerda);
    try testing.expect(d.pos.eql((ie.Posicao{}).aplicar(.vertical).aplicar(.horizontal)));
    for (0..4) |_| _ = try d.desfazer(gpa);
    try testing.expect(d.pos.eql(.{}));
    try testing.expect(d.corte.eql(.{ .x = 10, .y = 5, .w = 30, .h = 20 }));
    try testing.expect(d.areas.items[0].r.eql(.{ .x = 0, .y = 0, .w = 10, .h = 4 }));
    try testing.expectEqual(P{ .x = 100, .y = 40 }, d.objs.items[0].b);
    try testing.expectEqual(P{ .x = 10, .y = 10 }, d.objs.items[1].a);
    try testing.expect(d.mudou());
}

test "anotacao: clicar perto escolhe o de cima, e cada forma tem a sua distância" {
    const gpa = testing.allocator;
    var d = Documento.init(200, 200);
    defer d.deinit(gpa);
    _ = try d.novo(gpa, .{ .tipo = .retangulo, .a = .{ .x = 10, .y = 10 }, .b = .{ .x = 110, .y = 60 }, .esp = 4 });
    _ = try d.novo(gpa, .{ .tipo = .elipse, .a = .{ .x = 50, .y = 30 }, .b = .{ .x = 150, .y = 130 }, .esp = 4, .cheio = true });
    _ = try d.novo(gpa, seta(.{ .x = 0, .y = 190 }, .{ .x = 190, .y = 190 }));
    // Na borda do retângulo e fora da elipse: o retângulo.
    try testing.expectEqual(@as(?usize, 0), d.objetoEm(.{ .x = 30, .y = 11 }, 3));
    // Dentro do retângulo vazio, longe da borda: nada (o miolo não conta).
    try testing.expectEqual(@as(?usize, null), d.objetoEm(.{ .x = 30, .y = 35 }, 3));
    // Onde a elipse cheia cobre o retângulo, ela está por cima.
    try testing.expectEqual(@as(?usize, 1), d.objetoEm(.{ .x = 100, .y = 58 }, 3));
    try testing.expectEqual(@as(?usize, 1), d.objetoEm(.{ .x = 100, .y = 80 }, 0));
    try testing.expectEqual(@as(?usize, 2), d.objetoEm(.{ .x = 80, .y = 192 }, 1));
    try testing.expectEqual(@as(?usize, null), d.objetoEm(.{ .x = 80, .y = 180 }, 3));
    // A borda da elipse, no ponto mais à direita.
    const e = &d.objs.items[1];
    try testing.expect(e.distancia(.{ .x = 152, .y = 80 }) < 1);
    try testing.expect(e.distancia(.{ .x = 160, .y = 80 }) > 7);
    const l = e.limites();
    try testing.expectEqual(@as(f32, 48), l[0]);
    try testing.expectEqual(@as(f32, 152), l[2]);
}

test "anotacao: rasterizar no recorte, no tamanho do arquivo" {
    const gpa = testing.allocator;
    const px = try gpa.alloc(u8, 40 * 30 * 4);
    defer gpa.free(px);
    @memset(px, 255);
    const img: dw.Imagem = .{ .px = px, .w = 40, .h = 30 };
    // A imagem inteira tem o corte em (100, 50): a seta de (110, 65) a (135, 65) cai em (10, 15)–(35, 15).
    var o = seta(.{ .x = 110, .y = 65.5 }, .{ .x = 135, .y = 65.5 });
    try o.rasterizar(gpa, img, 100, 50);
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, px[(15 * 40 + 20) * 4 ..][0..4].*);
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, px[(25 * 40 + 20) * 4 ..][0..4].*);
    // O marca-texto é translúcido; o retângulo cheio tem o miolo translúcido e a borda cheia.
    var m: Objeto = .{ .tipo = .marca_texto, .cor = .{ 0, 0, 0, 255 }, .esp = 6, .pts = @constCast(&[_]P{ .{ .x = 100, .y = 75.5 }, .{ .x = 140, .y = 75.5 } }) };
    try m.rasterizar(gpa, img, 100, 50);
    const mm = px[(25 * 40 + 20) * 4 ..][0..4].*;
    try testing.expectEqual(@as(u8, 153), mm[0]);
    // E as pontas dele são retas, como na tela: de (10, 5) a (20, 5), nada passa do fim.
    var m2: Objeto = .{ .tipo = .marca_texto, .cor = .{ 0, 0, 0, 255 }, .esp = 6, .pts = @constCast(&[_]P{ .{ .x = 110, .y = 55.5 }, .{ .x = 120, .y = 55.5 } }) };
    try m2.rasterizar(gpa, img, 100, 50);
    try testing.expectEqual(@as(u8, 153), px[(5 * 40 + 15) * 4]);
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, px[(5 * 40 + 21) * 4 ..][0..4].*);
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, px[(5 * 40 + 8) * 4 ..][0..4].*);
    var r: Objeto = .{ .tipo = .retangulo, .cor = .{ 0, 0, 255, 255 }, .esp = 2, .cheio = true, .a = .{ .x = 101, .y = 51 }, .b = .{ .x = 109, .y = 59 } };
    try r.rasterizar(gpa, img, 100, 50);
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, px[(1 * 40 + 5) * 4 ..][0..4].*);
    const miolo = px[(5 * 40 + 5) * 4 ..][0..4].*;
    try testing.expect(miolo[0] > 150 and miolo[0] < 200 and miolo[2] == 255);
}

fn dentroDaImagem(d: *const Documento) bool {
    const w, const h = d.dims();
    if (d.corte.w == 0 or d.corte.h == 0 or d.corte.right() > w or d.corte.bottom() > h) return false;
    for (d.areas.items) |a| if (a.r.right() > w or a.r.bottom() > h) return false;
    return true;
}

test "anotacao: girar, começar um corte, desfazer no meio e soltar: tudo fica dentro da imagem" {
    const gpa = testing.allocator;
    var d = Documento.init(20, 40);
    defer d.deinit(gpa);
    try d.girar(gpa, .direita);
    try testing.expectEqual([2]u32{ 40, 20 }, d.dims());
    // O arrasto do corte começa em (38, 2): o editor mexe no corte direto enquanto arrasta.
    const antes = d.corte;
    d.corte = .{ .x = 20, .y = 2, .w = 18, .h = 16 };
    // Um Ctrl+Z no meio (o editor não deixa mais, mas o documento aguenta): de pé de novo.
    _ = try d.desfazer(gpa);
    try testing.expectEqual([2]u32{ 20, 40 }, d.dims());
    try testing.expect(dentroDaImagem(&d));
    // Soltar: o corte de antes volta (fora da imagem de pé) e o novo, de (38, 2) até o
    // mouse em (1, 39), entra pela história, só a parte dentro da imagem.
    d.corte = antes;
    try d.cortar(gpa, .{ .x = 1, .y = 2, .w = 37, .h = 37 });
    try testing.expect(d.corte.eql(.{ .x = 1, .y = 2, .w = 19, .h = 37 }));
    try testing.expect(dentroDaImagem(&d));
    // Desfazer devolve o corte guardado, preso na imagem.
    _ = try d.desfazer(gpa);
    try testing.expect(dentroDaImagem(&d));
    _ = try d.refazer(gpa);
    try testing.expect(dentroDaImagem(&d));
    // Um pedaço que passa da imagem fica só com a parte de dentro; um todo fora não entra.
    try d.esconder(gpa, .{ .r = .{ .x = 10, .y = 30, .w = 50, .h = 50 }, .modo = .tarja });
    try testing.expect(d.areas.items[0].r.eql(.{ .x = 10, .y = 30, .w = 10, .h = 10 }));
    try d.esconder(gpa, .{ .r = .{ .x = 25, .y = 0, .w = 5, .h = 5 }, .modo = .tarja });
    try testing.expectEqual(@as(usize, 1), d.areas.items.len);
    // O Pronto: o recorte lê só dentro da imagem.
    const px = try gpa.alloc(u8, 20 * 40 * 4);
    defer gpa.free(px);
    @memset(px, 7);
    const out = try ie.recortar(gpa, px, 20, 40, d.pos.exif(), d.corte, d.areas.items);
    defer gpa.free(out);
    try testing.expectEqual(@as(usize, @as(usize, d.corte.w) * d.corte.h * 4), out.len);
}
