//! Comprimir um anexo no próprio larperCord: um arquivo que passou do limite do Discord na
//! conversa aberta (ou um da bandeja, pelo botão "Comprimir") abre esta janela com o que ele
//! é, o tamanho, o limite e o que vai sair, com antes e depois. O padrão já cabe: basta um
//! clique. Os ajustes: tamanho máximo, formato, qualidade e resolução de uma imagem;
//! resolução, quadros por segundo, corte e som de um vídeo; tamanho e resolução de um GIF.
//!
//! O trabalho é de ui/comprimir_motor.zig (uma thread, um arquivo por vez). Mandada
//! comprimir, a janela pode fechar: o arquivo vira um cartão na bandeja com o andamento
//! (clique reabre, × cancela). Quem entrega na bandeja é app_comprimir.zig, e só na conversa
//! em que o arquivo foi anexado: noutra, ele espera a pessoa voltar. Nada é enviado sozinho
//! e o arquivo original nunca muda.
//!
//! Com "Comprimir sozinho" (Configurações → Recursos), a janela não abre: vai direto para o
//! cartão, com o padrão.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const moldura = @import("moldura.zig");
const anim = @import("anim.zig");
const state = @import("state.zig");
const motor = @import("comprimir_motor.zig");
const cp = @import("../core/compressao.zig");
const types = @import("../core/types.zig");
const temporarios = @import("../platform/temporarios.zig");
const sys = @import("../platform/sys.zig");
const get = @import("../net/ffmpeg_get.zig");
const formatSize = @import("attachments.zig").formatSize;
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// Dá para comprimir aqui (no navegador não há threads nem o FFmpeg).
pub fn ligado(st: *const state.State) bool {
    return !sys.web and st.settings.comprimir_anexos;
}

const Fase = enum {
    /// Abrindo para medir.
    olhando,
    /// Medido, esperando a pessoa (ou não deu para medir: `falha`).
    pronto,
    na_fila,
    fazendo,
    /// Comprimido, esperando entrar na bandeja.
    feito,
};

const Saiu = struct {
    path: [:0]u8,
    size: u64,
    w: u32,
    h: u32,
    qualidade: u8,
    formato: cp.Formato,
    /// As opções com que foi feito.
    op: motor.Opcoes,
};

const Imagem = struct {
    previa: ?motor.Previa = null,
    tex: ?*c.SDL_Texture = null,

    fn trocar(i: *Imagem, p: ?motor.Previa) void {
        if (i.previa) |x| x.soltar();
        jogarFora(i.tex);
        i.* = .{ .previa = p };
    }

    fn textura(i: *Imagem, ctx: *d.Ctx) ?*c.SDL_Texture {
        if (i.tex) |t| return t;
        const p = i.previa orelse return null;
        const r = ctx.images.renderer orelse return null;
        const t = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(p.w), @intCast(p.h)) orelse return null;
        _ = c.SDL_SetTextureScaleMode(t, c.SDL_SCALEMODE_LINEAR);
        _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
        _ = c.SDL_UpdateTexture(t, null, p.px.ptr, @intCast(p.w * 4));
        ctx.images.texture_changed = true;
        i.tex = t;
        return t;
    }
};

const Item = struct {
    id: u32,
    path: [:0]u8,
    nome: []u8,
    tamanho: u64,
    tipo: cp.Tipo,
    limite: u64,
    canal: Id,
    conta: Id,
    /// Já está na bandeja: o comprimido entra no lugar dele.
    bandeja: bool,
    /// Ainda sendo ajustado na janela: fechar a janela larga o arquivo.
    na_janela: bool,
    /// Comprimir assim que medir, sem perguntar.
    sozinho: bool = false,
    fase: Fase = .olhando,
    op: motor.Opcoes = .{},
    mexeu_ms: i64 = 0,
    falha: ?motor.Falha = null,
    longo_s: u32 = 0,
    sobre: motor.Sobre = .{},
    antes: Imagem = .{},
    depois: Imagem = .{},
    saiu: ?Saiu = null,
    /// O momento do vídeo que a prévia mostra.
    quadro_ms: u64 = 0,
    /// O aviso de "pronto em outro canal" já saiu.
    avisado: bool = false,

    fn largarSaida(i: *Item) void {
        if (i.saiu) |s| {
            temporarios.apagar(s.path);
            alloc.free(s.path);
        }
        i.saiu = null;
        i.depois.trocar(null);
    }

    fn atual(i: *const Item) bool {
        return if (i.saiu) |s| std.meta.eql(s.op, i.op) else false;
    }

    fn medido(i: *const Item) bool {
        return i.fase != .olhando and i.sobre.w > 0;
    }
};

const max_itens = 10;
var itens: std.ArrayList(*Item) = .empty;
var prox_id: u32 = 1;
/// A janela: de que conversa são os arquivos dela, e qual está escolhido.
var janela_canal: Id = 0;
var escolhido: u32 = 0;
var divisor: f32 = 0.5;
var rolagem: f32 = 0;
var altura_painel: f32 = 0;
var mudou = false;
/// O download do FFmpeg que a janela viu acabar (mede de novo uma vez).
var ffmpeg_fase: get.Phase = .idle;

pub fn init(wake: u32) void {
    motor.init(wake);
}

// --- Texturas que saem no próximo quadro ------------------------------------------------

var lixo: [24]?*c.SDL_Texture = @splat(null);

fn jogarFora(t: ?*c.SDL_Texture) void {
    const tex = t orelse return;
    for (&lixo) |*s| if (s.* == null) {
        s.* = tex;
        return;
    };
    c.SDL_DestroyTexture(tex);
}

fn esvaziarLixo() void {
    for (&lixo) |*s| if (s.*) |t| {
        c.SDL_DestroyTexture(t);
        s.* = null;
    };
}

/// Antes de qualquer desenho do quadro: a janela fechou, os arquivos que só estavam nela saem.
pub fn varrer(st: *const state.State) void {
    esvaziarLixo();
    if (janela_canal == 0 or st.popup == .comprimir) return;
    janela_canal = 0;
    var i = itens.items.len;
    while (i > 0) {
        i -= 1;
        if (itens.items[i].na_janela) tirar(i);
    }
    // As prévias não servem mais para nada; o cartão só mostra o andamento.
    for (itens.items) |it| {
        it.antes.trocar(null);
        it.depois.trocar(null);
    }
    motor.esquecer();
}

/// O renderizador vai embora: as texturas voltam dos pixels no próximo desenho.
pub fn dropTexture() void {
    esvaziarLixo();
    for (itens.items) |it| for ([_]*Imagem{ &it.antes, &it.depois }) |im| {
        if (im.tex) |t| c.SDL_DestroyTexture(t);
        im.tex = null;
    };
}

pub fn shutdown() void {
    motor.parar();
    while (itens.items.len > 0) tirar(itens.items.len - 1);
    itens.clearAndFree(alloc);
    motor.shutdown();
    esvaziarLixo();
}

/// A conta saiu: nada do que era dela continua.
pub fn reset() void {
    while (itens.items.len > 0) tirar(itens.items.len - 1);
}

// --- Os arquivos --------------------------------------------------------------------------

pub const Novo = struct {
    path: []const u8,
    tamanho: u64,
    tipo: cp.Tipo,
    limite: u64,
    canal: Id,
    conta: Id,
    bandeja: bool = false,
};

/// Põe um arquivo para comprimir. `sozinho`: sem perguntar. false = não coube na lista.
pub fn adicionar(n: Novo, sozinho: bool) bool {
    for (itens.items) |it| if (it.canal == n.canal and std.mem.eql(u8, it.path, n.path)) return true;
    if (itens.items.len >= max_itens) return false;
    const it = alloc.create(Item) catch return false;
    const path = alloc.dupeSentinel(u8, n.path, 0) catch {
        alloc.destroy(it);
        return false;
    };
    const nome = alloc.dupe(u8, std.fs.path.basename(n.path)) catch {
        alloc.free(path);
        alloc.destroy(it);
        return false;
    };
    it.* = .{
        .id = prox_id,
        .path = path,
        .nome = nome,
        .tamanho = n.tamanho,
        .tipo = n.tipo,
        .limite = n.limite,
        .canal = n.canal,
        .conta = n.conta,
        .bandeja = n.bandeja,
        .na_janela = !sozinho,
        .sozinho = sozinho,
        .op = .{ .alvo = cp.alvoInicial(n.tamanho, n.limite) },
    };
    itens.append(alloc, it) catch {
        alloc.free(path);
        alloc.free(nome);
        alloc.destroy(it);
        return false;
    };
    prox_id +%= 1;
    mudou = true;
    return true;
}

