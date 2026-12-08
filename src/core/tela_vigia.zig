//! A nossa tela, os quadros da placa e o vigia (testável, sem captura nem placa).
//!
//! No caminho pela placa do Windows (a Duplicação do DXGI → CUDA → NVENC, ou o processador
//! de vídeo do D3D11 → Media Foundation), cada quadro é um slot da captura
//! (src/platform/video_c/capture_win.c, 4 slots) que fica "preso" até ser devolvido. Quem
//! codifica guarda só um (`Vagas`): o último, que vai de novo com a tela parada; chegou
//! outro, o anterior volta na hora. Assim nunca faltam slots para a captura.
//!
//! O vigia (`Vigia`): ao vivo, a tela trazendo quadros e nenhum codificado por 2 s é a
//! transmissão parada sem erro (quem assiste vê 0 q/s). Da primeira vez, todo slot volta
//! para a captura, o codificador abre de novo e sai um quadro-chave; se repetir em até um
//! minuto, a captura sai da placa (pelo processador dali em diante).
const std = @import("std");

/// O slot da placa que está com quem codifica.
pub const Vagas = struct {
    ultimo: ?*anyopaque = null,
    /// Quantos foram devolvidos (o registro mostra).
    devolvidos: u64 = 0,

    /// Chegou um quadro novo da placa: o anterior (devolvido aqui) volta para a captura.
    pub fn novo(v: *Vagas, slot: *anyopaque) ?*anyopaque {
        const velho = v.ultimo;
        v.ultimo = slot;
        if (velho == null or velho == slot) return null;
        v.devolvidos += 1;
        return velho;
    }

    /// O quadro deixou de ser da placa (a captura foi para o processador, ou o vigia
    /// soltou tudo): o que estava guardado volta.
    pub fn solta(v: *Vagas) ?*anyopaque {
        const x = v.ultimo orelse return null;
        v.ultimo = null;
        v.devolvidos += 1;
        return x;
    }

    pub fn segura(v: *const Vagas) u32 {
        return @intFromBool(v.ultimo != null);
    }
};

pub const Acao = enum {
    nada,
    /// Todo slot volta, o codificador abre de novo, sai um quadro-chave.
    solta,
    /// Repetiu: além disso, a captura sai da placa.
    sai_da_placa,
};

pub const Vigia = struct {
    /// Quanto tempo sem codificar, com a tela trazendo quadros, até agir.
    janela_ms: i64 = 2000,
    /// Repetiu dentro disso: sai da placa.
    repete_ms: i64 = 60_000,
    /// Desde quando a tela traz quadros sem nenhum codificado (0: não está assim).
    parado_desde: i64 = 0,
    /// Quadros novos da tela desde o último codificado.
    capturados: u32 = 0,
    disparos: u32 = 0,
    ultimo_disparo_ms: i64 = 0,

    /// `n` quadros novos chegaram da tela (os da fonte, mesmo os que não viraram quadro
    /// para codificar: um slot preso aparece aqui).
    pub fn capturou(v: *Vigia, n: u32, agora: i64) void {
        if (n == 0) return;
        if (v.capturados == 0) v.parado_desde = agora;
        v.capturados +|= n;
    }

    pub fn codificou(v: *Vigia) void {
        v.capturados = 0;
        v.parado_desde = 0;
    }

    /// A cada volta. `ao_vivo`: a conexão pediu um codec e a transmissão não está pausada
    /// (sem isso, não codificar é o certo).
    pub fn confere(v: *Vigia, agora: i64, ao_vivo: bool) Acao {
        if (!ao_vivo) {
            v.codificou();
            return .nada;
        }
        if (v.capturados < 3 or agora - v.parado_desde < v.janela_ms) return .nada;
        const repetiu = v.disparos > 0 and agora - v.ultimo_disparo_ms < v.repete_ms;
        v.disparos += 1;
        v.ultimo_disparo_ms = agora;
        // A janela recomeça: o próximo disparo só depois de mais 2 s parado.
        v.codificou();
        return if (repetiu) .sai_da_placa else .solta;
    }
};

