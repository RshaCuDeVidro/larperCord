//! A tela do computador para compartilhar, igual para os dois sistemas: no Linux, o portal
//! (a escolha é do próprio sistema) e o PipeWire; no Windows, a lista de monitores e
//! janelas daqui, a Duplicação do DXGI (monitor) e o Windows Graphics Capture (janela), com
//! o caminho pela placa de vídeo no monitor (platform/tela_win.zig). E o som que vai junto
//! (o monitor da saída no PipeWire, o loopback do WASAPI), ou o de um programa só: no Windows
//! o da janela compartilhada, no Linux o escolhido no painel (`listaApps`, core/som_app.zig).
//!
//! E a tela de teste (core/tela_formato.zig) com o tom de teste: com `so_teste` ligado (a
//! demonstração, o QA, os prints, a janela fora da tela) nenhuma tela, janela, portal,
//! PipeWire ou saída de som de verdade é aberta nem listada, nunca.
const std = @import("std");
const builtin = @import("builtin");
const tf = @import("../core/tela_formato.zig");
const tela_audio = @import("../core/tela_audio.zig");
const tela_som = @import("../core/tela_som.zig");
const som_app = @import("../core/som_app.zig");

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
/// O painel deixa escolher o programa cujo som vai (Linux: o portal não diz de quem é a
/// janela). No Windows o programa é o da janela compartilhada, sem escolha.
pub const som_por_app = linux;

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