/// Abre a janela com os arquivos da conversa `canal`.
pub fn abrir(st: *state.State, canal: Id) void {
    if (st.popup == .comprimir and janela_canal == canal) return;
    janela_canal = canal;
    escolhido = 0;
    divisor = 0.5;
    rolagem = 0;
    st.popup = .comprimir;
}

fn tirar(i: usize) void {
    const it = itens.orderedRemove(i);
    if (motor.andando()) |t| if (t.id == it.id) motor.parar();
    it.largarSaida();
    it.antes.trocar(null);
    // Colado (ou editado) e nunca entrou na bandeja: era só nosso.
    if (!it.bandeja and types.isPastedFile(it.path)) temporarios.apagar(it.path);
    alloc.free(it.path);
    alloc.free(it.nome);
    alloc.destroy(it);
    mudou = true;
}

/// O arquivo saiu da bandeja: não há mais o que comprimir.
pub fn largarArquivo(path: []const u8) void {
    var i = itens.items.len;
    while (i > 0) {
        i -= 1;
        const it = itens.items[i];
        if (it.bandeja and std.mem.eql(u8, it.path, path)) tirar(i);
    }
}

fn porId(id: u32) ?*Item {
    for (itens.items) |it| if (it.id == id) return it;
    return null;
}

/// Tem arquivo desta conversa ainda sendo comprimido (a mensagem espera por ele).
pub fn trabalhando(canal: Id) bool {
    // A bandeja é a mesma em toda conversa: um arquivo dela segura o envio em qualquer uma.
    for (itens.items) |it| if ((it.canal == canal or it.bandeja) and !it.na_janela and it.falha == null) return true;
    return false;
}

/// Quantos arquivos desta conversa ainda vão entrar na bandeja (contam para os 10).
pub fn aCaminho(canal: Id) usize {
    var n: usize = 0;
    for (itens.items) |it| if (it.canal == canal and !it.bandeja) {
        n += 1;
    };
    return n;
}

/// Um arquivo pronto para a bandeja (app_comprimir.zig). Os textos são de quem recebe
/// (`soltar`), menos `path`, que passa para a bandeja.
pub const Pronto = struct {
    path: [:0]u8,
    size: u64,
    w: u32,
    h: u32,
    tipo: cp.Tipo,
    conta: Id,
    /// O arquivo da bandeja em cujo lugar ele entra (null = entra no fim).
    no_lugar: ?[:0]u8,
    /// O original era uma imagem colada, só nossa.
    era_nosso: ?[:0]u8,
    antes: u64,

    pub fn soltar(p: Pronto) void {
        if (p.no_lugar) |x| alloc.free(x);
        if (p.era_nosso) |x| alloc.free(x);
    }
};

/// O próximo pronto para a conversa `canal`, na ordem em que foram anexados. `cabe`: a
/// bandeja tem lugar para mais um.
pub fn tirarPronto(canal: Id, cabe: bool) ?Pronto {
    for (itens.items, 0..) |it, i| {
        if ((it.canal != canal and !it.bandeja) or it.na_janela) continue;
        if (it.fase != .feito) {
            // Um que falhou não segura os outros.
            if (it.falha != null) continue;
            return null;
        }
        if (!it.bandeja and !cabe) return null;
        const s = it.saiu.?;
        it.saiu = null;
        const nosso = !it.bandeja and types.isPastedFile(it.path);
        const r: Pronto = .{
            .path = s.path,
            .size = s.size,
            .w = s.w,
            .h = s.h,
            .tipo = it.tipo,
            .conta = it.conta,
            .no_lugar = if (it.bandeja) it.path else null,
            .era_nosso = if (nosso) it.path else null,
            .antes = it.tamanho,
        };
        _ = itens.orderedRemove(i);
        it.antes.trocar(null);
        it.depois.trocar(null);
        if (!it.bandeja and !nosso) alloc.free(it.path);
        alloc.free(it.nome);
        alloc.destroy(it);
        mudou = true;
        return r;
    }
    return null;
}

/// O canal de um pronto que espera noutra conversa e ainda não foi avisado.
pub fn avisarPronto(aberto: Id) ?Id {
    for (itens.items) |it| if (it.fase == .feito and !it.avisado and !it.bandeja and it.canal != aberto) {
        it.avisado = true;
        return it.canal;
    };
    return null;
}

/// Os arquivos de conversas que não existem mais.
pub fn largarSem(ctx: anytype, comptime existe: fn (@TypeOf(ctx), Id) bool) void {
    var i = itens.items.len;
    while (i > 0) {
        i -= 1;
        if (!existe(ctx, itens.items[i].canal)) tirar(i);
    }
}

pub fn vazio() bool {
    return itens.items.len == 0 and motor.andando() == null;
}

/// O que falhou por último sem a janela aberta (para o aviso).
var falhou_fora: ?motor.Falha = null;

pub fn falhouFora() ?motor.Falha {
    defer falhou_fora = null;
    return falhou_fora;
}

// --- O andamento ---------------------------------------------------------------------------

/// Quanto as opções ficam paradas antes de a prévia ser refeita.
const espera_previa_ms: i64 = 350;

/// Thread da interface, a cada volta do laço. true = a tela muda.
pub fn pump(st: *state.State, now_ms: i64) bool {
    defer mudou = false;
    if (motor.colher()) |t| {
        colhido(t);
        t.soltar();
        mudou = true;
    }
    if (ffmpeg_fase != get.phase()) {
        ffmpeg_fase = get.phase();
        if (ffmpeg_fase == .done) medirDeNovo();
        mudou = true;
    }
    if (itens.items.len > 0) agendar(st, now_ms);
    if (st.popup == .comprimir and janela_canal != 0) {
        const sobra = for (itens.items) |it| {
            if (it.canal == janela_canal and (it.na_janela or it.fase != .feito)) break true;
        } else false;
        if (!sobra) {
            st.popup = .none;
            st.focus_input = true;
            mudou = true;
        }
    }
    return mudou;
}

/// Os que não tinham FFmpeg: olha de novo.
fn medirDeNovo() void {
    for (itens.items) |it| if (it.falha) |f| if (f == .sem_ffmpeg or f == .sem_codificador) {
        it.falha = null;
        it.fase = .olhando;
    };
    mudou = true;
}

fn colhido(t: *motor.Trabalho) void {
    const it = porId(t.id) orelse return;
    const r = &t.res;
    const parou = r.falha == .parou;
    switch (t.pedido) {
        .sondar => {
            if (parou) return;
            it.falha = r.falha;
            it.fase = .pronto;
            if (r.falha != null) {
                if (!it.na_janela) {
                    if (janela_canal == it.canal) it.na_janela = true else falhou_fora = r.falha;
                }
                return;
            }
            it.sobre = r.sobre;
            it.antes.trocar(r.previa);
            r.previa = null;
            if (it.sozinho) it.fase = .na_fila;
        },
        .quadro => |ms| {
            it.quadro_ms = ms;
            if (r.previa) |p| it.antes.trocar(p);
            r.previa = null;
        },
        .comprimir => |op| {
            const fazendo = it.fase == .fazendo;
            if (parou) {
                // Trocou a opção ou cancelou; mandado de novo, começa outra vez.
                if (fazendo) it.fase = .na_fila;
                return;
            }
            if (r.falha) |f| {
                if (!std.meta.eql(op, it.op)) return;
                it.falha = f;
                it.longo_s = r.longo_s;
                it.fase = .pronto;
                it.largarSaida();
                // Com a janela aberta, volta aos ajustes com o motivo; fechada, um aviso.
                if (janela_canal == it.canal) it.na_janela = true else if (fazendo) falhou_fora = f;
                return;
            }
            it.largarSaida();
            it.saiu = .{ .path = r.path.?, .size = r.size, .w = r.w, .h = r.h, .qualidade = r.qualidade, .formato = r.formato, .op = op };
            r.path = null;
            it.depois.trocar(r.previa);
            r.previa = null;
            if (fazendo) it.fase = if (it.atual()) .feito else .na_fila;
        },
    }
}