// --- Testes ----------------------------------------------------------------------

const t = std.testing;

test "tela vigia: só o último slot da placa fica preso, e volta quando sai da placa" {
    var a: u8 = 0;
    var b: u8 = 0;
    var c: u8 = 0;
    var v: Vagas = .{};
    try t.expectEqual(@as(?*anyopaque, null), v.novo(&a));
    try t.expectEqual(@as(u32, 1), v.segura());
    // Outro quadro: o anterior volta para a captura.
    try t.expectEqual(@as(?*anyopaque, &a), v.novo(&b));
    try t.expectEqual(@as(?*anyopaque, &b), v.novo(&c));
    // O mesmo slot de novo (a captura refez o último): nada a devolver.
    try t.expectEqual(@as(?*anyopaque, null), v.novo(&c));
    try t.expectEqual(@as(u32, 1), v.segura());
    // A captura foi para o processador: o guardado volta e nada fica preso.
    try t.expectEqual(@as(?*anyopaque, &c), v.solta());
    try t.expectEqual(@as(?*anyopaque, null), v.solta());
    try t.expectEqual(@as(u32, 0), v.segura());
    try t.expectEqual(@as(u64, 3), v.devolvidos);
}

test "tela vigia: ao vivo, tela trazendo quadros e nada codificado por 2 s solta tudo; de novo, sai da placa" {
    var v: Vigia = .{};
    // Tudo bem: codifica a cada quadro.
    var ms: i64 = 1000;
    while (ms < 5000) : (ms += 16) {
        v.capturou(1, ms);
        v.codificou();
        try t.expectEqual(Acao.nada, v.confere(ms, true));
    }
    // O codificador para (a tela continua a 60 q/s, como no log do caso real).
    const parou = ms;
    while (ms < parou + 1990) : (ms += 16) {
        v.capturou(1, ms);
        try t.expectEqual(Acao.nada, v.confere(ms, true));
    }
    while (v.confere(ms, true) == .nada) : (ms += 16) v.capturou(1, ms);
    try t.expect(ms - parou >= 2000 and ms - parou < 2100);
    // Voltou a codificar por um tempo e parou de novo dentro de um minuto: sai da placa.
    var k: i64 = 0;
    while (k < 100) : (k += 1) {
        ms += 16;
        v.capturou(1, ms);
        v.codificou();
    }
    const parou2 = ms;
    while (v.confere(ms, true) == .nada) : (ms += 16) v.capturou(1, ms);
    try t.expect(ms - parou2 >= 2000);
    try t.expectEqual(@as(u32, 2), v.disparos);
    // Mais de um minuto depois, de novo só solta.
    ms += 70_000;
    const parou3 = ms;
    while (true) : (ms += 16) {
        v.capturou(1, ms);
        const a = v.confere(ms, true);
        if (a != .nada) {
            try t.expectEqual(Acao.solta, a);
            break;
        }
    }
    try t.expect(ms - parou3 >= 2000);
}

test "tela vigia: sem codec pedido, pausada ou com a tela parada, não codificar é o certo" {
    var v: Vigia = .{};
    var ms: i64 = 0;
    // Pausada (ou ninguém pediu codec): nunca dispara.
    while (ms < 10_000) : (ms += 16) {
        v.capturou(1, ms);
        try t.expectEqual(Acao.nada, v.confere(ms, false));
    }
    // Tela parada (nenhum quadro novo): nada a codificar, nada a fazer.
    while (ms < 20_000) : (ms += 16) try t.expectEqual(Acao.nada, v.confere(ms, true));
    // Dois quadros soltos não bastam (a tela quase parada e o quadro repetido a cada segundo).
    v.capturou(1, ms);
    v.capturou(1, ms + 500);
    try t.expectEqual(Acao.nada, v.confere(ms + 3000, true));
}
