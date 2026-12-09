//! Arquivos subindo para o Discord: o quanto de cada um já foi e o "Cancelar".
//!
//! Cada arquivo sobe direto para o armazenamento do Discord (net/envio_json.zig: o lugar
//! pedido em POST /channels/{c}/attachments, o PUT no endereço que voltou e a mensagem com
//! o `uploaded_filename`). A rede conta os bytes que já saíram de cada um (`Progresso`,
//! no máximo uns 10 por segundo); a interface guarda o último de cada envio aqui
//! (`tabela`, só da thread da interface) e desenha a barra em cada anexo da cópia pendente
//! e a linha "45% · 2.1 MB de 4.6 MB · Cancelar" embaixo dela.
//!
//! Cancelar passa entre as threads por `cancelar` (a interface marca o nonce, a rede
//! confere entre um pedaço e outro): a transferência para, os arquivos que já subiram são
//! apagados do armazenamento (DELETE /attachments/{uploaded_filename}) e a mensagem não é
//! pedida. Depois que o pedido da mensagem saiu, não dá mais: a linha some do botão.
const std = @import("std");
const sys = @import("../platform/sys.zig");
const Id = @import("types.zig").Id;

/// O máximo de arquivos numa mensagem (o Discord aceita 10).
pub const max_arquivos = 10;

pub const Fase = enum(u8) {
    /// Os arquivos subindo (dá para cancelar).
    subindo,
    /// Tudo subiu: o pedido da mensagem saiu (não dá mais para cancelar).
    enviando,
};

/// O que a rede manda (o evento `upload_progress`): `arquivo` de `n`, `enviados` de `total`
/// bytes. Na fase `enviando`, `arquivo` e os bytes não importam.
pub const Progresso = struct {
    channel: Id,
    nonce: u64,
    arquivo: u8 = 0,
    n: u8 = 1,
    enviados: u64 = 0,
    total: u64 = 0,
    fase: Fase = .subindo,
};

/// Quanto de `total` já foi, de 0 a 1 (sem total: nada ainda, ou 1 se já acabou).
pub fn fracao(enviados: u64, total: u64) f32 {
    if (total == 0) return 0;
    const f: f64 = @as(f64, @floatFromInt(@min(enviados, total))) / @as(f64, @floatFromInt(total));
    return @floatCast(f);
}

/// A porcentagem inteira (99 até o último byte: "100%" só quando acabou mesmo).
pub fn porcento(enviados: u64, total: u64) u8 {
    if (total == 0) return 0;
    if (enviados >= total) return 100;
    return @intCast(@min(99, enviados * 100 / total));
}

/// Avisar de novo? No máximo um a cada `intervalo_ms` por arquivo, mais o do fim dele.
pub const intervalo_ms: i64 = 100;

pub fn deveAvisar(ultimo_ms: i64, agora_ms: i64, enviados: u64, total: u64) bool {
    return enviados >= total or agora_ms - ultimo_ms >= intervalo_ms;
}

/// Onde estão `bytes` enviados de arquivos que sobem um depois do outro: o arquivo de agora
/// e quanto dele (`arquivo` = quantos são, quando todos acabaram). A demonstração sobe
/// devagar com isto (LARPER_DEMO_UPLOAD_KBS).
pub fn posicao(tamanhos: []const u64, bytes: u64) struct { arquivo: usize, enviados: u64 } {
    var resto = bytes;
    for (tamanhos, 0..) |t, i| {
        if (resto < t) return .{ .arquivo = i, .enviados = resto };
        resto -= t;
    }
    return .{ .arquivo = tamanhos.len, .enviados = 0 };
}

// --- Cancelados (entre as threads) ---------------------------------------------------------

/// Os nonces que a interface mandou cancelar e a rede ainda não viu. Poucos de cada vez
/// (um por envio em andamento); o mais antigo sai quando enche.
const n_cancelados = 16;
var cancelados: [n_cancelados]sys.Atomic(u64) = @splat(.init(0));
var proximo: sys.Atomic(u32) = .init(0);

/// Da thread da interface.
pub fn cancelar(nonce: u64) void {
    if (nonce == 0 or cancelado(nonce)) return;
    const i = proximo.fetchAdd(1, .monotonic) % n_cancelados;
    cancelados[i].store(nonce, .release);
}

/// Da thread da rede (e da interface).
pub fn cancelado(nonce: u64) bool {
    if (nonce == 0) return false;
    for (&cancelados) |*c| if (c.load(.acquire) == nonce) return true;
    return false;
}