fn agendar(st: *const state.State, now_ms: i64) void {
    if (motor.andando()) |t| {
        // Uma prévia com opções que já mudaram, ou no caminho de quem foi mandado comprimir.
        const it = porId(t.id) orelse return motor.parar();
        if (it.fase == .fazendo) return;
        switch (t.pedido) {
            .comprimir => |op| if (!std.meta.eql(op, it.op)) return motor.parar(),
            .quadro => {},
            .sondar => return,
        }
        for (itens.items) |o| if (o.fase == .na_fila) {
            // Já é o que ele quer: vira o trabalho de verdade.
            if (o == it and t.pedido == .comprimir) it.fase = .fazendo else motor.parar();
            return;
        };
        return;
    }
    for (itens.items) |it| if (it.fase == .olhando) {
        if (!motor.comecar(it.id, it.path, it.nome, it.tipo, it.tamanho, it.sobre, .sondar)) {
            it.falha = .nao_abriu;
            it.fase = .pronto;
        }
        return;
    };
    for (itens.items) |it| if (it.fase == .na_fila) {
        if (it.atual()) {
            it.fase = .feito;
            mudou = true;
            continue;
        }
        if (motor.comecar(it.id, it.path, it.nome, it.tipo, it.tamanho, it.sobre, .{ .comprimir = it.op })) {
            it.fase = .fazendo;
        } else {
            it.falha = .nao_abriu;
            it.fase = .pronto;
        }
        mudou = true;
        return;
    };
    // Sem nada mandado: a prévia do arquivo escolhido na janela.
    if (st.popup != .comprimir or c.ImGui_IsMouseDown(0)) return;
    const it = porId(escolhido) orelse return;
    if (!it.na_janela or it.fase != .pronto or it.falha != null or it.sobre.w == 0) return;
    if (it.tipo == .video) {
        if (it.quadro_ms == it.op.ini_ms) return;
        if (now_ms < it.mexeu_ms + espera_previa_ms) return;
        // Não deu para tirar o quadro: não insiste.
        if (!motor.comecar(it.id, it.path, it.nome, it.tipo, it.tamanho, it.sobre, .{ .quadro = it.op.ini_ms })) it.quadro_ms = it.op.ini_ms;
        return;
    }
    if (!it.tipo.imagem() or it.atual() or now_ms < it.mexeu_ms + espera_previa_ms) return;
    if (!motor.comecar(it.id, it.path, it.nome, it.tipo, it.tamanho, it.sobre, .{ .comprimir = it.op })) it.falha = .nao_abriu;
}

/// 0 a 1 do arquivo `it`, contando as passadas repetidas como o fim que se afasta.
fn andamento(it: *const Item) f32 {
    if (it.fase == .feito) return 1;
    const t = motor.andando() orelse return 0;
    if (t.id != it.id or it.fase != .fazendo) return 0;
    return @as(f32, @floatFromInt(t.progresso.load(.acquire))) / 1000;
}

fn passadaDe(it: *const Item) u32 {
    const t = motor.andando() orelse return 0;
    return if (t.id == it.id) t.passada.load(.acquire) else 0;
}

/// Manda comprimir tudo que está na janela e deu para medir (o que ainda está abrindo vai
/// assim que abrir). O que não dá fica na janela, com o motivo.
fn mandar() void {
    for (itens.items) |it| if (it.canal == janela_canal and it.na_janela and (serve(it) or it.fase == .olhando)) {
        if (it.fase == .olhando) {
            it.na_janela = false;
            it.sozinho = true;
            continue;
        }
        it.na_janela = false;
        it.falha = null;
        it.fase = if (it.atual()) .feito else .na_fila;
    };
    mudou = true;
}

fn serve(it: *const Item) bool {
    if (it.fase != .pronto or it.sobre.w == 0) return false;
    // Demorou ou faltou disco: dá para tentar de novo igual. O resto pede outras opções.
    if (it.falha) |f| if (f != .tempo and f != .disco) return false;
    if (it.tipo == .video) return cp.planejar(it.sobre.video, it.tamanho, it.op.video(), 1) == .ok;
    return true;
}

/// Para de comprimir e volta aos ajustes.
fn pararTudo(canal: Id) void {
    for (itens.items) |it| if (it.canal == canal and !it.na_janela) {
        if (motor.andando()) |t| if (t.id == it.id and t.pedido == .comprimir) motor.parar();
        if (it.fase != .olhando) it.fase = .pronto;
        it.sozinho = false;
        it.na_janela = true;
    };
    mudou = true;
}

// --- Na bandeja -----------------------------------------------------------------------------

/// Os cartões desta conversa que a bandeja mostra além dos arquivos dela.
pub fn cartoes(canal: ?Id) usize {
    const ch = canal orelse return 0;
    var n: usize = 0;
    for (itens.items) |it| if (it.canal == ch and !it.na_janela and !it.bandeja) {
        n += 1;
    };
    return n;
}

const id_cartao: usize = 0x7D80;
const id_cartao_x: usize = 0x7DA0;

/// Os cartões do que está sendo comprimido, a partir de `x`.
pub fn desenharCartoes(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect, x_in: f32) void {
    const ch = ctx.st.activeChannel() orelse return;
    var x = x_in;
    var tira: ?usize = null;
    for (itens.items, 0..) |it, i| {
        if (it.canal != ch or it.na_janela or it.bandeja) continue;
        const cr: d.Rect = .{ .x = x, .y = area.y + 12, .w = 108, .h = 108 };
        if (cr.right() > area.right() - 8) break;
        const hb = d.hitUnder(ctx, id_cartao + i, cr);
        qa.mark(cr, "comprimir-cartao:{d}", .{i});
        d.rect(dl, cr, if (hb.hovered) ctx.col(.elevated).mix(ctx.col(.text), 0.05) else ctx.col(.elevated), 8);
        andamentoNo(ctx, dl, it, .{ .x = cr.x + 8, .y = cr.y + 8, .w = cr.w - 16, .h = 66 });
        _ = d.textClipped(dl, ctx.ui.get(.medium), 12, cr.x + 8, cr.y + 80, ctx.col(.text), it.nome, cr.w - 16);
        var sb: [32]u8 = undefined;
        d.text(dl, ctx.ui.get(.regular), 11, cr.x + 8, cr.y + 94, ctx.col(.faint), formatSize(&sb, it.tamanho));
        d.tip(ctx, cr, i18n.tr("Abrir a compressão", "Open compression"), hb.hovered);
        const xr: d.Rect = .{ .x = cr.right() - 22, .y = cr.y - 6, .w = 26, .h = 26 };
        const xh = d.hit(ctx, id_cartao_x + i, xr);
        qa.mark(xr, "comprimir-cartao-x:{d}", .{i});
        d.circle(dl, xr.x + 13, xr.y + 13, 11, if (xh.hovered) ctx.col(.danger) else ctx.col(.rail));
        d.border(dl, .{ .x = xr.x + 2, .y = xr.y + 2, .w = 22, .h = 22 }, ctx.col(.border), 11, 1);
        const xc = if (xh.hovered) d.Rgba.white else ctx.col(.muted);
        d.line(dl, xr.x + 9, xr.y + 9, xr.x + 17, xr.y + 17, xc, 1.6);
        d.line(dl, xr.x + 17, xr.y + 9, xr.x + 9, xr.y + 17, xc, 1.6);
        if (xh.clicked) tira = i else if (hb.clicked) reabrir(ctx, it);
        x += cr.w + 10;
    }
    if (tira) |i| tirar(i);
}

fn reabrir(ctx: *d.Ctx, it: *Item) void {
    // O que falhou volta aos ajustes.
    if (it.falha != null) it.na_janela = true;
    abrir(ctx.st, it.canal);
    escolhido = it.id;
    ctx.popup(.comprimir);
}

/// O andamento (ou o problema) dentro de `r`.
fn andamentoNo(ctx: *d.Ctx, dl: *c.ImDrawList, it: *const Item, r: d.Rect) void {
    const f = ctx.ui.get(.semibold);
    var b: [32]u8 = undefined;
    if (it.falha != null) {
        _ = inbox.wrapText(dl, f, 12, r.x, r.y + 14, r.w, i18n.tr("Não deu para comprimir", "Couldn't compress"), 3, ctx.col(.danger));
        return;
    }
    const k = andamento(it);
    const t = switch (it.fase) {
        .fazendo => std.fmt.bufPrint(&b, "{d}%", .{@as(u32, @intFromFloat(k * 100))}) catch "",
        .feito => i18n.tr("Pronto", "Done"),
        else => i18n.tr("Na fila", "Queued"),
    };
    const fs: f32 = if (it.fase == .fazendo) 20 else 13;
    _ = d.textClipped(dl, f, fs, r.x + @max(0, (r.w - d.width(f, fs, t)) / 2), r.y + 26 - fs / 2, ctx.col(.text), t, r.w);
    barra(ctx, dl, .{ .x = r.x, .y = r.y + 50, .w = r.w, .h = 5 }, k);
    anim.at(ctx.now_ms + 200);
}

