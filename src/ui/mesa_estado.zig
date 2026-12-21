//! O que o painel da mesa de som (ui/mesa_som.zig) guarda entre um quadro e outro, a parte
//! que não sabe de janela (testada em `zig build test`):
//!
//!   - o editor, o menu do botão direito e o arraste apontam para um som pelo lugar fixo
//!     dele (core/mesa_som.zig `Sound.id`), nunca pela posição na lista, e saem quando o
//!     painel fecha (Esc ou clique fora não passam pelo desenho dele);
//!   - a troca de atalho de um som vale enquanto o lugar de onde ela veio (a página Voz ou o
//!     editor do painel) está na tela;
//!   - o rótulo da velocidade, o tempo de relógio de um som tocando fora de 1x e as
//!     categorias que quebram de linha em vez de passar da borda.
const std = @import("std");
const mesa = @import("../core/mesa_som.zig");

/// De onde veio a troca de atalho de um som.
pub const Onde = enum { pagina, painel };

pub const Captura = struct {
    /// O lugar fixo do som.
    id: u8,
    onde: Onde,
};

/// A troca continua? Só com o som ainda na lista e o lugar dela à vista: a página Voz das
/// Configurações, ou o editor do painel aberto neste mesmo som.
pub fn capturaViva(cap: Captura, cfg: *const mesa.Config, pagina_voz: bool, p: *const Painel, frame: i64) bool {
    if (cfg.indexOf(cap.id) == null) return false;
    return switch (cap.onde) {
        .pagina => pagina_voz,
        .painel => p.aberto(frame) and p.editando != null and p.editando.? == cap.id,
    };
}

pub const Painel = struct {
    /// O último quadro em que o painel desenhou.
    visto: i64 = -10,
    /// O som no editor rápido (o lugar fixo dele).
    editando: ?u8 = null,
    /// O som do menu do botão direito.
    menu: ?u8 = null,
    /// O som sendo arrastado na grade.
    arraste: ?u8 = null,

    /// A cada quadro em que o painel desenha. Se ele não desenhou no quadro anterior (fechou
    /// com Esc ou clique fora e abriu de novo), o editor, o menu e o arraste da vez passada
    /// saem. true: acabou de abrir.
    pub fn quadro(p: *Painel, frame: i64) bool {
        const abriu = frame > p.visto + 1;
        p.visto = frame;
        if (abriu) {
            p.editando = null;
            p.menu = null;
            p.arraste = null;
        }
        return abriu;
    }

    /// Desenhou neste quadro ou no anterior (a troca de atalho e o soltar de arquivo, que
    /// chegam antes ou depois do desenho no mesmo quadro).
    pub fn aberto(p: *const Painel, frame: i64) bool {
        return p.visto >= frame - 1;
    }

    /// O editor aponta para um som que saiu da lista: fecha.
    pub fn conferir(p: *Painel, cfg: *const mesa.Config) void {
        if (p.editando) |id| if (cfg.indexOf(id) == null) {
            p.editando = null;
        };
        if (p.menu) |id| if (cfg.indexOf(id) == null) {
            p.menu = null;
        };
        if (p.arraste) |id| if (cfg.indexOf(id) == null) {
            p.arraste = null;
        };
    }
};

/// O rótulo do botão de velocidade: "1x", "1.05x", "1.5x", "0.7x" (sem zeros no fim, e
/// 101% não vira "1.0x").
pub fn rotuloVelocidade(buf: []u8, pct: u16) []const u8 {
    const v = std.math.clamp(pct, 50, 200);
    const inteiro = v / 100;
    const resto = v % 100;
    if (resto == 0) return std.fmt.bufPrint(buf, "{d}x", .{inteiro}) catch "";
    if (resto % 10 == 0) return std.fmt.bufPrint(buf, "{d}.{d}x", .{ inteiro, resto / 10 }) catch "";
    return std.fmt.bufPrint(buf, "{d}.{d:0>2}x", .{ inteiro, resto }) catch "";
}

/// Quanto tempo de relógio `ms` de som levam tocando a `pct`% da velocidade (a 2x, 8 s de
/// arquivo passam em 4 s).
pub fn msRelogio(ms: u32, pct: u16) u32 {
    const v: u64 = std.math.clamp(pct, 50, 200);
    return @intCast((@as(u64, ms) * 100 + v / 2) / v);
}

/// As categorias em linhas: cada chip na linha que cabe, quebrando antes de passar de `w`.
/// `x` recebe o começo de cada um (a partir de 0) e `linha` a linha dele. Um chip mais
/// largo que a linha inteira fica sozinho na linha dele (quem desenha corta o texto).
/// Devolve quantas linhas.
pub fn quebrar(larguras: []const f32, w: f32, gap: f32, x: []f32, linha: []u8) usize {
    var cx: f32 = 0;
    var l: u8 = 0;
    for (larguras, 0..) |cw, i| {
        if (cx > 0 and cx + cw > w) {
            l += 1;
            cx = 0;
        }
        x[i] = cx;
        linha[i] = l;
        cx += cw + gap;
    }
    return if (larguras.len == 0) 0 else @as(usize, l) + 1;
}