/// Um quadro que já está na placa de vídeo (Windows, o monitor pelo DXGI): devolvido com
/// `Captura.soltaPlaca` (core/tela_vigia.zig `Vagas`).
pub const QuadroPlaca = if (windows) win.QuadroPlaca else struct { slot: *anyopaque, dev: u64, pitch: u32, w: u32, h: u32, previa: ?[]const u8 = null, previa_w: u32 = 0, previa_h: u32 = 0 };
/// O retângulo que sai de cada quadro da placa (Windows): quem codifica diz o tamanho.
pub const RectFn = if (windows) win.RectFn else *const fn () callconv(.c) void;
/// O estado dos slots da placa (o vigia e o registro).
pub const EstadoPlaca = if (windows) win.Estado else struct { acquired: c_int = 0, starved: c_int = 0, gpu_on: c_int = 0, gpu_failed: c_int = 0, retry: c_int = 0, n_slots: c_int = 0, held: [8]c_int = @splat(0) };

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
    /// `parar` desiste). `token`: o da escolha lembrada da última vez. `cursor`: o cursor
    /// aparece na imagem (no Linux, pedido ao portal, se ele deixa escolher).
    pub fn abre(gpa: std.mem.Allocator, origem: Item, qps: u32, token_salvo: []const u8, parar: *const std.atomic.Value(bool), cursor: bool) Erro!Captura {
        var c: Captura = .{ .gpa = gpa, .qps = @max(qps, 1) };
        if (so_teste.load(.acquire) or origem.tipo == .teste) {
            const px = gpa.alloc(u8, teste_w * teste_h * 4) catch return error.Falhou;
            c.teste = .{ .px = px };
            return c;
        }
        if (comptime linux) {
            var s = portal.escolhe(token_salvo, parar, cursor) catch |e| return switch (e) {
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
            c.janela = win.Captura.abre(gpa, .{ .monitor = origem.tipo == .monitor, .handle = @intCast(origem.id) }, cursor) catch return error.Falhou;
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

    /// O caminho pela placa da NVIDIA (Windows, monitor): os quadros chegam em `fp` como
    /// ponteiros CUDA do contexto de `cg` (platform/hwenc.zig `Cuda`). true: ligou.
    pub fn ligaCuda(c: *Captura, cg: *anyopaque, rect: RectFn) bool {
        if (comptime windows) if (c.janela) |j| return j.ligaCuda(cg, rect);
        return false;
    }

    /// O caminho pela placa da Intel/AMD (Windows, monitor): texturas NV12 do dispositivo
    /// devolvido, que o Media Foundation abre junto. null: não ligou.
    pub fn ligaD3d(c: *Captura, rect: RectFn) ?*anyopaque {
        if (comptime windows) if (c.janela) |j| return j.ligaD3d(rect);
        return null;
    }

    pub fn desligaPlaca(c: *Captura) void {
        if (comptime windows) if (c.janela) |j| j.desligaPlaca();
    }

    pub fn placaFalhou(c: *Captura) bool {
        if (comptime windows) if (c.janela) |j| return j.placaFalhou();
        return false;
    }

    pub fn soltaPlaca(c: *Captura, slot: *anyopaque) void {
        if (comptime windows) if (c.janela) |j| j.soltaPlaca(slot);
    }

    pub fn soltaTudo(c: *Captura) void {
        if (comptime windows) if (c.janela) |j| j.soltaTudo();
    }

    pub fn limpaPlaca(c: *Captura) void {
        if (comptime windows) if (c.janela) |j| j.limpa();
    }

    pub fn estadoPlaca(c: *Captura) EstadoPlaca {
        if (comptime windows) if (c.janela) |j| return j.estado();
        return .{};
    }

    /// Chama `f(ctx, lido)` com o quadro mais novo, se há um desde a última vez (ou
    /// `fp(ctx, quadro)`, com o caminho pela placa ligado).
    pub fn comQuadro(c: *Captura, agora_ms: i64, ctx: anytype, comptime f: fn (@TypeOf(ctx), tf.Lido) void, comptime fp: fn (@TypeOf(ctx), QuadroPlaca) void) bool {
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
        if (comptime windows) if (c.janela) |j| return j.comQuadro(ctx, f, fp);
        return false;
    }
};

/// De quem é o som que vai junto: a janela compartilhada (Windows) e o programa escolhido
/// (Linux).
pub const AlvoSom = som_app.Alvo;

/// O que o painel de começar diz que vai no som (no ar, vale o que abriu de verdade).
pub const Previsto = struct {
    tipo: tela_som.Modo.Tipo = .nenhum,
    app: tela_som.Nome = .{},
    /// Windows, uma janela cujo programa não vai sozinho: o porquê (o painel avisa).
    recusa: tela_som.Motivo = .{},
};

/// O som que vai com `origem` (Windows: pelo build e pelo programa da janela) ou com o
/// programa `app` escolhido (Linux). Na thread da interface: só pergunta, não abre nada.
pub fn somPrevisto(origem: Item, app: []const u8) Previsto {
    if (so_teste.load(.acquire) or origem.tipo == .teste) return .{ .tipo = .teste };
    if (comptime windows) {
        const a = if (origem.tipo == .janela) som_win.appDaJanela(@intCast(origem.id)) else null;
        const tipo = som_app.previstoWindows(som_win.buildWindows(), if (a) |x| x.pid else 0, som_win.pidNosso());
        const recusa: tela_som.Motivo = if (a) |x| .de(x.recusa, @bitCast(x.pid_janela)) else .{};
        return .{ .tipo = tipo, .app = if (tipo == .processo_app) a.?.nome else .{}, .recusa = if (tipo == .processos) recusa else .{} };
    }
    if (app.len > 0) return .{ .tipo = .pipewire_app, .app = .de(app) };
    return .{ .tipo = .pipewire };
}

// --- Os programas tocando som (Linux, a escolha do painel) --------------------------------

var apps: if (linux) ?*pw.Apps else void = if (linux) null else {};
var apps_uso_ms: i64 = 0;
var apps_falhou_ms: i64 = 0;
/// Quando a observação abriu (o registro do PipeWire ainda chega no primeiro segundo).
var apps_aberto_ms: i64 = 0;

/// Há quanto tempo a observação dos programas abriu (null: não está aberta).
pub fn appsAbertaHa(agora_ms: i64) ?i64 {
    if (comptime !linux) return null;
    if (apps == null) return null;
    return agora_ms - apps_aberto_ms;
}

/// Os programas com stream de saída de som agora, sem o larperCord, para a escolha do painel.
/// A primeira chamada liga a observação do registro do PipeWire, que segue enquanto o painel
/// pede (`appsSolta`). Nunca com `so_teste`. Só na thread da interface.
pub fn listaApps(out: *som_app.Lista, agora_ms: i64) void {
    out.n = 0;
    if (comptime !linux) return;
    if (so_teste.load(.acquire)) return;
    apps_uso_ms = agora_ms;
    if (apps == null) {
        // Sem PipeWire: tenta de novo daqui a 5 s, não a cada quadro.
        if (apps_falhou_ms != 0 and agora_ms - apps_falhou_ms < 5000) return;
        apps = pw.Apps.abre(std.heap.c_allocator) catch {
            apps_falhou_ms = agora_ms;
            std.log.info("tela: a lista dos programas tocando som não abriu (sem PipeWire?)", .{});
            return;
        };
        apps_aberto_ms = agora_ms;
    }
    apps.?.lista(out);
}

/// A cada quadro: a observação que o painel não pede há 3 s fecha (o painel fechou, ou a
/// escolha sumiu).
pub fn appsSolta(agora_ms: i64) void {
    if (comptime !linux) return;
    if (apps == null or agora_ms - apps_uso_ms < 3000) return;
    appsFecha();
}

pub fn appsFecha() void {
    if (comptime !linux) return;
    if (apps) |a| a.fecha();
    apps = null;
}

/// O som que vai junto com a tela.
pub const Som = struct {
    gpa: std.mem.Allocator,
    fila: *tela_audio.Fila,
    trava: *tela_audio.Trava,
    cont: *tela_som.Contagem,
    /// O tom de teste: quantas amostras já saíram e desde quando.
    teste: bool = false,
    feitas: u64 = 0,
    inicio_ms: i64 = 0,
    pw_som: if (linux) ?*pw.Som else void = if (linux) null else {},
    win_som: if (windows) ?*som_win.Som else void = if (windows) null else {},

    /// Abre a captura do som de `alvo`. Na falha, o passo e o código em `ab.motivo`;
    /// abrindo, como em `ab.modo` (core/tela_som.zig).
    pub fn abre(gpa: std.mem.Allocator, fila: *tela_audio.Fila, trava: *tela_audio.Trava, cont: *tela_som.Contagem, ab: *tela_som.Abertura, alvo: AlvoSom) Erro!Som {
        var s: Som = .{ .gpa = gpa, .fila = fila, .trava = trava, .cont = cont };
        if (so_teste.load(.acquire)) {
            s.teste = true;
            ab.modo = .{ .tipo = .teste, .hz = tela_audio.taxa, .canais = tela_audio.canais, .bits = 16 };
            return s;
        }
        if (comptime linux) {
            s.pw_som = (if (alvo.app.len > 0) pw.Som.abreApp(gpa, fila, trava, cont, ab, alvo.app) else pw.Som.abre(gpa, fila, trava, cont, ab)) catch return error.SemPipewire;
            return s;
        } else if (comptime windows) {
            // O programa da janela agora (a janela pode ter fechado e aberto outra no meio).
            const app = if (alvo.janela != 0) som_win.appDaJanela(@intCast(alvo.janela)) else null;
            if (app) |x| if (x.recusa != .nenhum) std.log.info("tela: o programa da janela compartilhada não vai sozinho ({s}, pid {d}): vai tudo menos o larperCord", .{ x.recusa.nome(), x.pid_janela });
            s.win_som = som_win.Som.abre(gpa, fila, trava, cont, ab, app) catch return error.Falhou;
            return s;
        } else return error.SemSuporte;
    }

    /// Linux, com um programa escolhido: se ele toca, parou ou não tem stream agora (null:
    /// todo o som, ou outro sistema).
    pub fn appEstado(s: *const Som) ?som_app.AppEstado {
        if (comptime linux) if (s.pw_som) |x| return x.appEstado();
        return null;
    }

    /// Linux, com um programa escolhido, para o registro: os streams dele, quantos tocam, as
    /// ligações feitas e as recusadas.
    pub fn contasApp(s: *const Som) ?[4]u32 {
        if (comptime linux) if (s.pw_som) |x| return x.contasApp();
        return null;
    }

    pub fn fecha(s: *Som) void {
        if (comptime linux) {
            if (s.pw_som) |x| x.fecha();
            s.pw_som = null;
        }
        if (comptime windows) {
            if (s.win_som) |x| x.fecha();
            s.win_som = null;
        }
    }

    /// A cada volta da thread da tela: o tom de teste até agora; no Windows, se a thread da
    /// captura parou; no Linux, se o stream do PipeWire deu erro. null: segue; senão, o
    /// porquê (quem chama fecha e abre de novo).
    pub fn poll(s: *Som, agora_ms: i64) ?tela_som.Motivo {
        if (s.teste) {
            if (s.inicio_ms == 0) s.inicio_ms = agora_ms;
            const devidas: u64 = @intCast(@divTrunc((agora_ms - s.inicio_ms) * tela_audio.taxa, 1000));
            var q: [tela_audio.quadro_len]i16 = undefined;
            while (s.feitas + tela_audio.por_quadro <= devidas) {
                tela_audio.tom(&q, s.feitas);
                s.feitas += tela_audio.por_quadro;
                s.cont.um(.pacotes);
                s.cont.soma(.quadros, tela_audio.por_quadro);
                s.trava.lock();
                s.fila.poe(&q);
                s.trava.unlock();
            }
            return null;
        }
        if (comptime windows) if (s.win_som) |x| return x.poll();
        if (comptime linux) if (s.pw_som) |x| return x.confere();
        return null;
    }
};