fn barra(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, k: f32) void {
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.text), 0.14), r.h / 2);
    if (k > 0.01) d.rect(dl, .{ .x = r.x, .y = r.y, .w = @max(r.w * @min(k, 1), r.h), .h = r.h }, ctx.col(.accent), r.h / 2);
}

/// Por cima da prévia de um arquivo da bandeja que está sendo comprimido. true = está.
pub fn sobreCartao(ctx: *d.Ctx, dl: *c.ImDrawList, path: []const u8, pr: d.Rect) bool {
    for (itens.items) |it| if (it.bandeja and !it.na_janela and std.mem.eql(u8, it.path, path)) {
        d.rect(dl, pr, ctx.col(.elevated).alpha(0.92), 4);
        andamentoNo(ctx, dl, it, pr);
        const hb = d.hit(ctx, id_cartao + 0x40 + it.id % 16, pr);
        if (hb.clicked) reabrir(ctx, it);
        return true;
    };
    return false;
}

// --- A janela --------------------------------------------------------------------------------

const id_base: usize = 0x7D00;
const id_ok = id_base;
const id_cancelar = id_base + 1;
const id_fundo = id_base + 2;
const id_fechar = id_base + 3;
const id_previa = id_base + 4;
const id_alvo = id_base + 5;
const id_qual_auto = id_base + 6;
const id_qual = id_base + 7;
const id_ini = id_base + 8;
const id_fim = id_base + 9;
const id_ffmpeg = id_base + 10;
const id_de_novo = id_base + 11;
const id_padrao = id_base + 12;
const id_formato = id_base + 0x10;
const id_lado = id_base + 0x18;
const id_fps = id_base + 0x20;
const id_som = id_base + 0x28;
const id_item = id_base + 0x30;

fn relogio(buf: []u8, ms: u64) []const u8 {
    const s = ms / 1000;
    if (s >= 3600) return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ s / 3600, s / 60 % 60, s % 60 }) catch "";
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}.{d}", .{ s / 60, s % 60, ms % 1000 / 100 }) catch "";
}

fn textoFalha(buf: []u8, it: *const Item) ?[]const u8 {
    return switch (it.falha orelse return null) {
        .nao_abriu => i18n.tr("Não deu para abrir este arquivo: ele pode estar quebrado, ou ser de um tipo que não conhecemos.", "Couldn't open this file: it may be broken, or of a type we don't know."),
        .pixels => i18n.tr("Esta imagem é grande demais para abrir aqui.", "This image is too big to open here."),
        .nao_coube => i18n.tr("Nem no menor tamanho coube. Escolha um tamanho máximo maior.", "It didn't fit even at the smallest size. Pick a larger maximum size."),
        .longo => longoDemais(buf, it.longo_s),
        .sem_ffmpeg => if (sys.windows)
            i18n.tr("Comprimir vídeo precisa do programa FFmpeg, que não foi encontrado.", "Compressing video needs the FFmpeg program, which wasn't found.")
        else
            i18n.tr("Comprimir vídeo precisa do programa FFmpeg, que não foi encontrado. Instale o pacote ffmpeg do seu sistema (pacman -S ffmpeg, apt install ffmpeg ou dnf install ffmpeg).", "Compressing video needs the FFmpeg program, which wasn't found. Install your system's ffmpeg package (pacman -S ffmpeg, apt install ffmpeg or dnf install ffmpeg)."),
        .sem_codificador => i18n.tr("O FFmpeg encontrado não conseguiu gravar este vídeo em H.264.", "The FFmpeg that was found couldn't write this video as H.264."),
        .tempo => i18n.tr("O FFmpeg demorou demais e foi parado.", "FFmpeg took too long and was stopped."),
        .disco => i18n.tr("Não deu para gravar o arquivo novo: veja se há espaço na pasta temporária.", "Couldn't write the new file: check for space in the temporary folder."),
        .parou => null,
    };
}

fn longoDemais(buf: []u8, seg: u32) []const u8 {
    var rb: [24]u8 = undefined;
    return i18n.fmt(buf, "Longo demais para este tamanho: cabem uns {s}. Corte um pedaço ou aumente o tamanho máximo.", "Too long for this size: about {s} fits. Trim it or raise the maximum size.", .{relogio(&rb, @as(u64, seg) * 1000)});
}

pub fn draw(ctx: *d.Ctx) void {
    const st = ctx.st;
    var n: usize = 0;
    var tem_escolhido = false;
    var sobram: usize = 0;
    var servem: usize = 0;
    for (itens.items) |it| if (it.canal == janela_canal) {
        n += 1;
        tem_escolhido = tem_escolhido or it.id == escolhido;
        if (it.na_janela) sobram += 1;
        if (it.na_janela and serve(it)) servem += 1;
    };
    if (n == 0 or !ligado(st)) return popup.close(ctx);
    if (!tem_escolhido) for (itens.items) |it| if (it.canal == janela_canal) {
        escolhido = it.id;
        rolagem = 0;
        break;
    };
    const it = porId(escolhido).?;
    const fazendo = sobram == 0;
    if (sobram < n or it.fase == .olhando) anim.at(ctx.now_ms + 120);

    const r = forum.dialogRect(ctx, 880, if (n > 1) 640 else 580);
    const dl = popup.beginWindow("##comprimir", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "comprimir-painel", .{});
    var sb: [160]u8 = undefined;
    var lb: [32]u8 = undefined;
    const topo = moldura.dialogo(ctx, dl, r, .{
        .titulo = i18n.tr("Comprimir para enviar", "Compress to send"),
        .sub = i18n.fmt(&sb, "Cada arquivo pode ter até {s} nesta conversa", "Each file can be up to {s} in this chat", .{formatSize(&lb, it.limite)}),
        .icone = .imagem,
        .fechar = .{ .id = id_fechar, .marca = "comprimir:fechar" },
    });
    if (topo.fechou) return popup.close(ctx);
    const pad = moldura.pad;
    var y = topo.y;
    const pe = r.bottom() - moldura.rodape_h;
    if (n > 1) {
        fileira(ctx, dl, .{ .x = r.x + pad, .y = y, .w = r.w - 2 * pad, .h = 46 });
        y += 56;
    }
    const corpo: d.Rect = .{ .x = r.x + pad, .y = y, .w = r.w - 2 * pad, .h = @max(pe - y - 10, 60) };
    if (r.w >= 640) {
        const pw: f32 = 290;
        esquerda(ctx, dl, it, .{ .x = corpo.x, .y = corpo.y, .w = corpo.w - pw - 18, .h = corpo.h });
        painel(ctx, dl, it, .{ .x = corpo.right() - pw, .y = corpo.y, .w = pw, .h = corpo.h });
    } else {
        // Estreita: a prévia em cima e os ajustes embaixo, rolando.
        const eh = @min(corpo.h * 0.5, 250);
        esquerda(ctx, dl, it, .{ .x = corpo.x, .y = corpo.y, .w = corpo.w, .h = eh });
        painel(ctx, dl, it, .{ .x = corpo.x, .y = corpo.y + eh + 12, .w = corpo.w, .h = @max(corpo.h - eh - 12, 40) });
    }

    var pr = moldura.rodape(ctx, dl, r, moldura.rodape_h);
    if (fazendo) {
        if (pr.botao(id_fundo, "comprimir:fundo", i18n.tr("Continuar por trás", "Keep going in background"), .primario, true)) return popup.close(ctx);
        if (pr.botao(id_cancelar, "comprimir:parar", i18n.tr("Parar", "Stop"), .secundario, true)) pararTudo(janela_canal);
        return;
    }
    const rotulo = if (it.bandeja) i18n.tr("Comprimir", "Compress") else i18n.tr("Comprimir e anexar", "Compress and attach");
    if (pr.botao(id_ok, "comprimir:ok", rotulo, .primario, servem > 0)) mandar();
    if (pr.botao(id_cancelar, "comprimir:cancelar", i18n.tr("Cancelar", "Cancel"), .secundario, true)) return popup.close(ctx);
    // Quantos ficam de fora, se algum não dá.
    var fora: usize = 0;
    for (itens.items) |o| if (o.canal == janela_canal and o.na_janela and o.fase == .pronto and !serve(o)) {
        fora += 1;
    };
    if (fora > 0 and servem > 0) {
        const s = pr.sobra();
        var fb: [96]u8 = undefined;
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12, s.x, d.centerY(s, 12), ctx.col(.muted), i18n.plural(&fb, fora, "{d} arquivo fica de fora", "{d} arquivos ficam de fora", "{d} file is left out", "{d} files are left out", .{fora}), s.w);
    }
}

