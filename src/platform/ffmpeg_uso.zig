//! Quem está usando o FFmpeg e quando ele pode sair da memória. platform/ffmpeg.zig carrega
//! e solta as bibliotecas; aqui fica só a conta (sem SDL nem dlopen, para os testes).
//!
//! Cada uso é um par `pega`/`solta`: quem pega tem as bibliotecas carregadas até soltar (um
//! decodificador aberto, um player tocando, uma conversão de GIF). Ninguém usando há um
//! tempo, `soltaSeOcioso` descarrega; o próximo `pega` carrega de novo. A troca é segura
//! sem trava: quem pega soma antes de conferir o estado, quem solta troca o estado antes de
//! conferir a soma (tudo seq_cst), então um dos dois sempre vê o outro e desiste.
const std = @import("std");
const Atomic = std.atomic.Value;

pub const Estado = enum(u8) {
    /// Nunca procurou.
    nunca,
    carregando,
    carregado,
    /// Procurou e não achou (ou é de uma versão que o app não conhece).
    nao_tem,
    /// Achou, carregou e soltou de novo (ninguém usava): carrega no próximo uso.
    solto,
    soltando,
};

pub const Carga = struct {
    estado: Atomic(Estado) = .init(.nunca),
    usos: Atomic(u32) = .init(0),
    /// Quando o último uso acabou (ou quando carregou), no relógio de quem chama.
    ultimo_ms: Atomic(i64) = .init(0),

    /// Mais um uso, carregando com `carrega(ctx)` se preciso (true = carregou). false: não
    /// tem FFmpeg, e nada ficou contado. Enquanto outra thread carrega ou solta, `espera()`.
    pub fn pega(k: *Carga, agora_ms: i64, ctx: anytype, comptime carrega: fn (@TypeOf(ctx)) bool, comptime espera: fn () void) bool {
        while (true) {
            const s = k.estado.load(.seq_cst);
            switch (s) {
                .carregado => {
                    _ = k.usos.fetchAdd(1, .seq_cst);
                    if (k.estado.load(.seq_cst) == .carregado) return true;
                    // Começou a soltar entre a leitura e a soma: desfaz e espera.
                    _ = k.usos.fetchSub(1, .seq_cst);
                },
                .nao_tem => return false,
                .nunca, .solto => if (k.estado.cmpxchgStrong(s, .carregando, .seq_cst, .seq_cst) == null) {
                    _ = k.usos.fetchAdd(1, .seq_cst);
                    const ok = carrega(ctx);
                    k.ultimo_ms.store(agora_ms, .monotonic);
                    k.estado.store(if (ok) .carregado else .nao_tem, .seq_cst);
                    if (!ok) _ = k.usos.fetchSub(1, .seq_cst);
                    return ok;
                },
                .carregando, .soltando => espera(),
            }
        }
    }

    /// O uso acabou (o que ele abriu no FFmpeg já foi fechado).
    pub fn solta(k: *Carga, agora_ms: i64) void {
        // A hora antes da conta: quem vê a conta em zero vê a hora certa.
        k.ultimo_ms.store(agora_ms, .monotonic);
        const antes = k.usos.fetchSub(1, .seq_cst);
        std.debug.assert(antes > 0);
    }

    /// Carregado, ninguém usando e o último uso acabou há `ocioso_ms` ou mais: chama
    /// `descarrega(ctx)` e devolve true. Com `ocioso_ms` 0, solta se ninguém usa agora.
    pub fn soltaSeOcioso(k: *Carga, agora_ms: i64, ocioso_ms: i64, ctx: anytype, comptime descarrega: fn (@TypeOf(ctx)) void) bool {
        if (k.estado.load(.seq_cst) != .carregado) return false;
        if (k.usos.load(.seq_cst) != 0) return false;
        if (agora_ms - k.ultimo_ms.load(.monotonic) < ocioso_ms) return false;
        if (k.estado.cmpxchgStrong(.carregado, .soltando, .seq_cst, .seq_cst) != null) return false;
        // Alguém pegou entre a conta e a troca: fica carregado.
        if (k.usos.load(.seq_cst) != 0) {
            k.estado.store(.carregado, .seq_cst);
            return false;
        }
        descarrega(ctx);
        k.estado.store(.solto, .seq_cst);
        return true;
    }

    /// Já se sabe se tem FFmpeg? (null: nunca procurou, ou procurando agora pela primeira vez.)
    pub fn tem(k: *const Carga) ?bool {
        return switch (k.estado.load(.acquire)) {
            .carregado, .solto, .soltando => true,
            .nao_tem => false,
            .nunca, .carregando => null,
        };
    }

    /// As bibliotecas estão na memória agora?
    pub fn carregado(k: *const Carga) bool {
        return k.estado.load(.acquire) == .carregado;
    }

    /// Não tinha achado: procura de novo no próximo uso (depois de instalar).
    pub fn esquece(k: *Carga) void {
        _ = k.estado.cmpxchgStrong(.nao_tem, .nunca, .acq_rel, .acquire);
    }
};

// --- Testes ----------------------------------------------------------------------

const t = std.testing;

const Falso = struct {
    tem: bool = true,
    cargas: u32 = 0,
    solturas: u32 = 0,
    /// As "bibliotecas" na memória (quem usa confere que estão).
    na_memoria: Atomic(bool) = .init(false),

    fn carrega(f: *Falso) bool {
        f.cargas += 1;
        if (f.tem) f.na_memoria.store(true, .seq_cst);
        return f.tem;
    }

    fn descarrega(f: *Falso) void {
        f.solturas += 1;
        f.na_memoria.store(false, .seq_cst);
    }

    fn espera() void {
        std.atomic.spinLoopHint();
    }
};