/// O envio acabou (saiu, falhou ou foi cancelado): o lugar fica livre.
pub fn esquecer(nonce: u64) void {
    if (nonce == 0) return;
    for (&cancelados) |*c| if (c.load(.acquire) == nonce) c.store(0, .release);
}

// --- O andamento de cada envio (só da thread da interface) ---------------------------------

pub const Andamento = struct {
    nonce: u64 = 0,
    channel: Id = 0,
    n: u8 = 0,
    enviados: [max_arquivos]u64 = @splat(0),
    totais: [max_arquivos]u64 = @splat(0),
    fase: Fase = .subindo,
    /// Cancelar clicado: espera a rede parar (a linha diz "Cancelando…").
    cancelando: bool = false,

    /// O arquivo `i` (0 = nada chegou dele ainda).
    pub fn doArquivo(a: *const Andamento, i: usize) f32 {
        if (i >= a.n) return 0;
        return fracao(a.enviados[i], a.totais[i]);
    }

    /// Tudo junto, pelos bytes.
    pub fn somas(a: *const Andamento) [2]u64 {
        var env: u64 = 0;
        var tot: u64 = 0;
        for (0..a.n) |i| {
            env += @min(a.enviados[i], a.totais[i]);
            tot += a.totais[i];
        }
        return .{ env, tot };
    }

    pub fn podeCancelar(a: *const Andamento) bool {
        return a.fase == .subindo and !a.cancelando;
    }
};

pub const Tabela = struct {
    itens: [8]Andamento = @splat(.{}),
    /// Muda a cada mudança (quem desenha sabe quando pedir um quadro novo).
    versao: u32 = 0,

    pub fn de(t: *Tabela, nonce: u64) ?*Andamento {
        if (nonce == 0) return null;
        for (&t.itens) |*a| if (a.nonce == nonce) return a;
        return null;
    }

    pub fn deConst(t: *const Tabela, nonce: u64) ?*const Andamento {
        if (nonce == 0) return null;
        for (&t.itens) |*a| if (a.nonce == nonce) return a;
        return null;
    }

    /// Um lugar para `nonce`: o que já é dele, um vazio ou o primeiro (mais de 8 envios
    /// subindo ao mesmo tempo não acontece: a rede manda um de cada vez).
    fn lugar(t: *Tabela, nonce: u64, channel: Id) *Andamento {
        if (t.de(nonce)) |a| return a;
        const a = for (&t.itens) |*x| {
            if (x.nonce == 0) break x;
        } else &t.itens[0];
        a.* = .{ .nonce = nonce, .channel = channel };
        return a;
    }

    pub fn atualizar(t: *Tabela, p: Progresso) void {
        if (p.nonce == 0) return;
        const a = t.lugar(p.nonce, p.channel);
        a.n = @min(@max(a.n, p.n), max_arquivos);
        // A fase só anda para a frente (um aviso atrasado não volta para "subindo").
        if (@intFromEnum(p.fase) > @intFromEnum(a.fase)) a.fase = p.fase;
        if (p.fase == .subindo and p.arquivo < max_arquivos) {
            const i = p.arquivo;
            a.totais[i] = p.total;
            a.enviados[i] = @max(a.enviados[i], @min(p.enviados, p.total));
            // Os de antes já acabaram (sobem um de cada vez).
            for (0..i) |k| if (a.totais[k] > 0) {
                a.enviados[k] = a.totais[k];
            };
        }
        t.versao +%= 1;
    }

    /// Cancelar clicado. false = não está mais subindo (já saiu o pedido da mensagem).
    pub fn marcarCancelando(t: *Tabela, nonce: u64, channel: Id) bool {
        const a = t.lugar(nonce, channel);
        if (a.fase != .subindo) return false;
        a.cancelando = true;
        t.versao +%= 1;
        return true;
    }

    pub fn tirar(t: *Tabela, nonce: u64) void {
        const a = t.de(nonce) orelse return;
        a.* = .{};
        t.versao +%= 1;
    }
};

/// A da interface.
pub var tabela: Tabela = .{};

// --- Testes ------------------------------------------------------------------------------

const tt = std.testing;