/// Os arquivos lado a lado: o nome, de quanto para quanto.
fn fileira(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    var n: f32 = 0;
    for (itens.items) |it| {
        if (it.canal == janela_canal) n += 1;
    }
    const gap: f32 = 8;
    const w = @min((r.w - gap * (n - 1)) / @max(n, 1), 210);
    var x = r.x;
    for (itens.items, 0..) |it, i| {
        if (it.canal != janela_canal) continue;
        const cr: d.Rect = .{ .x = x, .y = r.y, .w = w, .h = r.h };
        x += w + gap;
        const hb = d.hit(ctx, id_item + i, cr);
        qa.mark(cr, "comprimir:arquivo:{d}", .{i});
        const on = it.id == escolhido;
        d.rect(dl, cr, if (on) ctx.col(.accent).alpha(0.18) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 8);
        d.border(dl, cr, if (on) ctx.col(.accent) else ctx.col(.border), 8, if (on) 1.4 else 1);
        d.tip(ctx, cr, it.nome, hb.hovered);
        if (w > 44) {
            _ = d.textClipped(dl, ctx.ui.get(.semibold), 12, cr.x + 8, cr.y + 7, ctx.col(.text), it.nome, cr.w - 16);
            var b: [80]u8 = undefined;
            const t = resumo(&b, it);
            _ = d.textClipped(dl, ctx.ui.get(.regular), 11, cr.x + 8, cr.y + 25, if (it.falha != null) ctx.col(.danger) else ctx.col(.muted), t, cr.w - 16);
        } else {
            var b: [4]u8 = undefined;
            const t = std.fmt.bufPrint(&b, "{d}", .{i + 1}) catch "";
            d.text(dl, ctx.ui.get(.semibold), 13, cr.x + (cr.w - d.width(ctx.ui.get(.semibold), 13, t)) / 2, d.centerY(cr, 13), if (it.falha != null) ctx.col(.danger) else ctx.col(.text), t);
        }
        if (it.fase == .fazendo or it.fase == .feito) barra(ctx, dl, .{ .x = cr.x + 8, .y = cr.bottom() - 6, .w = cr.w - 16, .h = 3 }, andamento(it));
        if (hb.clicked and !on) {
            escolhido = it.id;
            rolagem = 0;
        }
    }
}

/// "34.2 MB → 18.9 MB"
fn resumo(buf: []u8, it: *const Item) []const u8 {
    var ab: [24]u8 = undefined;
    var bb: [24]u8 = undefined;
    const a = formatSize(&ab, it.tamanho);
    if (it.falha != null) return i18n.tr("não dá para comprimir", "can't be compressed");
    const depois = if (it.saiu) |s| (if (it.atual()) s.size else null) else null;
    if (depois) |v| return std.fmt.bufPrint(buf, "{s} → {s}", .{ a, formatSize(&bb, v) }) catch a;
    return std.fmt.bufPrint(buf, "{s} → ≤ {s}", .{ a, formatSize(&bb, it.op.alvo) }) catch a;
}

/// A prévia e, embaixo dela, o antes e o depois em números.
fn esquerda(ctx: *d.Ctx, dl: *c.ImDrawList, it: *Item, r: d.Rect) void {
    const numeros_h: f32 = 58;
    const q: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = @max(r.h - numeros_h, 30) };
    d.rect(dl, q, ctx.col(.rail).mix(ctx.col(.bg), 0.4), 8);
    qa.mark(q, "comprimir:previa", .{});
    const fr = ctx.ui.get(.regular);
    const fs = ctx.ui.get(.semibold);
    if (it.antes.textura(ctx)) |ta| {
        const p = it.antes.previa.?;
        const pw: f32 = @floatFromInt(p.w);
        const ph: f32 = @floatFromInt(p.h);
        const s = @min(@min((q.w - 12) / pw, (q.h - 12) / ph), 3);
        const ir: d.Rect = .{ .x = q.x + (q.w - pw * s) / 2, .y = q.y + (q.h - ph * s) / 2, .w = pw * s, .h = ph * s };
        if (it.sobre.alfa) xadrez(ctx, dl, ir);
        const td = if (it.atual()) it.depois.textura(ctx) else null;
        if (td) |t2| {
            const hb = d.hit(ctx, id_previa, ir);
            if (hb.held) divisor = std.math.clamp((ctx.mouse.x - ir.x) / @max(ir.w, 1), 0, 1);
            const x = ir.x + ir.w * divisor;
            // JPEG de uma imagem vazada: o xadrez não aparece no lado do depois.
            pedaco(dl, ta, ir, 0, divisor);
            pedaco(dl, t2, ir, divisor, 1);
            d.line(dl, x, ir.y, x, ir.bottom(), d.Rgba.white, 2);
            d.circle(dl, x, ir.y + ir.h / 2, 9, d.Rgba.white);
            d.line(dl, x - 4, ir.y + ir.h / 2, x + 4, ir.y + ir.h / 2, d.Rgba.black.alpha(0.7), 1.6);
            if (ir.w > 150) {
                etiqueta(ctx, dl, ir.x + 6, ir.y + 6, i18n.tr("Antes", "Before"), false);
                etiqueta(ctx, dl, ir.right() - 6, ir.y + 6, i18n.tr("Depois", "After"), true);
            }
        } else {
            pedaco(dl, ta, ir, 0, 1);
            if (it.na_janela and it.tipo.imagem() and it.falha == null) {
                etiqueta(ctx, dl, ir.x + 6, ir.y + 6, i18n.tr("Fazendo a prévia…", "Making the preview…"), false);
                anim.at(ctx.now_ms + 120);
            }
        }
    } else {
        const t = if (it.fase == .olhando) i18n.tr("Abrindo…", "Opening…") else i18n.tr("Sem prévia", "No preview");
        d.text(dl, fr, 13, q.x + (q.w - d.width(fr, 13, t)) / 2, d.centerY(q, 13), ctx.col(.muted), t);
    }

    // Antes e depois, lado a lado.
    const y = q.bottom() + 10;
    const meio = r.w / 2;
    var b1: [24]u8 = undefined;
    var b2: [120]u8 = undefined;
    d.text(dl, fr, 11, r.x, y, ctx.col(.faint), i18n.tr("Agora", "Now"));
    _ = d.textClipped(dl, fs, 15, r.x, y + 13, if (it.tamanho > it.limite) ctx.col(.danger) else ctx.col(.text), formatSize(&b1, it.tamanho), meio - 8);
    if (it.sobre.w > 0) _ = d.textClipped(dl, fr, 11.5, r.x, y + 33, ctx.col(.muted), detalhe(&b2, it), meio - 8);
    const x2 = r.x + meio;
    d.text(dl, fr, 11, x2, y, ctx.col(.faint), i18n.tr("Vai sair", "Result"));
    if (it.fase == .olhando or it.falha != null) return d.text(dl, fs, 15, x2, y + 13, ctx.col(.muted), if (it.falha != null) "—" else "…");
    var saida: [100]u8 = undefined;
    if (it.atual()) {
        const s = it.saiu.?;
        qa.mark(.{ .x = x2, .y = y, .w = meio, .h = 46 }, "comprimir:saiu", .{});
        _ = d.textClipped(dl, fs, 15, x2, y + 13, ctx.col(.text), formatSize(&b1, s.size), meio);
        const t = if (!it.tipo.imagem())
            std.fmt.bufPrint(&saida, "{d}×{d}", .{ s.w, s.h }) catch ""
        else if (s.qualidade > 0)
            i18n.fmt(&saida, "{d}×{d}, {s}, qualidade {d}", "{d}×{d}, {s}, quality {d}", .{ s.w, s.h, nomeFormato(s.formato), s.qualidade })
        else
            std.fmt.bufPrint(&saida, "{d}×{d}, {s}", .{ s.w, s.h, nomeFormato(s.formato) }) catch "";
        _ = d.textClipped(dl, fr, 11.5, x2, y + 33, ctx.col(.muted), t, meio);
        return;
    }
    if (it.tipo == .video) switch (cp.planejar(it.sobre.video, it.tamanho, it.op.video(), 1)) {
        .ok => |p| {
            var tb: [40]u8 = undefined;
            _ = d.textClipped(dl, fs, 15, x2, y + 13, ctx.col(.text), std.fmt.bufPrint(&tb, "≈ {s}", .{formatSize(&b1, p.estimado)}) catch "", meio);
            const fps = if (p.fps > 0) p.fps else it.sobre.video.fps;
            var rb: [24]u8 = undefined;
            _ = d.textClipped(dl, fr, 11.5, x2, y + 33, ctx.col(.muted), i18n.fmt(&saida, "{d}×{d}, {d:.0} qps, {s}", "{d}×{d}, {d:.0} fps, {s}", .{ p.w, p.h, fps, relogio(&rb, p.dur_ms) }), meio);
        },
        else => _ = d.textClipped(dl, fs, 15, x2, y + 13, ctx.col(.danger), i18n.tr("Não cabe", "Doesn't fit"), meio),
    } else {
        var tb: [40]u8 = undefined;
        _ = d.textClipped(dl, fs, 15, x2, y + 13, ctx.col(.text), std.fmt.bufPrint(&tb, "≤ {s}", .{formatSize(&b1, it.op.alvo)}) catch "", meio);
    }
}

