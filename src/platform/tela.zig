//! A tela do computador para compartilhar, igual para os dois sistemas: no Linux, o portal
//! (a escolha é do próprio sistema) e o PipeWire; no Windows, a lista de monitores e
//! janelas daqui, o Windows Graphics Capture e a Duplicação do DXGI. E o som que vai junto
//! (o monitor da saída no PipeWire, o loopback do WASAPI).
//!
//! E a tela de teste (core/tela_formato.zig) com o tom de teste: com `so_teste` ligado (a
//! demonstração, o QA, os prints, a janela fora da tela) nenhuma tela, janela, portal,
//! PipeWire ou saída de som de verdade é aberta nem listada, nunca.
const std = @import("std");
const builtin = @import("builtin");
const tf = @import("../core/tela_formato.zig");
const tela_audio = @import("../core/tela_audio.zig");

const linux = builtin.os.tag == .linux;
const windows = builtin.os.tag == .windows;
const portal = if (linux) @import("portal_tela.zig") else struct {};
const pw = if (linux) @import("pipewire.zig") else struct {};
const win = if (windows) @import("tela_win.zig") else struct {};
const som_win = if (windows) @import("som_win.zig") else struct {};

/// Demonstração, QA, janela fora da tela: só a tela de teste (o app liga a cada quadro).
pub var so_teste: std.atomic.Value(bool) = .init(false);

pub const tem_tela = linux or windows;
/// No Linux quem escolhe é o sistema (o portal); no Windows, a lista do app.
pub const escolha_do_sistema = linux;
/// O som da tela existe neste sistema.
pub const tem_som = linux or windows;

/// O tamanho da tela de teste.
pub const teste_w = 1280;
pub const teste_h = 720;

pub const Tipo = enum(u8) { monitor, janela, teste };

pub const Item = struct {
    tipo: Tipo = .teste,
    /// HMONITOR ou HWND no Windows.
    id: u64 = 0,
    nome: [128]u8 = @splat(0),
    w: u32 = 0,
    h: u32 = 0,

    pub fn nomeSlice(i: *const Item) []const u8 {
        return std.mem.sliceTo(&i.nome, 0);
    }

    pub fn de(tipo: Tipo, id: u64, nome: []const u8, w: u32, h: u32) Item {
        var it: Item = .{ .tipo = tipo, .id = id, .w = w, .h = h };
        const n = @min(nome.len, it.nome.len - 1);
        @memcpy(it.nome[0..n], nome[0..n]);
        return it;
    }
};

/// O que dá para escolher no app (no Linux, nada: o portal escolhe). Abre os monitores e as
/// janelas só para perguntar o nome; não captura nenhum.
pub fn lista(out: []Item) usize {
    if (out.len == 0) return 0;
    if (so_teste.load(.acquire)) {
        out[0] = Item.de(.teste, 0, "larperCord test screen", teste_w, teste_h);
        return 1;
    }
    if (comptime windows) {
        var itens: [32]win.Item = undefined;
        const n = win.lista(itens[0..@min(out.len, itens.len)]);
        for (itens[0..n], 0..) |*x, i| out[i] = Item.de(if (x.monitor) .monitor else .janela, x.handle, x.nomeSlice(), x.w, x.h);
        return n;
    }
    return 0;
}

pub const Erro = error{ SemSuporte, SemPortal, SemPipewire, Cancelou, Falhou, Parou };

/// A tela de teste no ritmo pedido.
const Teste = struct {
    px: []u8,
    n: u32 = 0,
    desenhada: bool = false,
    proximo_ms: i64 = 0,
    inicio_ms: i64 = 0,
};