test "subida: frações e porcentagem" {
    try tt.expectEqual(@as(f32, 0), fracao(0, 0));
    try tt.expectEqual(@as(f32, 0.5), fracao(50, 100));
    try tt.expectEqual(@as(f32, 1), fracao(150, 100));
    try tt.expectEqual(@as(u8, 0), porcento(0, 0));
    try tt.expectEqual(@as(u8, 45), porcento(45, 100));
    // Falta um byte: ainda não é 100%.
    try tt.expectEqual(@as(u8, 99), porcento(999_999, 1_000_000));
    try tt.expectEqual(@as(u8, 100), porcento(1_000_000, 1_000_000));
    // Arquivo enorme não estoura a conta.
    try tt.expectEqual(@as(u8, 50), porcento(1 << 39, 1 << 40));
    // Avisos: um a cada 100 ms, e sempre o do fim.
    try tt.expect(!deveAvisar(1000, 1050, 10, 100));
    try tt.expect(deveAvisar(1000, 1100, 10, 100));
    try tt.expect(deveAvisar(1000, 1001, 100, 100));
}

test "subida: arquivos subindo um depois do outro" {
    const t = [_]u64{ 100, 0, 50 };
    try tt.expectEqual(@as(usize, 0), posicao(&t, 0).arquivo);
    try tt.expectEqual(@as(u64, 99), posicao(&t, 99).enviados);
    // O vazio passa direto.
    const p = posicao(&t, 120);
    try tt.expectEqual(@as(usize, 2), p.arquivo);
    try tt.expectEqual(@as(u64, 20), p.enviados);
    try tt.expectEqual(@as(usize, 3), posicao(&t, 150).arquivo);
    try tt.expectEqual(@as(usize, 3), posicao(&t, 1 << 40).arquivo);
    try tt.expectEqual(@as(usize, 0), posicao(&.{}, 5).arquivo);
}

test "subida: o andamento de cada arquivo e o total" {
    var t: Tabela = .{};
    t.atualizar(.{ .channel = 5, .nonce = 9, .arquivo = 0, .n = 2, .enviados = 30, .total = 100 });
    const a = t.de(9).?;
    try tt.expectEqual(@as(u8, 2), a.n);
    try tt.expectEqual(@as(f32, 0.3), a.doArquivo(0));
    try tt.expectEqual(@as(f32, 0), a.doArquivo(1));
    // O segundo começou: o primeiro conta como inteiro, mesmo sem o último aviso dele.
    t.atualizar(.{ .channel = 5, .nonce = 9, .arquivo = 1, .n = 2, .enviados = 50, .total = 300 });
    try tt.expectEqual(@as(f32, 1), a.doArquivo(0));
    const s = a.somas();
    try tt.expectEqual(@as(u64, 150), s[0]);
    try tt.expectEqual(@as(u64, 400), s[1]);
    // Um aviso velho não volta a barra para trás.
    t.atualizar(.{ .channel = 5, .nonce = 9, .arquivo = 1, .n = 2, .enviados = 10, .total = 300 });
    try tt.expectEqual(@as(u64, 50), a.enviados[1]);
    try tt.expect(a.podeCancelar());
    // A mensagem saiu: não dá mais para cancelar, e não volta a "subindo".
    t.atualizar(.{ .channel = 5, .nonce = 9, .fase = .enviando });
    try tt.expect(!a.podeCancelar());
    try tt.expect(!t.marcarCancelando(9, 5));
    t.atualizar(.{ .channel = 5, .nonce = 9, .arquivo = 1, .n = 2, .enviados = 300, .total = 300 });
    try tt.expectEqual(Fase.enviando, a.fase);
    t.tirar(9);
    try tt.expect(t.de(9) == null);
}

test "subida: cancelar antes do primeiro aviso, e a tabela cheia" {
    var t: Tabela = .{};
    try tt.expect(t.marcarCancelando(3, 1));
    try tt.expect(t.de(3).?.cancelando);
    try tt.expect(!t.de(3).?.podeCancelar());
    // Mais envios que lugares: o novo toma o primeiro, nada quebra.
    for (10..20) |n| t.atualizar(.{ .channel = 1, .nonce = n, .total = 1 });
    try tt.expect(t.de(19) != null);
    try tt.expect(t.de(0) == null);
    // Arquivo fora do limite não escreve fora da lista.
    t.atualizar(.{ .channel = 1, .nonce = 50, .arquivo = 200, .n = 255, .total = 5 });
    try tt.expectEqual(@as(u8, max_arquivos), t.de(50).?.n);
}

test "subida: cancelados entre as threads" {
    try tt.expect(!cancelado(77));
    cancelar(77);
    cancelar(77);
    try tt.expect(cancelado(77));
    try tt.expect(!cancelado(78));
    try tt.expect(!cancelado(0));
    esquecer(77);
    try tt.expect(!cancelado(77));
    // Enche: os mais antigos saem, os novos ficam.
    for (1..40) |n| cancelar(1000 + n);
    try tt.expect(cancelado(1039));
    try tt.expect(!cancelado(1001));
    for (1..40) |n| esquecer(1000 + n);
}