fn detalhe(buf: []u8, it: *const Item) []const u8 {
    return switch (it.tipo) {
        .video => blk: {
            var rb: [24]u8 = undefined;
            break :blk i18n.fmt(buf, "{d}×{d}, {d:.0} qps, {s}", "{d}×{d}, {d:.0} fps, {s}", .{ it.sobre.w, it.sobre.h, it.sobre.video.fps, relogio(&rb, it.sobre.video.dur_ms) });
        },
        .gif => i18n.fmt(buf, "{d}×{d}, {d} quadros", "{d}×{d}, {d} frames", .{ it.sobre.w, it.sobre.h, it.sobre.quadros }),
        else => std.fmt.bufPrint(buf, "{d}×{d}", .{ it.sobre.w, it.sobre.h }) catch "",
    };
}

fn nomeFormato(f: cp.Formato) []const u8 {
    return switch (f) {
        .automatico => i18n.tr("Automático", "Automatic"),
        .jpeg => "JPEG",
        .webp => "WebP",
        .png => "PNG",
    };
}

fn pedaco(dl: *c.ImDrawList, t: *c.SDL_Texture, r: d.Rect, de: f32, ate: f32) void {
    if (ate <= de) return;
    const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
    c.ImDrawList_AddImageEx(dl, ref, d.v(r.x + r.w * de, r.y), d.v(r.x + r.w * ate, r.bottom()), d.v(de, 0), d.v(ate, 1), 0xFFFFFFFF);
}

/// O fundo do que é transparente.
fn xadrez(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    d.rect(dl, r, ctx.col(.elevated), 0);
    const lado: f32 = 14;
    var y: f32 = 0;
    var i: u32 = 0;
    while (y < r.h) : (y += lado) {
        var x: f32 = if (i % 2 == 0) 0 else lado;
        i += 1;
        while (x < r.w) : (x += lado * 2) d.rect(dl, .{ .x = r.x + x, .y = r.y + y, .w = @min(lado, r.w - x), .h = @min(lado, r.h - y) }, ctx.col(.text).alpha(0.08), 0);
    }
}

fn etiqueta(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, t: []const u8, direita: bool) void {
    const f = ctx.ui.get(.semibold);
    const w = d.width(f, 11, t) + 14;
    const r: d.Rect = .{ .x = if (direita) x - w else x, .y = y, .w = w, .h = 20 };
    d.rect(dl, r, d.Rgba.black.alpha(0.62), 5);
    d.text(dl, f, 11, r.x + 7, d.centerY(r, 11), d.Rgba.white, t);
}

// --- Os ajustes -------------------------------------------------------------------------------

/// Uma fileira de escolhas que quebra a linha. Devolve o que foi clicado.
const Escolhas = struct {
    ctx: *d.Ctx,
    dl: *c.ImDrawList,
    x0: f32,
    x: f32,
    y: f32,
    w: f32,
    on: bool,

    const h: f32 = 27;

    fn chip(e: *Escolhas, id: usize, t: []const u8, aceso: bool) bool {
        const f = e.ctx.ui.get(.medium);
        const cw = @min(@max(d.width(f, 12, t) + 20, 40), e.w);
        if (e.x > e.x0 and e.x + cw > e.x0 + e.w) {
            e.x = e.x0;
            e.y += h + 6;
        }
        const r: d.Rect = .{ .x = e.x, .y = e.y, .w = cw, .h = h };
        e.x += cw + 6;
        const hb = d.hit(e.ctx, id, r);
        if (aceso) {
            d.rect(e.dl, r, e.ctx.col(.accent).alpha(0.20), 6);
            d.border(e.dl, r, e.ctx.col(.accent), 6, 1.2);
        } else {
            d.rect(e.dl, r, if (hb.hovered and e.on) e.ctx.col(.hover) else e.ctx.col(.rail).alpha(0.55), 6);
            d.border(e.dl, r, e.ctx.col(.border), 6, 1);
        }
        const cor = if (!e.on) e.ctx.col(.faint) else if (aceso) e.ctx.col(.text) else e.ctx.col(.muted);
        _ = d.textClipped(e.dl, f, 12, r.x + @max(4, (r.w - d.width(f, 12, t)) / 2), d.centerY(r, 12), cor, t, r.w - 8);
        return e.on and hb.clicked and !aceso;
    }
};

const Painel = struct {
    ctx: *d.Ctx,
    dl: *c.ImDrawList,
    x: f32,
    y: f32,
    w: f32,
    on: bool,

    fn titulo(p: *Painel, t: []const u8) void {
        d.text(p.dl, p.ctx.ui.get(.semibold), 12, p.x, p.y, p.ctx.col(.text), t);
        p.y += 20;
    }

    fn escolhas(p: *Painel) Escolhas {
        return .{ .ctx = p.ctx, .dl = p.dl, .x0 = p.x, .x = p.x, .y = p.y, .w = p.w, .on = p.on };
    }

    fn depois(p: *Painel, e: Escolhas) void {
        p.y = e.y + Escolhas.h + 16;
    }

    fn nota(p: *Painel, t: []const u8, cor: d.Rgba) void {
        p.y += inbox.wrapText(p.dl, p.ctx.ui.get(.regular), 12, p.x, p.y, p.w, t, 8, cor) + 12;
    }

    /// Um controle deslizante de 0 a 1. true = mexeu.
    fn deslizante(p: *Painel, id: usize, marca: []const u8, rotulo: []const u8, valor: []const u8, k: *f32) bool {
        const f = p.ctx.ui.get(.semibold);
        d.text(p.dl, f, 12, p.x, p.y, p.ctx.col(.text), rotulo);
        const fv = p.ctx.ui.get(.medium);
        d.text(p.dl, fv, 12, p.x + p.w - d.width(fv, 12, valor), p.y, p.ctx.col(.muted), valor);
        const tr: d.Rect = .{ .x = p.x + 7, .y = p.y + 25, .w = p.w - 14, .h = 5 };
        const hr: d.Rect = .{ .x = p.x, .y = tr.y - 9, .w = p.w, .h = 23 };
        const hb = d.hit(p.ctx, id, hr);
        qa.mark(hr, "{s}", .{marca});
        const antes = k.*;
        if (p.on and hb.held) k.* = std.math.clamp((p.ctx.mouse.x - tr.x) / @max(tr.w, 1), 0, 1);
        const kk = std.math.clamp(k.*, 0, 1);
        d.rect(p.dl, tr, p.ctx.col(.rail).mix(p.ctx.col(.text), 0.14), 2.5);
        const cor = if (p.on) p.ctx.col(.accent) else p.ctx.col(.faint);
        if (kk > 0.005) d.rect(p.dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * kk, .h = tr.h }, cor, 2.5);
        const cx = tr.x + tr.w * kk;
        const raio: f32 = if (p.on and (hb.hovered or hb.held)) 7.5 else 6.5;
        d.circle(p.dl, cx, tr.y + 2.5, raio, d.Rgba.white);
        c.ImDrawList_AddCircleEx(p.dl, d.v(cx, tr.y + 2.5), raio, cor.u(), 0, 1.4, 0);
        p.y += 48;
        return k.* != antes;
    }
};