// --- Testes --------------------------------------------------------------------------------

const t = std.testing;

test "mesa de som: o editor fechado com Esc não volta aberto, nem grava em outro som depois de tirar um" {
    var cfg: mesa.Config = .{};
    _ = cfg.add("A", "a.mp3").?;
    _ = cfg.add("B", "b.mp3").?;
    _ = cfg.add("C", "c.mp3").?;
    var p: Painel = .{};
    try t.expect(p.quadro(100));
    // Botão direito em B → Editar som…
    p.editando = cfg.sounds[1].id;
    p.menu = cfg.sounds[1].id;
    try t.expect(!p.quadro(101));
    try t.expectEqual(cfg.sounds[1].id, p.editando.?);
    // Esc: o painel fecha sem desenhar (quadros 102 a 140), e A sai da lista pela página Voz.
    cfg.remove(0);
    // Abre de novo: a grade, não o editor de antes.
    try t.expect(p.quadro(141));
    try t.expect(p.editando == null and p.menu == null and p.arraste == null);
    // Mesmo com um editor aberto do jeito antigo (pela posição 1, agora C), gravar pelo
    // lugar fixo de B muda B, e C fica como estava.
    const b_id: u8 = 1;
    try t.expect(cfg.editar(b_id, "Bê", "", ""));
    try t.expectEqualStrings("Bê", cfg.sounds[0].name());
    try t.expectEqualStrings("C", cfg.sounds[1].name());
    // O som do editor saiu com o painel aberto: o editor fecha.
    p.editando = b_id;
    cfg.remove(0);
    p.conferir(&cfg);
    try t.expect(p.editando == null);
}

test "mesa de som: a troca de atalho começada no editor do painel continua com as Configurações fechadas" {
    var cfg: mesa.Config = .{};
    _ = cfg.add("A", "a.mp3").?;
    const id = cfg.sounds[0].id;
    var p: Painel = .{};
    _ = p.quadro(10);
    p.editando = id;
    // No quadro em que o editor a começou (o desenho vem antes da leitura das teclas), e no
    // seguinte, sem as Configurações abertas.
    const cap: Captura = .{ .id = id, .onde = .painel };
    try t.expect(capturaViva(cap, &cfg, false, &p, 10));
    try t.expect(capturaViva(cap, &cfg, false, &p, 11));
    // O painel fechou (sem desenhar há dois quadros), ou o editor voltou para a grade.
    try t.expect(!capturaViva(cap, &cfg, false, &p, 12));
    p.editando = null;
    try t.expect(!capturaViva(cap, &cfg, false, &p, 10));
    // A da página Voz vale com ela à vista, e só com ela.
    const pag: Captura = .{ .id = id, .onde = .pagina };
    try t.expect(capturaViva(pag, &cfg, true, &p, 50));
    try t.expect(!capturaViva(pag, &cfg, false, &p, 50));
    // O som saiu: nenhuma das duas.
    p.editando = id;
    cfg.remove(0);
    try t.expect(!capturaViva(cap, &cfg, false, &p, 10));
    try t.expect(!capturaViva(pag, &cfg, true, &p, 10));
}

test "mesa de som: o rótulo da velocidade e o tempo de relógio fora de 1x" {
    var b: [16]u8 = undefined;
    try t.expectEqualStrings("1x", rotuloVelocidade(&b, 100));
    try t.expectEqualStrings("1.05x", rotuloVelocidade(&b, 105));
    try t.expectEqualStrings("1.01x", rotuloVelocidade(&b, 101));
    try t.expectEqualStrings("1.5x", rotuloVelocidade(&b, 150));
    try t.expectEqualStrings("0.7x", rotuloVelocidade(&b, 70));
    try t.expectEqualStrings("2x", rotuloVelocidade(&b, 200));
    try t.expectEqualStrings("0.5x", rotuloVelocidade(&b, 10));
    try t.expectEqual(@as(u32, 4000), msRelogio(8000, 200));
    try t.expectEqual(@as(u32, 8000), msRelogio(8000, 100));
    try t.expectEqual(@as(u32, 16000), msRelogio(8000, 50));
    try t.expectEqual(@as(u32, 6667), msRelogio(10000, 150));
}

test "mesa de som: as categorias quebram de linha em vez de passar da borda" {
    const larg = [_]f32{ 40, 60, 80, 50, 300 };
    var x: [larg.len]f32 = undefined;
    var linha: [larg.len]u8 = undefined;
    const n = quebrar(&larg, 200, 5, &x, &linha);
    // 40 + 5 + 60 + 5 + 80 = 190 cabe; 50 vai para a segunda; 300 sozinho na terceira.
    try t.expectEqual(@as(usize, 3), n);
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 1, 2 }, &linha);
    try t.expectEqual(@as(f32, 110), x[2]);
    try t.expectEqual(@as(f32, 0), x[3]);
    for (larg, x, linha) |cw, cx, l| if (l < 2) try t.expect(cx + cw <= 200);
    try t.expectEqual(@as(usize, 0), quebrar(&.{}, 200, 5, &x, &linha));
}