pub const Captura = struct {
    gpa: std.mem.Allocator,
    qps: u32,
    teste: ?Teste = null,
    sessao: if (linux) ?portal.Sessao else void = if (linux) null else {},
    video: if (linux) ?*pw.Video else void = if (linux) null else {},
    janela: if (windows) ?*win.Captura else void = if (windows) null else {},

    /// Abre (no Linux, o portal mostra a escolha do sistema: pode demorar o tempo da pessoa;
    /// `parar` desiste). `token`: o da escolha lembrada da última vez.
    pub fn abre(gpa: std.mem.Allocator, origem: Item, qps: u32, token_salvo: []const u8, parar: *const std.atomic.Value(bool)) Erro!Captura {
        var c: Captura = .{ .gpa = gpa, .qps = @max(qps, 1) };
        if (so_teste.load(.acquire) or origem.tipo == .teste) {
            const px = gpa.alloc(u8, teste_w * teste_h * 4) catch return error.Falhou;
            c.teste = .{ .px = px };
            return c;
        }
        if (comptime linux) {
            var s = portal.escolhe(token_salvo, parar) catch |e| return switch (e) {
                error.Cancelou => error.Cancelou,
                error.Parou => error.Parou,
                error.SemDbus, error.SemPortal => error.SemPortal,
                else => error.Falhou,
            };
            const fd = s.fd;
            s.fd = -1;
            c.video = pw.Video.abre(gpa, fd, s.node, c.qps) catch {
                s.fecha();
                return error.SemPipewire;
            };
            c.sessao = s;
            return c;
        } else if (comptime windows) {
            c.janela = win.Captura.abre(gpa, .{ .monitor = origem.tipo == .monitor, .handle = @intCast(origem.id) }) catch return error.Falhou;
            return c;
        } else {
            return error.SemSuporte;
        }
    }

    pub fn fecha(c: *Captura) void {
        if (c.teste) |t| c.gpa.free(t.px);
        c.teste = null;
        if (comptime linux) {
            if (c.video) |v| v.fecha();
            c.video = null;
            if (c.sessao) |*s| s.fecha();
            c.sessao = null;
        }
        if (comptime windows) {
            if (c.janela) |j| j.fecha(c.gpa);
            c.janela = null;
        }
    }

    /// O token novo da escolha lembrada (vazio: nenhum).
    pub fn token(c: *const Captura) []const u8 {
        if (comptime linux) if (c.sessao) |*s| return s.tokenSlice();
        return "";
    }

    /// A captura acabou sem a gente pedir (o botão de parar do sistema, a janela fechou).
    pub fn acabou(c: *const Captura) bool {
        if (comptime linux) if (c.video) |v| {
            const s = v.situacao.load(.acquire);
            return s == .acabou or s == .falhou;
        };
        if (comptime windows) if (c.janela) |j| return j.acabou;
        return false;
    }

    /// Chama `f(ctx, lido)` com o quadro mais novo, se há um desde a última vez.
    pub fn comQuadro(c: *Captura, agora_ms: i64, ctx: anytype, comptime f: fn (@TypeOf(ctx), tf.Lido) void) bool {
        if (c.teste) |*t| {
            if (agora_ms < t.proximo_ms) return false;
            const intervalo: i64 = @divTrunc(1000, @as(i64, c.qps));
            if (t.inicio_ms == 0) t.inicio_ms = agora_ms;
            t.proximo_ms = @max(t.proximo_ms + intervalo, agora_ms - intervalo);
            const passo = teste_w * 4;
            if (!t.desenhada) {
                tf.padraoTela(t.px, teste_w, teste_h, passo, t.n, agora_ms - t.inicio_ms);
                t.desenhada = true;
            } else tf.atualizaTela(t.px, teste_w, teste_h, passo, t.n, agora_ms - t.inicio_ms);
            t.n +%= 1;
            f(ctx, .{ .q = .{ .px = t.px, .w = teste_w, .h = teste_h, .passo = passo, .formato = .bgrx }, .recorte = null });
            return true;
        }
        if (comptime linux) if (c.video) |v| return v.comQuadro(ctx, f);
        if (comptime windows) if (c.janela) |j| return j.comQuadro(ctx, f);
        return false;
    }
};

/// O som que vai junto com a tela.
pub const Som = struct {
    gpa: std.mem.Allocator,
    fila: *tela_audio.Fila,
    trava: *tela_audio.Trava,
    /// O tom de teste: quantas amostras já saíram e desde quando.
    teste: bool = false,
    feitas: u64 = 0,
    inicio_ms: i64 = 0,
    pw_som: if (linux) ?*pw.Som else void = if (linux) null else {},
    win_som: if (windows) ?*som_win.Som else void = if (windows) null else {},

    pub fn abre(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava) Erro!Som {
        var s: Som = .{ .gpa = gpa, .fila = fila, .trava = trava };
        if (so_teste.load(.acquire)) {
            s.teste = true;
            return s;
        }
        if (comptime linux) {
            s.pw_som = pw.Som.abre(gpa, fila, trava) catch return error.SemPipewire;
            return s;
        } else if (comptime windows) {
            s.win_som = som_win.Som.abre(gpa, fila, trava) catch return error.Falhou;
            return s;
        } else return error.SemSuporte;
    }

    pub fn fecha(s: *Som) void {
        if (comptime linux) {
            if (s.pw_som) |x| x.fecha();
            s.pw_som = null;
        }
        if (comptime windows) {
            if (s.win_som) |x| x.fecha(s.gpa);
            s.win_som = null;
        }
    }

    /// A cada volta da thread da tela: o WASAPI lido aqui; o tom de teste até agora.
    pub fn poll(s: *Som, agora_ms: i64) void {
        if (s.teste) {
            if (s.inicio_ms == 0) s.inicio_ms = agora_ms;
            const devidas: u64 = @intCast(@divTrunc((agora_ms - s.inicio_ms) * tela_audio.taxa, 1000));
            var q: [tela_audio.quadro_len]i16 = undefined;
            while (s.feitas + tela_audio.por_quadro <= devidas) {
                tela_audio.tom(&q, s.feitas);
                s.feitas += tela_audio.por_quadro;
                s.trava.lock();
                s.fila.poe(&q);
                s.trava.unlock();
            }
            return;
        }
        if (comptime windows) if (s.win_som) |x| x.poll();
    }
};