fn painel(ctx: *d.Ctx, dl: *c.ImDrawList, it: *Item, area: d.Rect) void {
    // Numa janela baixa os ajustes rolam.
    const sobra = @max(0, altura_painel - area.h);
    if (area.contains(ctx.mouse.x, ctx.mouse.y) and ctx.io.*.MouseWheel != 0) rolagem -= ctx.io.*.MouseWheel * 40;
    rolagem = std.math.clamp(rolagem, 0, sobra);
    c.ImGui_PushClipRect(d.v(area.x - 2, area.y), d.v(area.right() + 2, area.bottom()), true);
    defer c.ImGui_PopClipRect();
    // O controle da rolagem: mostra que tem mais.
    if (sobra > 0) {
        const h = @max(area.h * area.h / altura_painel, 24);
        d.rect(dl, .{ .x = area.right() - 3, .y = area.y + (area.h - h) * rolagem / sobra, .w = 3, .h = h }, ctx.col(.text).alpha(0.22), 1.5);
    }
    const y0 = area.y - rolagem;
    var p: Painel = .{ .ctx = ctx, .dl = dl, .x = area.x, .y = y0, .w = area.w - (if (sobra > 0) @as(f32, 10) else 0), .on = it.na_janela and it.fase == .pronto };
    ajustes(&p, it);
    altura_painel = p.y - y0;
}

fn ajustes(p: *Painel, it: *Item) void {
    const ctx = p.ctx;
    const dl = p.dl;
    _ = d.textClipped(dl, ctx.ui.get(.bold), 14, p.x, p.y, ctx.col(.text), it.nome, p.w);
    p.y += 26;
    var buf: [400]u8 = undefined;
    if (it.fase == .olhando) return p.nota(i18n.tr("Abrindo o arquivo…", "Opening the file…"), ctx.col(.muted));
    if (!it.na_janela) {
        if (textoFalha(&buf, it)) |t| return p.nota(t, ctx.col(.danger));
        const k = andamento(it);
        const t = switch (it.fase) {
            .feito => i18n.tr("Pronto.", "Done."),
            .fazendo => if (passadaDe(it) == 0)
                i18n.fmt(&buf, "Comprimindo… {d}%", "Compressing… {d}%", .{@as(u32, @intFromFloat(k * 100))})
            else
                i18n.fmt(&buf, "Ainda ficou grande: tentando menor… {d}%", "Still too big: trying smaller… {d}%", .{@as(u32, @intFromFloat(k * 100))}),
            else => i18n.tr("Na fila…", "Queued…"),
        };
        qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = 30 }, "comprimir:andamento", .{});
        d.text(dl, ctx.ui.get(.medium), 13, p.x, p.y, ctx.col(.text), t);
        barra(ctx, dl, .{ .x = p.x, .y = p.y + 24, .w = p.w, .h = 6 }, k);
        p.y += 46;
        return p.nota(i18n.tr("Dá para fechar esta janela: o andamento fica em cima da caixa de mensagem, e o arquivo entra nesta conversa quando acabar.", "You can close this window: progress stays above the message box, and the file joins this chat when it's done."), ctx.col(.muted));
    }
    if (textoFalha(&buf, it)) |t| {
        const y = p.y;
        p.nota(t, ctx.col(.danger));
        qa.mark(.{ .x = p.x, .y = y, .w = p.w, .h = p.y - y }, "comprimir:falha:{s}", .{@tagName(it.falha.?)});
        if (it.falha == .sem_ffmpeg or it.falha == .sem_codificador) return semFfmpeg(p);
        if (it.sobre.w == 0) return;
    }
    const antes = it.op;

    // O tamanho máximo, numa escala em que cada passo é uma proporção.
    const teto: f32 = @floatFromInt(cp.alvoMax(it.tamanho, it.limite));
    const piso: f32 = @min(@as(f32, @floatFromInt(cp.alvo_min)), teto);
    var k: f32 = if (teto > piso) @log(@as(f32, @floatFromInt(@max(it.op.alvo, 1))) / piso) / @log(teto / piso) else 1;
    var tb: [32]u8 = undefined;
    if (p.deslizante(id_alvo, "comprimir:alvo", i18n.tr("Tamanho máximo", "Maximum size"), formatSize(&tb, it.op.alvo), &k) and teto > piso) {
        it.op.alvo = if (k >= 0.999) cp.alvoMax(it.tamanho, it.limite) else @intFromFloat(piso * std.math.pow(f32, teto / piso, k));
    }
    switch (it.tipo) {
        .video => ajustesVideo(p, it),
        else => ajustesImagem(p, it),
    }
    if (!std.meta.eql(antes, it.op)) {
        it.mexeu_ms = ctx.now_ms;
        // O problema era das opções de antes.
        it.falha = null;
    }
    // A prévia espera as opções pararem: garante a volta do laço.
    if (it.mexeu_ms + espera_previa_ms >= ctx.now_ms) anim.at(it.mexeu_ms + espera_previa_ms + 1);
    var padrao: motor.Opcoes = .{ .alvo = cp.alvoInicial(it.tamanho, it.limite) };
    padrao.fim_ms = if (it.op.fim_ms == 0) 0 else padrao.fim_ms;
    if (!std.meta.eql(padrao, it.op)) {
        const t = i18n.tr("Voltar ao automático", "Back to automatic");
        const br: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(inbox.buttonWidth(ctx, t), p.w), .h = 28 };
        qa.mark(br, "comprimir:padrao", .{});
        if (inbox.button(ctx, dl, id_padrao, br, t, false)) {
            it.op = padrao;
            it.falha = null;
            it.mexeu_ms = ctx.now_ms;
        }
        p.y += 40;
    }
}

fn ajustesImagem(p: *Painel, it: *Item) void {
    const ctx = p.ctx;
    var b: [48]u8 = undefined;
    if (it.tipo != .gif) {
        p.titulo(i18n.tr("Formato", "Format"));
        var e = p.escolhas();
        for (std.enums.values(cp.Formato), 0..) |f, i| {
            const y0 = e.y;
            const x0 = e.x;
            if (e.chip(id_formato + i, nomeFormato(f), it.op.formato == f)) it.op.formato = f;
            marcar(&e, x0, y0, "comprimir:formato:{d}", i);
        }
        p.depois(e);
        if (it.sobre.alfa) {
            if (it.op.formato == .jpeg)
                p.nota(i18n.tr("O JPEG não tem transparência: o fundo vazado fica branco.", "JPEG has no transparency: the see-through background turns white."), ctx.col(.idle))
            else
                p.nota(i18n.tr("A transparência fica.", "Transparency is kept."), ctx.col(.muted));
        }
        if (it.op.formato == .png) {
            p.nota(i18n.tr("O PNG não perde qualidade, então só a resolução diminui o arquivo.", "PNG doesn't lose quality, so only the resolution makes the file smaller."), ctx.col(.muted));
        } else {
            var q: f32 = (@as(f32, @floatFromInt(if (it.op.qualidade == 0) (if (it.saiu) |s| @max(s.qualidade, 10) else 80) else it.op.qualidade)) - 10) / 90;
            const t = if (it.op.qualidade == 0) i18n.tr("a maior que couber", "the highest that fits") else std.fmt.bufPrint(&b, "{d}", .{it.op.qualidade}) catch "";
            if (p.deslizante(id_qual, "comprimir:qualidade", i18n.tr("Qualidade", "Quality"), t, &q)) it.op.qualidade = @intFromFloat(std.math.clamp(@round(q * 90 + 10), 10, 100));
        }
    }
    p.titulo(i18n.tr("Resolução máxima", "Maximum resolution"));
    var e = p.escolhas();
    const maior = @max(it.sobre.w, it.sobre.h);
    for (if (it.tipo == .gif) cp.lados_gif else cp.lados_imagem, 0..) |l, i| {
        if (l >= maior) continue;
        const y0 = e.y;
        const x0 = e.x;
        const t = if (l == 0) i18n.tr("Original", "Original") else std.fmt.bufPrint(&b, "{d} px", .{l}) catch "";
        if (e.chip(id_lado + i, t, it.op.lado == l)) it.op.lado = l;
        marcar(&e, x0, y0, "comprimir:lado:{d}", i);
    }
    p.depois(e);
    p.nota(if (it.tipo == .gif)
        i18n.tr("Continua animado: primeiro diminui a imagem e, se precisar, perde quadros.", "It stays animated: first the image gets smaller and, if needed, it drops frames.")
    else
        i18n.tr("Se nem assim couber, a resolução diminui sozinha. O lugar e os dados da câmera não vão no arquivo novo.", "If it still doesn't fit, the resolution goes down on its own. Location and camera details don't go into the new file."), ctx.col(.muted));
}