test "ffmpeg uso: carrega no primeiro uso, solta só sem ninguém e depois de ocioso" {
    var k: Carga = .{};
    var f: Falso = .{};
    try t.expectEqual(@as(?bool, null), k.tem());
    try t.expect(k.pega(1000, &f, Falso.carrega, Falso.espera));
    try t.expect(k.pega(1001, &f, Falso.carrega, Falso.espera));
    try t.expectEqual(@as(u32, 1), f.cargas);
    try t.expectEqual(@as(?bool, true), k.tem());
    // Dois usando: nada sai, nem com o tempo passando.
    try t.expect(!k.soltaSeOcioso(100_000, 15_000, &f, Falso.descarrega));
    k.solta(2000);
    try t.expect(!k.soltaSeOcioso(100_000, 15_000, &f, Falso.descarrega));
    k.solta(3000);
    // Ninguém usando, mas faz pouco tempo.
    try t.expect(!k.soltaSeOcioso(3000 + 14_999, 15_000, &f, Falso.descarrega));
    try t.expect(k.carregado());
    try t.expect(k.soltaSeOcioso(3000 + 15_000, 15_000, &f, Falso.descarrega));
    try t.expectEqual(@as(u32, 1), f.solturas);
    try t.expect(!k.carregado());
    // Solto ainda é "tem": quem pergunta não manda carregar.
    try t.expectEqual(@as(?bool, true), k.tem());
    try t.expect(!k.soltaSeOcioso(1_000_000, 15_000, &f, Falso.descarrega));
    // O próximo uso carrega de novo.
    try t.expect(k.pega(50_000, &f, Falso.carrega, Falso.espera));
    try t.expectEqual(@as(u32, 2), f.cargas);
    try t.expect(f.na_memoria.load(.seq_cst));
    k.solta(50_001);
    // Saindo da call: solta na hora (ocioso 0).
    try t.expect(k.soltaSeOcioso(50_001, 0, &f, Falso.descarrega));
    try t.expectEqual(@as(u32, 2), f.solturas);
}

test "ffmpeg uso: sem FFmpeg não conta uso e só procura de novo depois de esquecer" {
    var k: Carga = .{};
    var f: Falso = .{ .tem = false };
    try t.expect(!k.pega(0, &f, Falso.carrega, Falso.espera));
    try t.expect(!k.pega(0, &f, Falso.carrega, Falso.espera));
    try t.expectEqual(@as(u32, 1), f.cargas);
    try t.expectEqual(@as(u32, 0), k.usos.load(.seq_cst));
    try t.expectEqual(@as(?bool, false), k.tem());
    f.tem = true;
    k.esquece();
    try t.expectEqual(@as(?bool, null), k.tem());
    try t.expect(k.pega(0, &f, Falso.carrega, Falso.espera));
    try t.expectEqual(@as(u32, 2), f.cargas);
    // Esquecer com ele carregado não muda nada.
    k.esquece();
    try t.expect(k.carregado());
    k.solta(1);
}

/// Várias threads pegando e soltando enquanto outra tenta descarregar sem parar: quem tem um
/// uso nunca vê as bibliotecas fora da memória.
const Corrida = struct {
    k: *Carga,
    f: *Falso,
    erros: *Atomic(u32),
    fim: *Atomic(bool),

    fn usa(c: Corrida) void {
        var i: u32 = 0;
        while (i < 4000) : (i += 1) {
            if (!c.k.pega(0, c.f, Falso.carrega, Falso.espera)) {
                _ = c.erros.fetchAdd(1, .seq_cst);
                continue;
            }
            if (!c.f.na_memoria.load(.seq_cst)) _ = c.erros.fetchAdd(1, .seq_cst);
            std.atomic.spinLoopHint();
            if (!c.f.na_memoria.load(.seq_cst)) _ = c.erros.fetchAdd(1, .seq_cst);
            c.k.solta(0);
        }
    }

    fn solta(c: Corrida) void {
        while (!c.fim.load(.seq_cst)) _ = c.k.soltaSeOcioso(0, 0, c.f, Falso.descarrega);
    }
};

test "ffmpeg uso: quem está usando nunca vê o FFmpeg sair (threads)" {
    var k: Carga = .{};
    // `cargas` e `solturas` só mudam com a troca de estado na mão de uma thread só.
    var f: Falso = .{};
    var erros: Atomic(u32) = .init(0);
    var fim: Atomic(bool) = .init(false);
    const cr: Corrida = .{ .k = &k, .f = &f, .erros = &erros, .fim = &fim };
    const soltador = try std.Thread.spawn(.{}, Corrida.solta, .{cr});
    var usuarios: [3]std.Thread = undefined;
    for (&usuarios) |*u| u.* = try std.Thread.spawn(.{}, Corrida.usa, .{cr});
    for (usuarios) |u| u.join();
    fim.store(true, .seq_cst);
    soltador.join();
    try t.expectEqual(@as(u32, 0), erros.load(.seq_cst));
    try t.expectEqual(@as(u32, 0), k.usos.load(.seq_cst));
    // Carregou e soltou pelo menos uma vez, e nunca soltou mais do que carregou.
    try t.expect(f.cargas >= 1);
    try t.expect(f.solturas <= f.cargas and f.cargas <= f.solturas + 1);
}