/// Marca para o QA o último chip desenhado (que pode ter quebrado a linha).
fn marcar(e: *const Escolhas, x_antes: f32, y_antes: f32, comptime f: []const u8, i: usize) void {
    const x = if (e.y != y_antes) e.x0 else x_antes;
    qa.mark(.{ .x = x, .y = e.y, .w = @max(e.x - 6 - x, 1), .h = Escolhas.h }, f, .{i});
}

fn ajustesVideo(p: *Painel, it: *Item) void {
    const ctx = p.ctx;
    const v = it.sobre.video;
    var b: [48]u8 = undefined;
    p.titulo(i18n.tr("Resolução", "Resolution"));
    {
        var e = p.escolhas();
        for (cp.lados_video, 0..) |l, i| {
            if (l >= @min(v.w, v.h)) continue;
            const y0 = e.y;
            const x0 = e.x;
            const t = if (l == 0) i18n.tr("Automática", "Automatic") else std.fmt.bufPrint(&b, "{d}p", .{l}) catch "";
            if (e.chip(id_lado + i, t, it.op.lado_video == l)) it.op.lado_video = l;
            marcar(&e, x0, y0, "comprimir:lado:{d}", i);
        }
        p.depois(e);
    }
    p.titulo(i18n.tr("Quadros por segundo", "Frames per second"));
    {
        var e = p.escolhas();
        for (cp.quadros_video, 0..) |q, i| {
            if (q != 0 and v.fps > 0 and @as(f32, @floatFromInt(q)) > v.fps - 0.5) continue;
            const y0 = e.y;
            const x0 = e.x;
            const t = if (q == 0) i18n.tr("Automático", "Automatic") else std.fmt.bufPrint(&b, "{d}", .{q}) catch "";
            if (e.chip(id_fps + i, t, it.op.fps == q)) it.op.fps = q;
            marcar(&e, x0, y0, "comprimir:fps:{d}", i);
        }
        p.depois(e);
    }
    // O corte: começo e fim, nunca cruzados.
    if (v.dur_ms > 2 * cp.corte_min_ms) {
        const dur: f64 = @floatFromInt(v.dur_ms);
        const t = cp.trecho(v.dur_ms, it.op.video());
        var ini: f32 = @floatCast(@as(f64, @floatFromInt(t[0])) / dur);
        var fim: f32 = @floatCast(@as(f64, @floatFromInt(t[0] + t[1])) / dur);
        if (p.deslizante(id_ini, "comprimir:ini", i18n.tr("Começa em", "Starts at"), relogio(&b, t[0]), &ini)) {
            const ms: u64 = @intFromFloat(@as(f64, ini) * dur);
            it.op.ini_ms = @min(ms / 100 * 100, t[0] + t[1] - cp.corte_min_ms);
        }
        if (p.deslizante(id_fim, "comprimir:fim", i18n.tr("Termina em", "Ends at"), relogio(&b, t[0] + t[1]), &fim)) {
            const ms: u64 = @intFromFloat(@as(f64, fim) * dur);
            it.op.fim_ms = if (fim >= 0.999) 0 else @max(ms / 100 * 100, it.op.ini_ms + cp.corte_min_ms);
        }
    }
    if (v.audio) {
        p.titulo(i18n.tr("Som", "Sound"));
        var e = p.escolhas();
        for ([_][]const u8{ i18n.tr("Manter", "Keep"), i18n.tr("Tirar", "Remove") }, 0..) |t, i| {
            const y0 = e.y;
            const x0 = e.x;
            if (e.chip(id_som + i, t, it.op.som == (i == 0))) it.op.som = i == 0;
            marcar(&e, x0, y0, "comprimir:som:{d}", i);
        }
        p.depois(e);
    }
    var lb: [300]u8 = undefined;
    switch (cp.planejar(v, it.tamanho, it.op.video(), 1)) {
        .longo => |seg| p.nota(longoDemais(&lb, seg), ctx.col(.danger)),
        else => p.nota(i18n.tr("Sai em MP4 (H.264 e AAC), que toca direto no Discord. O lugar e os dados da câmera não vão no arquivo novo.", "Comes out as MP4 (H.264 and AAC), which plays right in Discord. Location and camera details don't go into the new file."), ctx.col(.muted)),
    }
}

/// Sem o programa: o download do Windows (o mesmo de Configurações → Chat) e olhar de novo.
fn semFfmpeg(p: *Painel) void {
    const ctx = p.ctx;
    var buf: [640]u8 = undefined;
    if (sys.windows or get.qa_no_network) {
        switch (get.phase()) {
            .downloading => return p.nota(i18n.fmt(&buf, "Baixando o FFmpeg: {d}%", "Downloading FFmpeg: {d}%", .{get.percent()}), ctx.col(.text)),
            .installing => return p.nota(i18n.tr("Instalando o FFmpeg…", "Installing FFmpeg…"), ctx.col(.text)),
            .failed => p.nota(switch (get.failure()) {
                .network => i18n.tr("Não deu para baixar o FFmpeg. Confira a internet e tente de novo.", "Couldn't download FFmpeg. Check your connection and try again."),
                .hash => i18n.tr("O arquivo baixado não bate com o esperado, então nada foi instalado.", "The downloaded file doesn't match what was expected, so nothing was installed."),
                else => i18n.tr("Não deu para gravar o FFmpeg no disco.", "Couldn't write FFmpeg to disk."),
            }, ctx.col(.danger)),
            else => {},
        }
        p.nota(i18n.fmt(&buf, "O botão baixa {d} MB de {s}, um projeto de terceiros sem relação com o larperCord. O app confere o SHA-256 do arquivo e guarda só o necessário, cerca de {d} MB em disco.", "The button downloads {d} MB from {s}, a third-party project unrelated to larperCord. The app checks the file's SHA-256 and keeps only what it needs, about {d} MB on disk.", .{ get.download_mb, get.source, get.disk_mb }), ctx.col(.muted));
        if (botao(p, id_ffmpeg, "comprimir:baixar-ffmpeg", i18n.tr("Baixar FFmpeg", "Download FFmpeg"))) {
            get.qa_no_network = qa.on();
            get.start();
        }
    }
    if (botao(p, id_de_novo, "comprimir:de-novo", i18n.tr("Procurar de novo", "Check again"))) medirDeNovo();
}

fn botao(p: *Painel, id: usize, marca: []const u8, t: []const u8) bool {
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(inbox.buttonWidth(p.ctx, t), p.w), .h = 30 };
    p.y += 40;
    qa.mark(r, "{s}", .{marca});
    return inbox.button(p.ctx, p.dl, id, r, t, false);
}

// --- Para o QA ---------------------------------------------------------------------------------

pub const Visto = struct { fase: []const u8, falha: ?motor.Falha, atual: bool, size: u64, w: u32, h: u32, qualidade: u8, alvo: u64, limite: u64, dur_ms: u64, na_janela: bool, previa: bool };

/// O `i`-ésimo arquivo da lista.
pub fn visto(i: usize) ?Visto {
    if (i >= itens.items.len) return null;
    const it = itens.items[i];
    const s = it.saiu;
    return .{
        .fase = @tagName(it.fase),
        .falha = it.falha,
        .atual = it.atual(),
        .size = if (s) |x| x.size else 0,
        .w = if (s) |x| x.w else 0,
        .h = if (s) |x| x.h else 0,
        .qualidade = if (s) |x| x.qualidade else 0,
        .alvo = it.op.alvo,
        .limite = it.limite,
        .dur_ms = it.sobre.video.dur_ms,
        .na_janela = it.na_janela,
        .previa = it.antes.previa != null,
    };
}
