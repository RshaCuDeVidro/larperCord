//! Legenda em GIFs e imagens. Abre pelo botão "Aa" de cada GIF do seletor (ui/gif_picker.zig),
//! pelo menu de uma imagem da conversa, pelo visualizador, pelo cartão de um arquivo da bandeja
//! e por "Abrir arquivo…" na própria janela.
//!
//! À esquerda, a prévia (os textos se arrastam nela), a linha do tempo e o campo do texto; à
//! direita, as abas (ui/legenda_painel.zig). O desenho dos textos é de ui/legenda_render.zig, o
//! mesmo na prévia e no arquivo; a thread que abre o original e faz o arquivo é de
//! ui/legenda_fazer.zig; as contas, de core/legenda_projeto.zig e core/legenda_gif.zig.
//!
//! Tudo o que a pessoa escolhe é um `Projeto`. Parado por um instante, o arquivo é feito de
//! verdade na thread: o tamanho que a janela mostra é o dele, e Enviar, Salvar e Copiar usam
//! esse mesmo arquivo. Qualquer mudança para a thread e joga fora o que ela fez.
//!
//! O GIF vem do site dos GIFs pelo caminho das imagens (domínios permitidos, proxy, a opção
//! "Animar GIFs do Tenor e do Giphy"). Só em MP4 precisa do FFmpeg do sistema; sem ele, a
//! janela diz. Passando do limite de envio, o arquivo diminui e depois perde quadros, e a
//! janela mostra o que mudou antes de enviar. Ele sobe pelo envio comum de anexos (app.zig
//! `pumpCaptionGif`), no canal aberto, ou troca o arquivo da bandeja de onde veio.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const moldura = @import("moldura.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const images = @import("images.zig");
const state = @import("state.zig");
const fonts = @import("fonts.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const dropdown = @import("dropdown.zig");
const attachments = @import("attachments.zig");
const exportar_ui = @import("exportar.zig");
const painel = @import("legenda_painel.zig");
const copiar = @import("legenda_copiar.zig");
const lf = @import("legenda_fazer.zig");
const lr = @import("legenda_render.zig");
const sys = @import("../platform/sys.zig");
const media_url = @import("../net/media_url.zig");
const lc = @import("../core/legenda_gif.zig");
const pj = @import("../core/legenda_projeto.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

pub const limite: u64 = lf.limite;

/// Dá para legendar aqui (no navegador não há threads nem o download dos GIFs).
pub fn disponivel() bool {
    return !sys.web;
}

/// O arquivo `nome` (ou o endereço `url`) é uma imagem que abre aqui.
pub fn serve(nome: []const u8, url: []const u8) bool {
    if (!disponivel()) return false;
    if (std.mem.startsWith(u8, url, "demo:")) return true;
    const exts = [_][]const u8{ ".gif", ".png", ".jpg", ".jpeg", ".webp", ".bmp" };
    const caminho = url[0 .. std.mem.indexOfAny(u8, url, "?#") orelse url.len];
    for (exts) |e| if (std.ascii.endsWithIgnoreCase(nome, e) or std.ascii.endsWithIgnoreCase(caminho, e)) return true;
    return false;
}

pub const Fase = enum {
    /// Sem a opção dos GIFs de fora: explica e deixa ligar.
    sem_previas,
    baixando,
    pronto,
    sem_ffmpeg,
    falhou,
    /// Alguém pediu o arquivo (Enviar, Salvar ou Copiar) e ele está sendo feito.
    fazendo,
};

/// De onde a janela foi aberta: para onde Cancelar volta e o que Enviar faz.
const Origem = union(enum) {
    seletor: [2]f32,
    conversa,
    /// O arquivo da bandeja: Enviar troca ele pelo novo.
    bandeja,
    arquivo,
};

const Destino = enum { enviar, salvar, copiar };

/// A legenda principal (0) ou um texto solto (i+1) desenhado para a prévia.
const Cam = struct {
    sig: u64 = 0,
    px: ?[]const u8 = null,
    camada: ?lr.Camada = null,
    sprite: ?lr.Sprite = null,
    tex: ?*c.SDL_Texture = null,
    /// Tem texto, e nenhuma fonte tem as letras dele.
    sem_letras: bool = false,

    fn soltar(k: *Cam) void {
        if (k.camada) |x| x.deinit();
        if (k.sprite) |x| x.deinit();
        k.camada = null;
        k.sprite = null;
        k.sem_letras = false;
    }

    fn tamanho(k: *const Cam) ?[2]u32 {
        if (k.camada) |x| return .{ x.w, x.h };
        if (k.sprite) |x| return .{ x.w, x.h };
        return null;
    }

    fn pixels(k: *const Cam) []const u8 {
        if (k.camada) |x| return x.px;
        return k.sprite.?.px;
    }
};

const n_cam = 1 + pj.max_soltos;

/// O que o mouse está arrastando na prévia.
const Arrasto = union(enum) {
    nada,
    ponta,
    balao: struct { centro: [2]f32, mouse: [2]f32 },
    solto: struct { i: u8, centro: [2]f32, mouse: [2]f32 },
    tamanho: struct { i: u8, tam: f32, dist: f32 },
    corte: struct { alca: pj.Alca, corte: [4]f32, mouse: [2]f32 },
};

const n_tira = 14;

pub const Dialogo = struct {
    titulo: []u8,
    /// O que a prévia anima enquanto o original não chega.
    mostra: []u8,
    fonte_url: []u8,
    video: bool,
    /// Tamanho que o site disse (0 = não disse).
    gif_w: u32,
    gif_h: u32,
    origem: Origem,
    fase: Fase,
    aberto: lf.Aberto = .{},

    p: pj.Projeto = .{},
    alvo: pj.Alvo = .principal,
    hist: pj.Historico(pj.Projeto, 60) = .{},
    /// O projeto do quadro anterior e quando ele mudou pela última vez.
    p_antes: pj.Projeto = .{},
    mudou_ms: i64 = 0,
    /// Muda quando o texto do campo muda por fora dele (desfazer, um texto que saiu): o
    /// campo do ImGui em edição guardaria o antigo.
    ger: u32 = 0,

    // O painel (ui/legenda_painel.zig).
    aba: u8 = 0,
    rolagem: f32 = 0,
    altura_aba: f32 = 0,
    cor_alvo: u8 = 0,
    hex_buf: [10]u8 = @splat(0),
    hex_cor_sync: u32 = 0xFFFF_FFFF,
    hex_alvo_sync: u8 = 0xFF,
    cortando: bool = false,
    /// A proporção presa do corte (largura/altura da imagem que sai), 0 = livre.
    proporcao: f32 = 0,

    // As fontes de cada texto.
    conj: lr.Conjunto = .{},
    chaves: [n_cam]u64 = @splat(0),
    letras: [n_cam]?*lr.Letras = @splat(null),
    /// Letras já procuradas no sistema (cada uma uma vez só).
    procuradas: [48]u21 = undefined,
    n_procuradas: usize = 0,
    sem_fonte: bool = false,

    // A prévia.
    cams: [n_cam]Cam = @splat(.{}),
    camada_ms: i64 = 0,
    /// O tamanho em que os textos da prévia foram desenhados.
    cam_dims: [2]u32 = .{ 1, 1 },
    quadro_tex: ?*c.SDL_Texture = null,
    quadro_visto: u64 = 0,
    rascunho: []u8 = &.{},
    tira_tex: ?*c.SDL_Texture = null,
    tocando: bool = true,
    passo: usize = 0,
    prox_ms: i64 = 0,
    arrasto: Arrasto = .nada,
    /// Qual ponta da linha do tempo está sendo arrastada: 0/1 o trecho, 2/3 o texto, 4 o lugar.
    puxando: ?u8 = null,

    // O arquivo.
    feito: ?lf.Feito = null,
    feito_p: pj.Projeto = .{},
    /// O arquivo foi salvo ou copiado: outro programa (ou a cópia) ainda pode ler.
    feito_preso: bool = false,
    fazendo_p: pj.Projeto = .{},
    /// O projeto que não deu certo, ou que a pessoa mandou parar: não tenta sozinho de novo.
    parado_p: ?pj.Projeto = null,
    grande: bool = false,
    erro_fazer: bool = false,
    quer: ?Destino = null,
    enviado: bool = false,
    canal: Id = 0,
    conta: Id = 0,

    pub fn editavel(g: *const Dialogo) bool {
        return g.fase != .fazendo;
    }

    /// O original é uma imagem parada.
    pub fn parada(g: *const Dialogo) bool {
        return g.aberto.ok and g.aberto.parada();
    }

    /// O estilo do texto em edição.
    pub fn estilo(g: *Dialogo) *lc.Estilo {
        return switch (g.alvo) {
            .principal => &g.p.estilo,
            .solto => |i| &g.p.soltos[i].est,
        };
    }

    pub fn solto(g: *Dialogo) ?*pj.Solto {
        return switch (g.alvo) {
            .principal => null,
            .solto => |i| &g.p.soltos[i],
        };
    }

    pub fn pesoUnico(g: *const Dialogo) bool {
        return g.conj.fontes[vaga(g.alvo)].pesoUnico();
    }

    pub fn resultado(g: *const Dialogo) ?*const lf.Feito {
        if (g.feito) |*f| if (std.meta.eql(g.feito_p, g.p)) return f;
        return null;
    }

    /// Depois de mexer nos textos por fora do campo.
    pub fn trocou(g: *Dialogo) void {
        g.ger +%= 1;
        g.hex_cor_sync = 0xFFFF_FFFF;
        g.arrumarAlvo();
    }

    /// Sempre há um texto em edição: sem a legenda principal, um dos soltos; sem nenhum, a
    /// legenda principal volta (vazia).
    fn arrumarAlvo(g: *Dialogo) void {
        if (g.p.modo == .nenhum and g.p.n == 0) {
            const e = g.p.estilo;
            g.p.modo = .meme;
            g.p.estilo = lc.Estilo.padrao(.meme);
            pj.copiarEfeitos(&g.p.estilo, &e);
        }
        switch (g.alvo) {
            .principal => if (g.p.modo == .nenhum) {
                g.alvo = .{ .solto = 0 };
            },
            .solto => |i| if (i >= g.p.n) {
                g.alvo = if (g.p.n > 0) .{ .solto = g.p.n - 1 } else .principal;
                g.arrumarAlvo();
            },
        }
    }
};

fn vaga(a: pj.Alvo) usize {
    return switch (a) {
        .principal => 0,
        .solto => |i| @as(usize, i) + 1,
    };
}

var dlg: ?Dialogo = null;

/// O que estava escrito e escolhido quando a janela fechou, para a próxima vez: voltar ao
/// seletor (Cancelar, Esc, o clique fora) não joga o trabalho fora.
const Lembranca = struct { p: pj.Projeto, aba: u8, cor_alvo: u8, url_hash: u64, enviado: bool };
var lembranca: ?Lembranca = null;

/// Arrastando na prévia ou num controle, os textos são refeitos no máximo uma vez a cada tanto
/// (eles são desenhados na thread da interface).
const intervalo_arrasto_ms: i64 = 50;
/// Parado por este tempo, o arquivo começa a ser feito (é dele o tamanho que aparece).
const espera_estimativa_ms: i64 = 700;
/// Parado por este tempo, a mudança vira um passo do desfazer.
const espera_desfazer_ms: i64 = 400;

/// Texturas que saem no começo do próximo quadro (a deste quadro ainda pode desenhá-las).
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

pub fn init(wake: u32) void {
    lf.init(wake);
}

/// O popup fechou (Esc, outro popup, Enviar): solta tudo antes de qualquer desenho do quadro.
pub fn varrer(st: *const state.State) void {
    esvaziarLixo();
    if (dlg != null and st.popup != .legenda_gif) fechar();
}

/// Solta a janela, a thread e as texturas. Só fora do desenho dela.
pub fn fechar() void {
    lf.encerrar();
    const g: *Dialogo = if (dlg) |*x| x else return;
    lembranca = .{ .p = g.p, .aba = g.aba, .cor_alvo = g.cor_alvo, .url_hash = std.hash.Wyhash.hash(0, g.fonte_url), .enviado = g.enviado };
    soltarTexturas(g);
    for (&g.cams) |*k| k.soltar();
    for (g.letras) |l| if (l) |x| x.fechar();
    if (g.rascunho.len > 0) alloc.free(g.rascunho);
    descartarFeito(g);
    g.hist.deinit(alloc);
    g.aberto.free();
    alloc.free(g.titulo);
    alloc.free(g.mostra);
    alloc.free(g.fonte_url);
    dlg = null;
    painel.fechar();
}

fn soltarTexturas(g: *Dialogo) void {
    for (&g.cams) |*k| {
        if (k.tex) |t| c.SDL_DestroyTexture(t);
        k.tex = null;
    }
    if (g.quadro_tex) |t| c.SDL_DestroyTexture(t);
    if (g.tira_tex) |t| c.SDL_DestroyTexture(t);
    g.quadro_tex = null;
    g.tira_tex = null;
    g.quadro_visto = 0;
}

/// O renderizador vai embora (a janela na bandeja): as texturas são refeitas no próximo
/// desenho, dos pixels guardados.
pub fn dropTexture() void {
    esvaziarLixo();
    painel.dropTexture();
    if (dlg) |*g| soltarTexturas(g);
}

/// Ao fechar o app (antes da pasta temporária e do libcurl saírem).
pub fn shutdown() void {
    fechar();
    esvaziarLixo();
}

fn descartarFeito(g: *Dialogo) void {
    if (g.feito) |*f| {
        // Salvo ou copiado, o arquivo fica até o app fechar (temporarios.limparTudo).
        if (g.feito_preso) {
            if (f.path) |p| alloc.free(p);
        } else f.jogar();
    }
    g.feito = null;
    g.feito_preso = false;
}

/// O GIF da `url` vem de fora (não do Discord, do computador nem da demonstração).
fn externo(url: []const u8) bool {
    return url.len > 0 and !std.mem.startsWith(u8, url, "demo:") and !std.mem.startsWith(u8, url, lf.prefixo_arquivo) and !media_url.discordHost(url);
}

// --- Abrir --------------------------------------------------------------------------------

/// Abre a janela para o GIF `g` do seletor (que estava em x, y).
pub fn abrir(ctx: *d.Ctx, g: types.Gif, x: f32, y: f32) void {
    const f = lc.fonte(g.full, g.src) orelse return;
    abrirCom(ctx, .{
        .titulo = if (g.title.len > 0) g.title else g.url,
        .mostra = if (!media_url.isVideo(g.src)) g.src else if (g.preview.len > 0 and !media_url.isVideo(g.preview)) g.preview else "",
        .url = f.url,
        .video = f.video,
        .w = g.width,
        .h = g.height,
        .origem = .{ .seletor = .{ x, y } },
    });
}

/// Uma imagem da conversa ou do visualizador. `url` é a do original; `mostra`, a que já está
/// na tela.
pub fn abrirMidia(ctx: *d.Ctx, url: []const u8, mostra: []const u8, nome: []const u8) void {
    abrirCom(ctx, .{ .titulo = semExtensao(nome), .mostra = mostra, .url = url, .origem = .conversa });
}

/// O arquivo `i` da bandeja: Enviar põe o novo no lugar dele.
pub fn abrirBandeja(ctx: *d.Ctx, i: usize) void {
    if (i >= ctx.st.uploads.items.len) return;
    const u = &ctx.st.uploads.items[i];
    abrirDoDisco(ctx, u.path, .bandeja);
}

fn abrirDoDisco(ctx: *d.Ctx, caminho: []const u8, origem: Origem) void {
    const url = std.mem.concat(alloc, u8, &.{ lf.prefixo_arquivo, caminho }) catch return;
    defer alloc.free(url);
    abrirCom(ctx, .{ .titulo = semExtensao(std.fs.path.basename(caminho)), .mostra = "", .url = url, .origem = origem });
}

fn semExtensao(nome: []const u8) []const u8 {
    const e = std.fs.path.extension(nome);
    return if (e.len > 0 and e.len < nome.len) nome[0 .. nome.len - e.len] else nome;
}

const Pedido = struct {
    titulo: []const u8,
    mostra: []const u8,
    url: []const u8,
    video: bool = false,
    w: u32 = 0,
    h: u32 = 0,
    origem: Origem,
};

fn abrirCom(ctx: *d.Ctx, a: Pedido) void {
    // As cópias antes de fechar a de agora: os textos do pedido podem ser dela.
    const titulo = alloc.dupe(u8, a.titulo) catch return;
    const mostra = alloc.dupe(u8, a.mostra) catch {
        alloc.free(titulo);
        return;
    };
    const url = alloc.dupe(u8, a.url) catch {
        alloc.free(titulo);
        alloc.free(mostra);
        return;
    };
    fechar();
    dlg = .{ .titulo = titulo, .mostra = mostra, .fonte_url = url, .video = a.video, .gif_w = a.w, .gif_h = a.h, .origem = a.origem, .fase = .baixando };
    const g = &dlg.?;
    if (lembranca) |*lm| {
        g.p = lm.p;
        g.aba = lm.aba;
        g.cor_alvo = lm.cor_alvo;
        // Depois de enviar, a aparência continua e os textos não.
        if (lm.enviado) {
            g.p.texto = @splat(0);
            g.p.texto_baixo = @splat(0);
            g.p.soltos = @splat(.{});
            g.p.n = 0;
        }
        // O corte, o trecho, os lugares e os efeitos são daquela imagem.
        if (lm.enviado or lm.url_hash != std.hash.Wyhash.hash(0, url)) {
            const zero: pj.Projeto = .{};
            g.p.ponta = zero.ponta;
            g.p.balao_pos = null;
            g.p.giro = 0;
            g.p.corte = pj.corte_inteiro;
            g.p.ini_ms = 0;
            g.p.fim_ms = 0;
            g.p.leg_ini = 0;
            g.p.leg_fim = 0;
            for (g.p.soltos[0..g.p.n]) |*s| {
                s.ini_ms = 0;
                s.fim_ms = 0;
            }
            pj.copiarEfeitos(&g.p.estilo, &zero.estilo);
        }
    } else _ = pj.lerAjustes(ctx.st.settings.gif_caption_look.slice(), &g.p);
    g.arrumarAlvo();
    g.p_antes = g.p;
    _ = g.hist.guardar(alloc, &g.p) catch {};
    if (!ctx.st.settings.gif_hosts and externo(url)) g.fase = .sem_previas else comecarAbrir(g);
    ctx.popup(.legenda_gif);
}

fn comecarAbrir(g: *Dialogo) void {
    g.fase = if (lf.abrir(g.fonte_url, g.video)) .baixando else .falhou;
}

// "Abrir arquivo…": o seletor do sistema devolve por app.zig, como o do papel de parede.
var pedindo = false;
var pedido_cancelado: std.atomic.Value(bool) = .init(false);
/// O arquivo escolhido, esperando o próximo desenho (abrir precisa do contexto dele).
var escolhido: ?[]u8 = null;

fn pedirArquivo(ctx: *d.Ctx) void {
    pedindo = true;
    pedido_cancelado.store(false, .release);
    ctx.act(.pick_caption_file);
}

/// Qualquer thread: o seletor foi cancelado.
pub fn cancelPick() void {
    pedido_cancelado.store(true, .release);
}

pub fn pollCancel() void {
    if (pedido_cancelado.swap(false, .acq_rel)) pedindo = false;
}

/// O seletor do sistema devolveu `path`: era para a legenda?
pub fn takePicked(st: *state.State, path: []const u8) bool {
    if (!pedindo) return false;
    pedindo = false;
    // A janela fechou enquanto o seletor estava aberto: o arquivo não vira anexo.
    if (st.popup != .legenda_gif or dlg == null) return true;
    if (escolhido) |e| alloc.free(e);
    escolhido = alloc.dupe(u8, path) catch null;
    return true;
}

// --- Sair -----------------------------------------------------------------------------------

fn guardarAjustes(g: *const Dialogo, st: *state.State) bool {
    var b: [256]u8 = undefined;
    const s = pj.escreverAjustes(&b, &g.p) orelse return false;
    if (s.len > st.settings.gif_caption_look.buf.len or std.mem.eql(u8, s, st.settings.gif_caption_look.slice())) return false;
    st.settings.gif_caption_look.set(s);
    return true;
}

fn sair(ctx: *d.Ctx, g: *Dialogo) void {
    if (guardarAjustes(g, ctx.st)) ctx.act(.save_settings);
    switch (g.origem) {
        .seletor => |p| @import("gif_picker.zig").voltar(ctx, p[0], p[1]),
        else => popup.close(ctx),
    }
}

/// Cancelar e o ×: fazendo o arquivo, só para de fazer (a janela fica, com tudo); senão volta
/// para onde estava (o texto e o estilo ficam para a próxima vez).
pub fn cancelar(ctx: *d.Ctx) void {
    const g: *Dialogo = if (dlg) |*x| x else return popup.close(ctx);
    if (g.fase == .fazendo) return pararDeFazer(g);
    sair(ctx, g);
}

/// O clique fora foi ignorado: o ImGui pôs o fundo do popup na frente da janela, e o
/// próximo clique nela contaria como fora. Ela volta para a frente no próximo desenho.
var trazer_frente = false;

/// Esc ou um clique fora da janela (ui/popup.zig). Fazendo o arquivo, o clique fora não faz
/// nada e o Esc só para de fazer. Cortando, o Esc sai do corte. true = a janela saiu.
pub fn foraOuEsc(ctx: *d.Ctx, esc: bool) bool {
    const g: *Dialogo = if (dlg) |*x| x else {
        popup.close(ctx);
        return true;
    };
    if (g.fase == .fazendo or (esc and g.cortando)) {
        if (g.fase == .fazendo) {
            if (esc) pararDeFazer(g);
        } else g.cortando = false;
        trazer_frente = true;
        return false;
    }
    sair(ctx, g);
    return true;
}

/// Desiste do que foi pedido e fica na janela. A thread sai sozinha, e o que ela fez vai embora.
fn pararDeFazer(g: *Dialogo) void {
    lf.pedirParada();
    g.quer = null;
    g.fase = .pronto;
    g.grande = false;
    g.erro_fazer = false;
    g.parado_p = g.p;
}

/// Para o QA: a fase da janela aberta, o texto, a reprodução escolhida, quantos textos soltos e
/// como acabou a última vez que fez o arquivo.
pub fn qaEstado() ?struct { fase: Fase, texto: []const u8, rep: lc.Reproducao, soltos: u8, pronto: ?u64, grande: bool, erro: bool, passada: u32, progresso: u32, p: *const pj.Projeto } {
    const g: *const Dialogo = if (dlg) |*x| x else return null;
    const t = switch (g.alvo) {
        .principal => pj.sliceDe(&g.p.texto),
        .solto => |i| pj.sliceDe(&g.p.soltos[i].texto),
    };
    return .{ .fase = g.fase, .texto = t, .rep = g.p.estilo.reproducao, .soltos = g.p.n, .pronto = if (g.resultado()) |f| f.size else null, .grande = g.grande, .erro = g.erro_fazer, .passada = lf.passada.load(.acquire), .progresso = lf.progresso.load(.acquire), .p = &g.p };
}

/// O caminho do arquivo pronto (o QA confere o GIF de verdade).
pub fn qaArquivo() ?[:0]const u8 {
    const g: *const Dialogo = if (dlg) |*x| x else return null;
    const f = g.resultado() orelse return null;
    return f.path;
}

pub const qa_segurar = &lf.qa_segurar;

/// O arquivo pronto para subir (app.zig): o caminho (c_allocator, passa para quem envia), o
/// canal e a conta de quando Enviar foi clicado, e o que mudou para caber no limite.
pub const Pronto = struct {
    path: [:0]u8,
    size: u64,
    w: u16,
    h: u16,
    canal: Id,
    conta: Id,
    plano: lc.Plano,
    /// No reverso e no vai-e-volta, os segundos do original que couberam na memória (null =
    /// coube tudo).
    reverso_s: ?u32 = null,
};

/// A thread terminou algo desde a última pergunta (a janela muda).
var atualizou = false;

pub fn mudou() bool {
    defer atualizou = false;
    return atualizou;
}

/// Thread da interface, a cada volta do laço: o que a thread terminou. Volta o arquivo pronto
/// para enviar (a janela fecha), ou null.
pub fn pump(st: *state.State) ?Pronto {
    if (lf.colher()) |r| {
        atualizou = true;
        receber(r, st);
    }
    const g: *Dialogo = if (dlg) |*x| x else return null;
    if (g.quer != .enviar or g.origem == .bandeja or st.popup != .legenda_gif) return null;
    const f = g.resultado() orelse return null;
    const out: Pronto = .{
        .path = f.path.?,
        .size = f.size,
        .w = @intCast(@min(f.w, 65535)),
        .h = @intCast(@min(f.h, 65535)),
        .canal = g.canal,
        .conta = g.conta,
        .plano = f.plano,
        .reverso_s = if (f.cortou_ms) |ms| @intCast(@min(ms / 1000, std.math.maxInt(u32))) else null,
    };
    g.feito = null;
    g.quer = null;
    g.enviado = true;
    _ = guardarAjustes(g, st);
    st.popup = .none;
    st.focus_input = true;
    atualizou = true;
    return out;
}

fn receber(res: lf.Resultado, st: *state.State) void {
    var r = res;
    const g: *Dialogo = if (dlg) |*x| x else {
        switch (r) {
            .abriu => |*a| a.free(),
            .fez => |*f| f.jogar(),
        }
        return;
    };
    switch (r) {
        .abriu => |a| {
            g.aberto.free();
            g.aberto = a;
            g.passo = 0;
            g.prox_ms = 0;
            g.quadro_visto = 0;
            g.fase = if (a.ok) .pronto else if (a.sem_ffmpeg) .sem_ffmpeg else .falhou;
            if (g.parada() and g.aba == 2) g.aba = 0;
        },
        .fez => |*f| {
            const vale = std.meta.eql(g.fazendo_p, g.p) and st.popup == .legenda_gif;
            if (f.parado or !vale) {
                f.jogar();
                return;
            }
            if (f.path != null) {
                descartarFeito(g);
                g.feito = f.*;
                g.feito_p = g.fazendo_p;
                g.grande = false;
                g.erro_fazer = false;
            } else {
                g.grande = f.grande;
                g.erro_fazer = !f.grande;
                g.parado_p = g.p;
                g.quer = null;
            }
            if (g.fase == .fazendo) g.fase = .pronto;
        },
    }
}

// --- O arquivo --------------------------------------------------------------------------------

fn temConteudo(g: *const Dialogo) bool {
    if (g.p.mudouImagem() or g.p.modo == .recorte) return true;
    if (pj.sliceDe(&g.p.texto).len > 0 and g.p.modo != .nenhum) return true;
    if (g.p.modo == .impact and pj.sliceDe(&g.p.texto_baixo).len > 0) return true;
    for (g.p.lista()) |*s| if (pj.sliceDe(&s.texto).len > 0) return true;
    return false;
}

fn semLetras(g: *const Dialogo) bool {
    for (g.cams[0 .. 1 + @as(usize, g.p.n)]) |*k| if (k.sem_letras) return true;
    return false;
}

fn podeFazer(g: *const Dialogo) bool {
    return g.fase == .pronto and g.aberto.ok and temConteudo(g) and !g.sem_fonte and !semLetras(g);
}

/// Cuida do arquivo: joga fora o que não vale mais, para a thread que faz um projeto antigo e
/// começa a fazer o de agora quando a pessoa para de mexer (ou já, se ela pediu).
fn cuidar(ctx: *d.Ctx, g: *Dialogo) void {
    if (!std.meta.eql(g.p, g.p_antes)) {
        g.p_antes = g.p;
        g.mudou_ms = ctx.now_ms;
        g.grande = false;
        g.erro_fazer = false;
    }
    const mexendo = c.ImGui_IsMouseDown(0);
    if (g.feito != null and !std.meta.eql(g.feito_p, g.p)) descartarFeito(g);
    if (g.hist.mudou(&g.p) and !mexendo) {
        const falta = g.mudou_ms + espera_desfazer_ms - ctx.now_ms;
        if (falta <= 0) {
            _ = g.hist.guardar(alloc, &g.p) catch {};
        } else anim.at(ctx.now_ms + falta);
    }
    if (!g.aberto.ok or g.fase == .baixando) return;
    const quer = g.quer != null;
    if (g.resultado() != null) return;
    if (lf.ocupada()) {
        if (!std.meta.eql(g.fazendo_p, g.p)) lf.pedirParada();
        anim.at(ctx.now_ms + 120);
        return;
    }
    if (!quer) {
        if (!podeFazer(g)) return;
        if (g.parado_p) |*x| if (std.meta.eql(x.*, g.p)) return;
        if (mexendo or !ctx.st.window_focused) return;
        const falta = g.mudou_ms + espera_estimativa_ms - ctx.now_ms;
        if (falta > 0) return anim.at(ctx.now_ms + falta);
    }
    var fz: lf.Fazer = .{ .p = g.p, .conj = g.conj, .w = g.aberto.w, .h = g.aberto.h, .total = g.aberto.total, .total_ms = g.aberto.total_ms, .gif = g.aberto.gif };
    // O mesmo estilo da prévia.
    fz.p.estilo = lc.efetivo(g.p.modo, g.p.estilo, g.conj.fontes[0].pesoUnico());
    fz.nome_len = lc.nomeArquivoExt(&fz.nome, g.titulo, if (g.parada()) ".png" else ".gif").len;
    g.fazendo_p = g.p;
    if (!lf.fazer(&fz, g.fonte_url)) {
        g.erro_fazer = true;
        g.parado_p = g.p;
        g.quer = null;
        if (g.fase == .fazendo) g.fase = .pronto;
    }
}

fn pedir(ctx: *d.Ctx, g: *Dialogo, q: Destino) void {
    g.canal = ctx.st.activeChannel() orelse 0;
    g.conta = ctx.store.me;
    g.grande = false;
    g.erro_fazer = false;
    g.quer = q;
    g.cortando = false;
    if (g.resultado() == null) g.fase = .fazendo;
}

/// Salvar, Copiar e a troca na bandeja, quando o arquivo fica pronto (Enviar é do `pump`).
fn entregar(ctx: *d.Ctx, g: *Dialogo) void {
    const q = g.quer orelse return;
    if (q == .enviar and g.origem != .bandeja) return;
    const f = g.resultado() orelse return;
    const path = f.path.?;
    g.quer = null;
    if (g.fase == .fazendo) g.fase = .pronto;
    switch (q) {
        .salvar => {
            var ub: [1200]u8 = undefined;
            const url = std.fmt.bufPrint(&ub, "{s}{s}", .{ lf.prefixo_arquivo, path }) catch return;
            g.feito_preso = true;
            exportar_ui.saveAs(ctx, .{ .url = url, .name = std.fs.path.basename(path) });
        },
        .copiar => {
            g.feito_preso = true;
            if (copiar.arquivo(path, if (g.parada()) "image/png" else "image/gif"))
                ctx.st.showToast(ctx.now_ms, false, "copiado", "copied", .{})
            else
                ctx.st.showToast(ctx.now_ms, true, "não deu para copiar", "couldn't copy", .{});
        },
        .enviar => {
            const antigo = g.fonte_url[lf.prefixo_arquivo.len..];
            const i = for (ctx.st.uploads.items, 0..) |*u, i| {
                if (std.mem.eql(u8, u.path, antigo)) break i;
            } else {
                ctx.st.showToast(ctx.now_ms, true, "o arquivo saiu da bandeja", "the file left the tray", .{});
                return;
            };
            // Um arquivo já salvo ou copiado fica onde está; a bandeja pode apagar o dela.
            ctx.act(.{ .replace_upload = .{ .index = i, .path = path, .size = f.size, .width = @intCast(@min(f.w, 65535)), .height = @intCast(@min(f.h, 65535)) } });
            g.feito = null;
            g.enviado = true;
            sair(ctx, g);
        },
    }
}

// --- As fontes e os textos da prévia ------------------------------------------------------------

fn textura(ctx: *d.Ctx, atual: *?*c.SDL_Texture, w: u32, h: u32) ?*c.SDL_Texture {
    if (atual.*) |t| {
        var tw: f32 = 0;
        var th: f32 = 0;
        _ = c.SDL_GetTextureSize(t, &tw, &th);
        if (@as(u32, @intFromFloat(tw)) == w and @as(u32, @intFromFloat(th)) == h) return t;
        jogarFora(t);
        atual.* = null;
    }
    const r = ctx.images.renderer orelse return null;
    const t = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(w), @intCast(h)) orelse return null;
    _ = c.SDL_SetTextureScaleMode(t, c.SDL_SCALEMODE_LINEAR);
    _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
    atual.* = t;
    return t;
}

pub fn enviarPixels(ctx: *d.Ctx, atual: *?*c.SDL_Texture, w: u32, h: u32, px: []const u8) void {
    const t = textura(ctx, atual, w, h) orelse return;
    _ = c.SDL_UpdateTexture(t, null, px.ptr, @intCast(w * 4));
    ctx.images.texture_changed = true;
}

/// As fontes de um estilo. Numa fonte de um peso só (Impact, Anton…) o negrito vale ligado
/// (também nas fontes reserva das outras escritas).
pub fn fontesDe(ctx: *d.Ctx, e: *const lc.Estilo) lr.Fontes {
    var f: lr.Fontes = .{};
    f.n = ctx.fonts.legendaFontesEstilo(e.fonte, e.nomeFamilia(), ctx.ui.name, e.negrito, &f.lista);
    if (f.pesoUnico() and !e.negrito) f.n = ctx.fonts.legendaFontesEstilo(e.fonte, e.nomeFamilia(), ctx.ui.name, true, &f.lista);
    f.emoji = ctx.fonts.emoji;
    return f;
}

fn letrasDe(ctx: *d.Ctx, g: *Dialogo, i: usize, e: *const lc.Estilo) ?*lr.Letras {
    var hs = std.hash.Wyhash.init(1);
    hs.update(&.{ e.fonte, @intFromBool(e.negrito) });
    if (e.fonte == lc.fonte_sistema) hs.update(&e.familia);
    const chave = hs.final() | 1;
    if (g.chaves[i] != chave) {
        g.chaves[i] = chave;
        g.conj.fontes[i] = fontesDe(ctx, e);
        if (g.letras[i]) |l| l.fechar();
        g.letras[i] = null;
        g.n_procuradas = 0;
    }
    if (g.letras[i] == null) g.letras[i] = lr.Letras.abrir(&g.conj.fontes[i]);
    return g.letras[i];
}

/// As letras do texto que nenhuma fonte da lista tem (japonês digitado com uma fonte só de
/// latim, por exemplo): procura no sistema uma que tenha, cada letra uma vez só e no máximo
/// algumas por vez (o fontconfig ordena todas as fontes a cada pergunta).
fn completar(ctx: *d.Ctx, g: *Dialogo, l: *lr.Letras, i: usize, texto: []const u8) void {
    const fs = &g.conj.fontes[i];
    var novas: usize = 0;
    var k: usize = 0;
    while (k < texto.len) {
        if (lc.emojiEm(texto, k)) |n| if (l.temEmoji(texto[k..][0..n])) {
            k += n;
            continue;
        };
        const n = @min(std.unicode.utf8ByteSequenceLength(texto[k]) catch 1, texto.len - k);
        const cp = std.unicode.utf8Decode(texto[k..][0..n]) catch 0xFFFD;
        k += n;
        if (cp <= ' ' or (cp >= 0x7F and cp < 0xA0) or l.tem(cp)) continue;
        const chave: u21 = cp;
        if (std.mem.indexOfScalar(u21, g.procuradas[0..g.n_procuradas], chave) != null) continue;
        if (novas >= 4 or g.n_procuradas >= g.procuradas.len or fs.n >= lr.max_fontes) break;
        g.procuradas[g.n_procuradas] = chave;
        g.n_procuradas += 1;
        novas += 1;
        const fl = fonts.legendaFonteDe(ctx.fonts, cp) orelse continue;
        const ja = for (fs.lista[0..fs.n]) |e| {
            if (e.data.ptr == fl.data.ptr and e.index == fl.index) break true;
        } else false;
        if (ja) continue;
        fs.lista[fs.n] = fl;
        fs.n += 1;
        l.mais(fl);
    }
}

fn hashEstilo(hs: *std.hash.Wyhash, e: *const lc.Estilo) void {
    // Os efeitos do GIF não mudam o texto.
    inline for (@typeInfo(lc.Estilo).@"struct".field_names) |n| {
        const efeito = comptime for ([_][]const u8{ "velocidade", "reproducao", "espelhar", "espelhar_v", "filtro", "tremor" }) |x| {
            if (std.mem.eql(u8, x, n)) break true;
        } else false;
        if (!efeito) hs.update(std.mem.asBytes(&@field(e, n)));
    }
}

/// O tamanho da imagem que sai (sem a barra).
pub fn dimsSaida(g: *const Dialogo) [2]u32 {
    const lado: u32 = if (g.parada()) g.p.lado_img else g.p.lado_gif;
    if (g.aberto.ok) return pj.dims(&g.p, g.aberto.w, g.aberto.h, lado);
    if (g.gif_w > 0 and g.gif_h > 0) return pj.dims(&g.p, g.gif_w, g.gif_h, lado);
    return .{ 480, 270 };
}

/// Os textos da prévia, refeitos quando o que está escrito, o estilo ou o tamanho mudam.
fn atualizarTextos(ctx: *d.Ctx, g: *Dialogo) void {
    const mexendo = c.ImGui_IsMouseDown(0);
    const saida = dimsSaida(g);
    // Numa imagem grande, arrastando, os textos são desenhados menores.
    const teto: f32 = if (mexendo) 640 else 1080;
    const dims = lc.escalar(saida, @min(1, teto / @as(f32, @floatFromInt(@max(saida[0], saida[1])))));
    if (mexendo and ctx.now_ms - g.camada_ms < intervalo_arrasto_ms) {
        anim.at(g.camada_ms + intervalo_arrasto_ms);
        return;
    }
    g.cam_dims = dims;
    g.sem_fonte = false;
    for (0..n_cam) |i| {
        const k = &g.cams[i];
        if (i > g.p.n) {
            if (k.sig != 0) {
                k.soltar();
                jogarFora(k.tex);
                k.* = .{};
            }
            continue;
        }
        var hs = std.hash.Wyhash.init(i + 7);
        hs.update(std.mem.asBytes(&dims));
        const est: *const lc.Estilo = if (i == 0) &g.p.estilo else &g.p.soltos[i - 1].est;
        hashEstilo(&hs, est);
        if (i == 0) {
            hs.update(&.{@intFromEnum(g.p.modo)});
            hs.update(&g.p.texto);
            if (g.p.modo == .impact) hs.update(&g.p.texto_baixo);
            if (g.p.modo == .balao or g.p.modo == .recorte) hs.update(std.mem.asBytes(&g.p.ponta));
            if (g.p.modo == .balao) if (g.p.balao_pos) |bp| hs.update(std.mem.asBytes(&bp));
        } else {
            const s = &g.p.soltos[i - 1];
            hs.update(&s.texto);
            hs.update(std.mem.asBytes(&s.tam));
            hs.update(std.mem.asBytes(&s.largura));
            hs.update(&.{@intFromBool(s.fundo)});
        }
        const sig = hs.final() | 1;
        const novo = sig != k.sig;
        if (novo) {
            k.sig = sig;
            k.soltar();
            g.camada_ms = ctx.now_ms;
            const l = letrasDe(ctx, g, i, est) orelse {
                g.sem_fonte = true;
                k.sig = 0;
                continue;
            };
            if (i == 0) {
                const t = pj.sliceDe(&g.p.texto);
                const b = if (g.p.modo == .impact) pj.sliceDe(&g.p.texto_baixo) else "";
                completar(ctx, g, l, i, t);
                completar(ctx, g, l, i, b);
                k.camada = lr.principal(l, &g.p, g.conj.fontes[0].pesoUnico(), dims[0], dims[1]);
                k.sem_letras = k.camada == null and g.p.modo != .nenhum and (t.len > 0 or b.len > 0);
            } else {
                const s = &g.p.soltos[i - 1];
                const t = pj.sliceDe(&s.texto);
                completar(ctx, g, l, i, t);
                k.sprite = lr.solto(l, s, dims[0], dims[1]);
                k.sem_letras = k.sprite == null and t.len > 0;
            }
        }
        const tam = k.tamanho() orelse {
            jogarFora(k.tex);
            k.tex = null;
            continue;
        };
        if (novo or k.tex == null) enviarPixels(ctx, &k.tex, tam[0], tam[1], k.pixels());
    }
}

// --- O quadro da prévia ---------------------------------------------------------------------------

/// Os quadros da prévia dentro do trecho: o primeiro e quantos.
fn faixa(g: *const Dialogo) [2]usize {
    const qs = g.aberto.previa;
    if (qs.len == 0) return .{ 0, 0 };
    const tr = g.p.trecho(g.aberto.total_ms);
    var a: usize = 0;
    while (a + 1 < qs.len and pj.dentro(qs[a].t, qs[a].ms, tr) == 0) a += 1;
    var b = a + 1;
    while (b < qs.len and pj.dentro(qs[b].t, qs[b].ms, tr) > 0) b += 1;
    return .{ a, b - a };
}

fn passos(n: usize, rep: lc.Reproducao) usize {
    return if (rep == .vai_volta and n > 2) n * 2 - 2 else n;
}

/// O quadro de agora (índice em `aberto.previa`).
fn quadroAgora(g: *const Dialogo) usize {
    const f = faixa(g);
    if (f[1] == 0) return 0;
    return f[0] + lf.ordem(g.passo % passos(f[1], g.p.estilo.reproducao), f[1], g.p.estilo.reproducao);
}

/// Em que instante do original a prévia está.
pub fn agoraMs(g: *const Dialogo) u32 {
    if (g.aberto.previa.len == 0 or g.parada()) return 0;
    return @max(g.aberto.previa[quadroAgora(g)].t, g.p.trecho(g.aberto.total_ms)[0]);
}

fn irPara(g: *Dialogo, t: u32) void {
    const f = faixa(g);
    if (f[1] == 0) return;
    var i: usize = f[0];
    while (i + 1 < f[0] + f[1] and g.aberto.previa[i + 1].t <= t) i += 1;
    const k = i - f[0];
    g.passo = if (g.p.estilo.reproducao == .reverso) f[1] - 1 - k else k;
    g.prox_ms = 0;
}

/// Anda a animação no ritmo do GIF que sai.
fn andar(ctx: *d.Ctx, g: *Dialogo) void {
    const f = faixa(g);
    if (f[1] < 2) {
        g.passo = 0;
        return;
    }
    const total = passos(f[1], g.p.estilo.reproducao);
    if (g.passo >= total) g.passo = 0;
    if (!g.tocando or g.cortando or g.puxando != null or !ctx.st.window_focused) {
        g.prox_ms = 0;
        return;
    }
    const tr = g.p.trecho(g.aberto.total_ms);
    const vel = std.math.clamp(g.p.estilo.velocidade, 0.25, 4.0);
    const Dur = struct {
        fn de(gg: *const Dialogo, t: [2]u32, v: f32) i64 {
            const q = &gg.aberto.previa[quadroAgora(gg)];
            const ms: f32 = @floatFromInt(@max(pj.dentro(q.t, q.ms, t), 1));
            return @intFromFloat(std.math.clamp(@round(ms / v), 16, 4000));
        }
    };
    if (g.prox_ms == 0) g.prox_ms = ctx.now_ms + Dur.de(g, tr, vel);
    if (ctx.now_ms >= g.prox_ms) {
        g.passo = (g.passo + 1) % total;
        const dur = Dur.de(g, tr, vel);
        g.prox_ms = if (ctx.now_ms - g.prox_ms > 400) ctx.now_ms + dur else g.prox_ms + dur;
    }
    anim.at(g.prox_ms);
}

/// Põe o quadro de agora, com o filtro, na textura.
fn atualizarQuadro(ctx: *d.Ctx, g: *Dialogo) void {
    if (!g.aberto.ok) return;
    var src: []const u8 = undefined;
    var w: u32 = undefined;
    var h: u32 = undefined;
    var visto: u64 = 1;
    if (g.parada() or g.aberto.previa.len == 0) {
        src = g.aberto.primeiro orelse return;
        w = g.aberto.pri_w;
        h = g.aberto.pri_h;
    } else {
        const i = quadroAgora(g);
        src = g.aberto.previa[i].rgba;
        w = g.aberto.prev_w;
        h = g.aberto.prev_h;
        visto += i;
    }
    const filtro = g.p.estilo.filtro;
    visto = visto << 8 | @intFromEnum(filtro);
    if (visto == g.quadro_visto and g.quadro_tex != null) return;
    const n = @as(usize, w) * h;
    if (filtro != .nenhum) {
        if (g.rascunho.len < n * 4) {
            if (g.rascunho.len > 0) alloc.free(g.rascunho);
            g.rascunho = &.{};
            g.rascunho = alloc.alloc(u8, n * 4) catch return;
        }
        for (0..n) |i| {
            const rgb = lc.filtrarPixel(src[i * 4 ..][0..3].*, filtro);
            g.rascunho[i * 4 ..][0..4].* = .{ rgb[0], rgb[1], rgb[2], 255 };
        }
        src = g.rascunho[0 .. n * 4];
    }
    enviarPixels(ctx, &g.quadro_tex, w, h, src);
    if (g.quadro_tex != null) g.quadro_visto = visto;
}

pub fn ref(t: *c.SDL_Texture) c.ImTextureRef {
    return .{ ._TexData = null, ._TexID = @intFromPtr(t) };
}

/// A imagem em `r`, cortada, girada e espelhada como sai. `inteira`: sem o corte.
pub fn desenharImagem(dl: *c.ImDrawList, tex: c.ImTextureRef, p: *const pj.Projeto, r: d.Rect, inteira: bool) void {
    var uv: [4][2]f32 = undefined;
    for ([4][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, 0..) |q, i| {
        uv[i] = if (inteira) pj.origem(p.giro, p.estilo.espelhar, p.estilo.espelhar_v, q) else pj.origemDaSaida(p, q[0], q[1]);
    }
    c.ImDrawList_AddImageQuadEx(dl, tex, d.v(r.x, r.y), d.v(r.right(), r.y), d.v(r.right(), r.bottom()), d.v(r.x, r.bottom()), d.v(uv[0][0], uv[0][1]), d.v(uv[1][0], uv[1][1]), d.v(uv[2][0], uv[2][1]), d.v(uv[3][0], uv[3][1]), 0xFFFFFFFF);
}

// --- A prévia -----------------------------------------------------------------------------------

fn caber(area: d.Rect, w: f32, h: f32) d.Rect {
    const k = @min(area.w / w, area.h / h);
    return .{ .x = area.x + (area.w - w * k) / 2, .y = area.y + (area.h - h * k) / 2, .w = w * k, .h = h * k };
}

fn palco(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, area: d.Rect) void {
    d.rect(dl, area, ctx.col(.rail).mix(d.Rgba.black, if (ctx.th.mode == .light) 0.06 else 0.28), 10);
    d.border(dl, area, ctx.col(.border), 10, 1);
    const dentro_r: d.Rect = .{ .x = area.x + 12, .y = area.y + 12, .w = area.w - 24, .h = area.h - 24 };
    if (g.cortando and g.aberto.ok) return palcoCorte(ctx, dl, g, dentro_r);

    const saida = dimsSaida(g);
    const cm: ?*const lr.Camada = if (g.cams[0].camada) |*x| x else null;
    const wf: f32 = @floatFromInt(saida[0]);
    const hf: f32 = @floatFromInt(saida[1]);
    const barra: f32 = if (cm) |x| @as(f32, @floatFromInt(x.barra)) / @as(f32, @floatFromInt(x.w)) * wf else 0;
    const pr = caber(dentro_r, wf, hf + barra);
    const bar_h = barra * pr.w / wf;
    const embaixo = if (cm) |x| x.barra_embaixo else false;
    const img: d.Rect = .{ .x = pr.x, .y = if (embaixo) pr.y else pr.y + bar_h, .w = pr.w, .h = pr.h - bar_h };
    qa.mark(img, "gif-caption-preview", .{});

    // O tremor ao vivo, recortado na área da imagem.
    var jx: f32 = 0;
    var jy: f32 = 0;
    const est = &g.p.estilo;
    const tremor: u32 = if (g.parada()) 0 else @max(@as(u32, est.tremor), if (est.filtro == .triggered) @as(u32, 48) else 0);
    if (tremor > 0 and g.tocando) {
        anim.at(ctx.now_ms + 45);
        const tick: u32 = @truncate(@as(u64, @intCast(@max(ctx.now_ms, 0))) / 45);
        const amp: f32 = @max(1.5, @min(img.w, img.h) * @as(f32, @floatFromInt(tremor)) / 1800.0);
        const h1 = (tick *% 2654435761) ^ 0x9E3779B9;
        const h2 = (tick *% 2246822519) ^ 0x85EBCA6B;
        jx = (@as(f32, @floatFromInt(h1 % 101)) / 50.0 - 1.0) * amp;
        jy = (@as(f32, @floatFromInt(h2 % 101)) / 50.0 - 1.0) * amp;
    }
    const di: d.Rect = .{ .x = img.x + jx, .y = img.y + jy, .w = img.w, .h = img.h };
    d.rect(dl, pr, d.Rgba.black.alpha(0.35), 0);
    c.ImDrawList_PushClipRect(dl, d.v(img.x, img.y), d.v(img.right(), img.bottom()), true);
    if (g.quadro_tex) |t| {
        desenharImagem(dl, ref(t), &g.p, di, false);
    } else {
        var desenhou = false;
        const pode_ver = g.mostra.len > 0 and (ctx.st.settings.gif_hosts or !externo(g.mostra));
        const scale = ctx.io.*.DisplayFramebufferScale.x;
        if (pode_ver) switch (ctx.images.getEx(g.mostra, 480 * scale, 480 * scale, ctx.st.window_focused)) {
            .ready => |t| {
                d.rect(dl, di, d.Rgba.white, 0);
                desenharImagem(dl, t.ref, &g.p, di, false);
                desenhou = true;
            },
            else => {},
        };
        if (!desenhou) _ = d.textClipped(dl, ctx.ui.get(.medium), 12, img.x + 8, d.centerY(img, 12), ctx.col(.muted), g.titulo, img.w - 16);
    }

    // Os textos do instante de agora, na ordem do arquivo.
    const vis: u8 = if (g.aberto.ok) pj.visiveis(&g.p, agoraMs(g), g.aberto.total_ms) else 0xFF;
    if (bar_h == 0 and vis & 1 != 0) if (g.cams[0].tex) |t| c.ImDrawList_AddImage(dl, ref(t), d.v(img.x, img.y), d.v(img.right(), img.bottom()));
    c.ImDrawList_PopClipRect(dl);
    c.ImDrawList_PushClipRect(dl, d.v(pr.x, pr.y), d.v(pr.right(), pr.bottom()), true);
    if (bar_h > 0) {
        const br: d.Rect = .{ .x = pr.x, .y = if (embaixo) pr.bottom() - bar_h else pr.y, .w = pr.w, .h = bar_h };
        if (vis & 1 != 0) {
            if (g.cams[0].tex) |t| c.ImDrawList_AddImage(dl, ref(t), d.v(br.x, br.y), d.v(br.right(), br.bottom()));
        } else d.rect(dl, br, d.Rgba.hex(est.cor_fundo), 0);
    }
    for (g.p.lista(), 1..) |*s, i| if (g.cams[i].sprite) |*sp| {
        if (vis & (@as(u8, 1) << @intCast(i)) == 0) continue;
        const t = g.cams[i].tex orelse continue;
        const r = retSprite(g, sp, s, img, .{ @floatFromInt(sp.w), @floatFromInt(sp.h) });
        c.ImDrawList_AddImage(dl, ref(t), d.v(r.x, r.y), d.v(r.right(), r.bottom()));
    };
    c.ImDrawList_PopClipRect(dl);
    d.border(dl, pr, d.Rgba.white.alpha(0.08), 0, 1);
    if (g.editavel()) mexer(ctx, dl, g, pr, img);
}

/// Onde cai na tela uma caixa de `tam` (na escala dos textos da prévia) com o centro no do
/// texto solto `s`.
fn retSprite(g: *const Dialogo, _: *const lr.Sprite, s: *const pj.Solto, img: d.Rect, tam: [2]f32) d.Rect {
    const k = img.w / @as(f32, @floatFromInt(g.cam_dims[0]));
    const w = tam[0] * k;
    const h = tam[1] * k;
    return .{ .x = img.x + s.x * img.w - w / 2, .y = img.y + s.y * img.h - h / 2, .w = w, .h = h };
}

const id_previa: usize = 0x7C10;
const alca_lado: f32 = 11;

/// Arrastar os textos, o balão e a ponta na prévia.
fn mexer(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, pr: d.Rect, img: d.Rect) void {
    const hb = d.hit(ctx, id_previa, pr);
    const mx = (ctx.mouse.x - img.x) / @max(img.w, 1);
    const my = (ctx.mouse.y - img.y) / @max(img.h, 1);
    const ac = ctx.col(.accent);

    // Quem está embaixo do mouse: o solto de cima primeiro.
    var sob: ?u8 = null;
    var k: usize = g.p.n;
    while (k > 0) : (k -= 1) if (g.cams[k].sprite) |*sp| {
        if (retSprite(g, sp, &g.p.soltos[k - 1], img, sp.caixa).contains(ctx.mouse.x, ctx.mouse.y)) {
            sob = @intCast(k - 1);
            break;
        }
    };
    const no_balao = if (g.p.modo == .balao) (if (g.cams[0].camada) |*cm| blk: {
        const b = cm.caixa_norm;
        break :blk b[2] > 0 and mx >= b[0] and mx <= b[0] + b[2] and my >= b[1] and my <= b[1] + b[3];
    } else false) else false;
    const alca: ?d.Rect = switch (g.alvo) {
        .principal => null,
        .solto => |i| if (g.cams[@as(usize, i) + 1].sprite) |*sp| blk: {
            const r = retSprite(g, sp, &g.p.soltos[i], img, sp.caixa);
            break :blk .{ .x = std.math.clamp(r.right(), pr.x + 6, pr.right() - 2) - alca_lado / 2, .y = std.math.clamp(r.bottom(), pr.y + 6, pr.bottom() - 2) - alca_lado / 2, .w = alca_lado, .h = alca_lado };
        } else null,
    };
    const na_alca = if (alca) |a| (d.Rect{ .x = a.x - 4, .y = a.y - 4, .w = a.w + 8, .h = a.h + 8 }).contains(ctx.mouse.x, ctx.mouse.y) else false;

    if (hb.hovered and c.ImGui_IsMouseClicked(0)) {
        if (na_alca) {
            const i = g.alvo.solto;
            const s = &g.p.soltos[i];
            g.arrasto = .{ .tamanho = .{ .i = i, .tam = s.tam, .dist = distancia(ctx, img, s) } };
        } else if (sob) |i| {
            if (vaga(g.alvo) != @as(usize, i) + 1) g.hex_cor_sync = 0xFFFF_FFFF;
            g.alvo = .{ .solto = i };
            g.arrasto = .{ .solto = .{ .i = i, .centro = .{ g.p.soltos[i].x, g.p.soltos[i].y }, .mouse = .{ mx, my } } };
        } else if (no_balao) {
            const b = g.cams[0].camada.?.caixa_norm;
            g.alvo = .principal;
            // Pega o balão onde ele está: o centro anda o que o mouse andar.
            g.arrasto = .{ .balao = .{ .centro = .{ b[0] + b[2] / 2, b[1] + b[3] / 2 }, .mouse = .{ mx, my } } };
        } else if ((g.p.modo == .balao or g.p.modo == .recorte) and img.contains(ctx.mouse.x, ctx.mouse.y)) {
            g.alvo = .principal;
            g.arrasto = .ponta;
        } else if (g.p.modo != .nenhum) g.alvo = .principal;
    }
    if (c.ImGui_IsMouseDown(0)) switch (g.arrasto) {
        .ponta => g.p.ponta = .{ std.math.clamp(mx, 0, 1), std.math.clamp(my, 0, 1) },
        .balao => |b| g.p.balao_pos = lc.arrastarCentro(b.centro, b.mouse, .{ std.math.clamp(mx, 0, 1), std.math.clamp(my, 0, 1) }),
        .solto => |a| if (a.i < g.p.n) {
            const s = &g.p.soltos[a.i];
            // Só depois de andar um pouco: clicar para escolher não tira do lugar.
            const andou = @abs(mx - a.mouse[0]) * img.w > 3 or @abs(my - a.mouse[1]) * img.h > 3;
            if (andou or s.x != a.centro[0] or s.y != a.centro[1]) {
                s.x = pj.ima(std.math.clamp(a.centro[0] + mx - a.mouse[0], 0, 1), 7 / @max(img.w, 1));
                s.y = pj.ima(std.math.clamp(a.centro[1] + my - a.mouse[1], 0, 1), 7 / @max(img.h, 1));
            }
            if (s.x == 0.5) d.line(dl, img.x + img.w / 2, img.y, img.x + img.w / 2, img.bottom(), ac.alpha(0.8), 1);
            if (s.y == 0.5) d.line(dl, img.x, img.y + img.h / 2, img.right(), img.y + img.h / 2, ac.alpha(0.8), 1);
        },
        .tamanho => |a| if (a.i < g.p.n) {
            const s = &g.p.soltos[a.i];
            s.tam = std.math.clamp(a.tam * distancia(ctx, img, s) / @max(a.dist, 1), pj.tam_min, pj.tam_max);
        },
        else => {},
    } else g.arrasto = .nada;

    if (!hb.hovered and g.arrasto == .nada) return;
    c.ImGui_SetMouseCursor(if (na_alca or g.arrasto == .tamanho) c.ImGuiMouseCursor_ResizeNWSE else if (sob != null or no_balao) c.ImGuiMouseCursor_ResizeAll else if (g.p.modo == .balao or g.p.modo == .recorte) c.ImGuiMouseCursor_Hand else c.ImGuiMouseCursor_Arrow);
    if (sob) |i| if (vaga(g.alvo) != @as(usize, i) + 1) {
        const sp = &g.cams[@as(usize, i) + 1].sprite.?;
        d.border(dl, retSprite(g, sp, &g.p.soltos[i], img, sp.caixa), ac.alpha(0.55), 3, 1);
    };
    switch (g.alvo) {
        .solto => |i| if (g.cams[@as(usize, i) + 1].sprite) |*sp| {
            d.border(dl, retSprite(g, sp, &g.p.soltos[i], img, sp.caixa), ac, 3, 1.5);
            const a = alca.?;
            d.rect(dl, a, d.Rgba.white, 3);
            d.border(dl, a, ac, 3, 1.5);
        },
        .principal => if (g.p.modo == .balao or g.p.modo == .recorte) desenharPonta(ctx, dl, g, img),
    }
}

fn distancia(ctx: *const d.Ctx, img: d.Rect, s: *const pj.Solto) f32 {
    const dx = ctx.mouse.x - (img.x + s.x * img.w);
    const dy = ctx.mouse.y - (img.y + s.y * img.h);
    return @sqrt(dx * dx + dy * dy);
}

/// A marca da ponta na prévia, onde a ponta está de verdade (no recorte embaixo, virada, e
/// com os limites dela). Arrastando, a camada atrasa até `intervalo_arrasto_ms`: uma linha
/// do meio da base até o mouse e o contorno do balão no lugar novo mostram já o que muda.
fn desenharPonta(ctx: *d.Ctx, dl: *c.ImDrawList, g: *const Dialogo, img: d.Rect) void {
    const ac = ctx.col(.accent);
    const P = struct {
        fn em(r: d.Rect, p: [2]f32) [2]f32 {
            return .{ r.x + p[0] * r.w, r.y + p[1] * r.h };
        }
        fn marca(dl_: *c.ImDrawList, t: [2]f32, cor: d.Rgba) void {
            c.ImDrawList_AddCircleEx(dl_, d.v(t[0], t[1]), 6, cor.u(), 0, 1.8, 0);
            d.circle(dl_, t[0], t[1], 2.2, cor);
        }
    };
    const cm = g.cams[0].camada orelse return P.marca(dl, P.em(img, g.p.ponta), ac);
    var tip: [2]f32 = P.em(img, g.p.ponta);
    if (cm.cauda_norm) |cn| {
        if (!std.meta.eql(cm.ponta_usada, g.p.ponta) and g.arrasto != .balao) {
            const b = P.em(img, cn[0]);
            d.line(dl, b[0], b[1], tip[0], tip[1], ac.alpha(0.85), 2);
        } else tip = P.em(img, cn[1]);
    }
    if (g.arrasto == .balao) if (g.p.balao_pos) |bp| if (!std.meta.eql(cm.pos_usada, g.p.balao_pos)) {
        const c0 = cm.caixa_norm;
        d.border(dl, .{ .x = img.x + (bp[0] - c0[2] / 2) * img.w, .y = img.y + (bp[1] - c0[3] / 2) * img.h, .w = c0[2] * img.w, .h = c0[3] * img.h }, ac.alpha(0.85), 6, 1.5);
    };
    P.marca(dl, tip, ac);
}

/// O tamanho da imagem inteira, girada (sem o corte).
fn inteiraDims(g: *const Dialogo) [2]f32 {
    const o = pj.orientado(g.aberto.w, g.aberto.h, g.p.giro);
    return .{ @floatFromInt(o[0]), @floatFromInt(o[1]) };
}

/// A proporção do corte na escala dele (de 0 a 1 dos dois lados), ou null se é livre.
pub fn proporcaoDoCorte(g: *const Dialogo) ?f32 {
    if (g.proporcao <= 0) return null;
    const o = inteiraDims(g);
    return g.proporcao * o[1] / o[0];
}

fn palcoCorte(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, area: d.Rect) void {
    const o = inteiraDims(g);
    const img = caber(area, o[0], o[1]);
    qa.mark(img, "gif-caption-crop-area", .{});
    if (g.quadro_tex) |t| desenharImagem(dl, ref(t), &g.p, img, true);
    const cr = g.p.corte;
    const r: d.Rect = .{ .x = img.x + cr[0] * img.w, .y = img.y + cr[1] * img.h, .w = cr[2] * img.w, .h = cr[3] * img.h };
    const esc = d.Rgba.black.alpha(0.58);
    d.rect(dl, .{ .x = img.x, .y = img.y, .w = img.w, .h = r.y - img.y }, esc, 0);
    d.rect(dl, .{ .x = img.x, .y = r.bottom(), .w = img.w, .h = img.bottom() - r.bottom() }, esc, 0);
    d.rect(dl, .{ .x = img.x, .y = r.y, .w = r.x - img.x, .h = r.h }, esc, 0);
    d.rect(dl, .{ .x = r.right(), .y = r.y, .w = img.right() - r.right(), .h = r.h }, esc, 0);
    for (1..3) |i| {
        const f = @as(f32, @floatFromInt(i)) / 3;
        d.line(dl, r.x + r.w * f, r.y, r.x + r.w * f, r.bottom(), d.Rgba.white.alpha(0.3), 1);
        d.line(dl, r.x, r.y + r.h * f, r.right(), r.y + r.h * f, d.Rgba.white.alpha(0.3), 1);
    }
    d.border(dl, r, d.Rgba.white, 0, 1.5);

    // As alças: os cantos, e o meio dos lados quando a proporção é livre.
    const Ponto = struct { a: pj.Alca, x: f32, y: f32, cur: c_int };
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    const alcas = [_]Ponto{
        .{ .a = .on, .x = r.x, .y = r.y, .cur = c.ImGuiMouseCursor_ResizeNWSE },
        .{ .a = .ls, .x = r.right(), .y = r.bottom(), .cur = c.ImGuiMouseCursor_ResizeNWSE },
        .{ .a = .ln, .x = r.right(), .y = r.y, .cur = c.ImGuiMouseCursor_ResizeNESW },
        .{ .a = .os, .x = r.x, .y = r.bottom(), .cur = c.ImGuiMouseCursor_ResizeNESW },
        .{ .a = .mn, .x = cx, .y = r.y, .cur = c.ImGuiMouseCursor_ResizeNS },
        .{ .a = .ms, .x = cx, .y = r.bottom(), .cur = c.ImGuiMouseCursor_ResizeNS },
        .{ .a = .om, .x = r.x, .y = cy, .cur = c.ImGuiMouseCursor_ResizeEW },
        .{ .a = .lm, .x = r.right(), .y = cy, .cur = c.ImGuiMouseCursor_ResizeEW },
    };
    const usa = alcas[0..if (g.proporcao > 0) 4 else 8];
    for (usa) |a| {
        const q: d.Rect = .{ .x = a.x - 5, .y = a.y - 5, .w = 10, .h = 10 };
        d.rect(dl, q, d.Rgba.white, 2);
        d.border(dl, q, ctx.col(.accent), 2, 1.5);
    }
    if (!g.editavel()) return;
    const hb = d.hit(ctx, id_previa + 1, .{ .x = img.x - 10, .y = img.y - 10, .w = img.w + 20, .h = img.h + 20 });
    var qual: ?pj.Alca = null;
    var cur: c_int = c.ImGuiMouseCursor_Arrow;
    for (usa) |a| if (@abs(ctx.mouse.x - a.x) < 12 and @abs(ctx.mouse.y - a.y) < 12) {
        qual = a.a;
        cur = a.cur;
        break;
    };
    if (qual == null and r.contains(ctx.mouse.x, ctx.mouse.y)) {
        qual = .mm;
        cur = c.ImGuiMouseCursor_ResizeAll;
    }
    const m: [2]f32 = .{ (ctx.mouse.x - img.x) / @max(img.w, 1), (ctx.mouse.y - img.y) / @max(img.h, 1) };
    if (hb.hovered and c.ImGui_IsMouseClicked(0)) if (qual) |q| {
        g.arrasto = .{ .corte = .{ .alca = q, .corte = cr, .mouse = m } };
    };
    if (!c.ImGui_IsMouseDown(0)) {
        g.arrasto = .nada;
    } else if (g.arrasto == .corte) {
        const a = g.arrasto.corte;
        g.p.corte = pj.corteValido(pj.moverCorte(a.corte, a.alca, m[0] - a.mouse[0], m[1] - a.mouse[1], proporcaoDoCorte(g)));
    }
    if (hb.hovered or g.arrasto == .corte) c.ImGui_SetMouseCursor(cur);
}

// --- A linha do tempo -----------------------------------------------------------------------------

/// "1,4 s" (com a vírgula ou o ponto da língua).
pub fn tempo(buf: []u8, ms: u32) []const u8 {
    return i18n.fmt(buf, "{d},{d} s", "{d}.{d} s", .{ ms / 1000, ms % 1000 / 100 });
}

fn fazerTira(ctx: *d.Ctx, g: *Dialogo) void {
    if (g.tira_tex != null) return;
    const qs = g.aberto.previa;
    const tw: u32 = 72;
    const th: u32 = 56;
    const w = tw * n_tira;
    const px = alloc.alloc(u8, @as(usize, w) * th * 4) catch return;
    defer alloc.free(px);
    const um = alloc.alloc(u8, @as(usize, tw) * th * 4) catch return;
    defer alloc.free(um);
    for (0..n_tira) |i| {
        const t = @as(u64, g.aberto.total_ms) * (2 * i + 1) / (2 * n_tira);
        var k: usize = 0;
        while (k + 1 < qs.len and qs[k + 1].t <= t) k += 1;
        // O meio do quadro, enchendo a casa.
        const sw = g.aberto.prev_w;
        const sh = g.aberto.prev_h;
        const esc = @min(@as(f32, @floatFromInt(sw)) / tw, @as(f32, @floatFromInt(sh)) / th);
        for (0..th) |y| for (0..tw) |x| {
            const fx = @as(f32, @floatFromInt(sw)) / 2 + (@as(f32, @floatFromInt(x)) + 0.5 - tw / 2) * esc;
            const fy = @as(f32, @floatFromInt(sh)) / 2 + (@as(f32, @floatFromInt(y)) + 0.5 - th / 2) * esc;
            const sx: usize = @intFromFloat(std.math.clamp(fx, 0, @as(f32, @floatFromInt(sw - 1))));
            const sy: usize = @intFromFloat(std.math.clamp(fy, 0, @as(f32, @floatFromInt(sh - 1))));
            um[(y * tw + x) * 4 ..][0..4].* = qs[k].rgba[(sy * sw + sx) * 4 ..][0..4].*;
        };
        for (0..th) |y| @memcpy(px[(y * w + i * tw) * 4 ..][0 .. tw * 4], um[y * tw * 4 ..][0 .. tw * 4]);
    }
    enviarPixels(ctx, &g.tira_tex, w, th, px);
}

const linha_h: f32 = 56;

/// Tocar/parar, a tira com as pontas do trecho e, embaixo dela, quando o texto em edição aparece.
fn linhaDoTempo(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y: f32, w: f32) void {
    fazerTira(ctx, g);
    const total = @max(g.aberto.total_ms, 1);
    const on = g.editavel();
    const br: d.Rect = .{ .x = x, .y = y + 2, .w = 32, .h = 32 };
    const hb = d.hit(ctx, id_previa + 2, br);
    qa.mark(br, "gif-caption-play", .{});
    d.rect(dl, br, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail), 8);
    const ink = ctx.col(.text);
    const bcx = br.x + br.w / 2;
    const bcy = br.y + br.h / 2;
    if (g.tocando) {
        d.rect(dl, .{ .x = bcx - 5, .y = bcy - 6, .w = 3.5, .h = 12 }, ink, 1);
        d.rect(dl, .{ .x = bcx + 1.5, .y = bcy - 6, .w = 3.5, .h = 12 }, ink, 1);
    } else c.ImDrawList_AddTriangleFilled(dl, d.v(bcx - 4, bcy - 6.5), d.v(bcx + 7, bcy), d.v(bcx - 4, bcy + 6.5), ink.u());
    d.tip(ctx, br, if (g.tocando) i18n.tr("Pausar", "Pause") else i18n.tr("Tocar", "Play"), hb.hovered);
    if (hb.clicked) g.tocando = !g.tocando;

    const t: d.Rect = .{ .x = x + 46, .y = y, .w = w - 54, .h = 36 };
    qa.mark(t, "gif-caption-timeline", .{});
    if (g.tira_tex) |tex| c.ImDrawList_AddImageRounded(dl, ref(tex), d.v(t.x, t.y), d.v(t.right(), t.bottom()), d.v(0, 0), d.v(1, 1), 0xFFFFFFFF, 5, 0);
    const Pos = struct {
        fn px(r: d.Rect, ms: u32, tot: u32) f32 {
            return r.x + r.w * @as(f32, @floatFromInt(ms)) / @as(f32, @floatFromInt(tot));
        }
    };
    const tr = g.p.trecho(total);
    const xa = Pos.px(t, tr[0], total);
    const xb = Pos.px(t, tr[1], total);
    const esc = ctx.col(.surface).alpha(0.8);
    if (xa > t.x) d.rect(dl, .{ .x = t.x, .y = t.y, .w = xa - t.x, .h = t.h }, esc, 0);
    if (xb < t.right()) d.rect(dl, .{ .x = xb, .y = t.y, .w = t.right() - xb, .h = t.h }, esc, 0);
    const ac = ctx.col(.accent);
    d.border(dl, .{ .x = xa, .y = t.y, .w = xb - xa, .h = t.h }, ac, 5, 2);
    for ([_]f32{ xa - 7, xb }) |hx| {
        d.rect(dl, .{ .x = hx, .y = t.y, .w = 7, .h = t.h }, ac, 3);
        d.rect(dl, .{ .x = hx + 3, .y = t.y + 11, .w = 1.5, .h = t.h - 22 }, ctx.col(.accent_text), 0);
    }

    // Quando o texto em edição aparece.
    const sl: d.Rect = .{ .x = t.x, .y = t.bottom() + 6, .w = t.w, .h = 9 };
    const ini, const fim = janelaDoAlvo(g);
    const jt = pj.janela(ini.*, fim.*, total);
    const ta = Pos.px(sl, jt[0], total);
    const tb = Pos.px(sl, jt[1], total);
    d.rect(dl, sl, ctx.col(.rail), 4.5);
    const cor_t = ctx.col(.text).mix(ac, 0.35);
    d.rect(dl, .{ .x = ta, .y = sl.y, .w = @max(tb - ta, 4), .h = sl.h }, cor_t, 4.5);
    qa.mark(sl, "gif-caption-text-time", .{});

    // A posição de agora.
    const agora = agoraMs(g);
    const xp = Pos.px(t, agora, total);
    d.rect(dl, .{ .x = xp - 1.5, .y = t.y - 3, .w = 3, .h = t.h + 6 }, d.Rgba.black.alpha(0.5), 1.5);
    d.rect(dl, .{ .x = xp - 1, .y = t.y - 3, .w = 2, .h = t.h + 6 }, d.Rgba.white, 1);

    const h1 = d.hit(ctx, id_previa + 3, .{ .x = t.x - 8, .y = t.y - 2, .w = t.w + 16, .h = t.h + 3 });
    const h2 = d.hit(ctx, id_previa + 4, .{ .x = sl.x - 8, .y = sl.y - 4, .w = sl.w + 16, .h = sl.h + 8 });
    const perto_a = @abs(ctx.mouse.x - (xa - 3));
    const perto_b = @abs(ctx.mouse.x - (xb + 3));
    if (c.ImGui_IsMouseClicked(0)) {
        if (h1.hovered) {
            g.puxando = if (on and @min(perto_a, perto_b) < 10) (if (perto_a < perto_b) 0 else 1) else 4;
        } else if (h2.hovered and on) {
            g.puxando = if (@abs(ctx.mouse.x - ta) < @abs(ctx.mouse.x - tb)) 2 else 3;
        }
    }
    if (!c.ImGui_IsMouseDown(0)) g.puxando = null;
    if (g.puxando) |q| {
        const ms: u32 = @intFromFloat(std.math.clamp((ctx.mouse.x - t.x) / t.w, 0, 1) * @as(f32, @floatFromInt(total)));
        switch (q) {
            0, 1 => {
                const r = pj.moverPonta(tr, @intCast(q), ms, total, 100);
                g.p.ini_ms = r[0];
                g.p.fim_ms = r[1];
                irPara(g, if (q == 0) r[0] else (if (r[1] == 0) total else r[1]) -| 1);
            },
            2, 3 => {
                const r = pj.moverPonta(jt, @intCast(q - 2), ms, total, 100);
                ini.* = r[0];
                fim.* = r[1];
                irPara(g, if (q == 2) r[0] else (if (r[1] == 0) total else r[1]) -| 1);
            },
            else => irPara(g, ms),
        }
        var b1: [24]u8 = undefined;
        const s = tempo(&b1, ms);
        const f = ctx.ui.get(.medium);
        const tw = d.width(f, 11.5, s) + 12;
        const lr_: d.Rect = .{ .x = std.math.clamp(ctx.mouse.x - tw / 2, t.x, t.right() - tw), .y = t.y - 24, .w = tw, .h = 19 };
        d.rect(dl, lr_, ctx.col(.overlay), 5);
        d.border(dl, lr_, ctx.col(.border), 5, 1);
        d.text(dl, f, 11.5, lr_.x + 6, d.centerY(lr_, 11.5), ctx.col(.text), s);
    }
    if ((h1.hovered and on and @min(perto_a, perto_b) < 10) or h2.hovered) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeEW);
    d.tip(ctx, sl, i18n.tr("Quando este texto aparece: arraste as pontas", "When this text shows: drag the ends"), h2.hovered and g.puxando == null);
}

/// O começo e o fim (ms do original) do texto em edição.
pub fn janelaDoAlvo(g: *Dialogo) struct { *u32, *u32 } {
    return switch (g.alvo) {
        .principal => .{ &g.p.leg_ini, &g.p.leg_fim },
        .solto => |i| .{ &g.p.soltos[i].ini_ms, &g.p.soltos[i].fim_ms },
    };
}

// --- Os textos --------------------------------------------------------------------------------------

const id_textos: usize = 0x7C40;

/// Uma pílula para cada texto, com o × de tirar, e "+ Texto".
fn pilulas(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x0: f32, y: f32, w: f32) void {
    var x = x0;
    const f = ctx.ui.get(.medium);
    const on = g.editavel();
    var tirar: ?usize = null;
    const cabem: f32 = @floatFromInt(@as(usize, g.p.n) + 2);
    const max_w = @max(46, (w - 6 * cabem) / cabem);
    for (0..1 + @as(usize, g.p.n)) |i| {
        if (i == 0 and g.p.modo == .nenhum) continue;
        const t = if (i == 0) pj.sliceDe(&g.p.texto) else pj.sliceDe(&g.p.soltos[i - 1].texto);
        var nb: [32]u8 = undefined;
        // O começo do que está escrito diz mais que um número.
        const linha = std.mem.sliceTo(t, '\n');
        const nome = if (linha.len > 0) linha else if (i == 0) i18n.tr("Legenda", "Caption") else i18n.fmt(&nb, "Texto {d}", "Text {d}", .{i});
        const sel = vaga(g.alvo) == i;
        // Um texto só não tem o que tirar (é só apagar o que está escrito).
        const tem_x = sel and on and (g.p.n > 0 and !(i > 0 and g.p.n == 1 and g.p.modo == .nenhum));
        const pw = @min(@min(max_w, 150), d.width(f, 12, nome) + 22 + (if (tem_x) @as(f32, 16) else 0));
        const r: d.Rect = .{ .x = x, .y = y, .w = pw, .h = 26 };
        const xr: d.Rect = .{ .x = r.right() - 22, .y = r.y + 3, .w = 20, .h = 20 };
        const hx: ?d.Hit = if (tem_x) d.hit(ctx, id_textos + 20 + i, xr) else null;
        const hb = d.hit(ctx, id_textos + i, if (tem_x) .{ .x = r.x, .y = r.y, .w = r.w - 22, .h = r.h } else r);
        qa.mark(r, "gif-caption-layer:{d}", .{i});
        d.rect(dl, r, if (sel) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 13);
        d.border(dl, r, if (sel) ctx.col(.accent) else ctx.col(.border), 13, if (sel) 1.3 else 1);
        _ = d.textClipped(dl, f, 12, r.x + 11, d.centerY(r, 12), if (sel) ctx.col(.text) else ctx.col(.muted), nome, r.w - 20 - (if (tem_x) @as(f32, 14) else 0));
        if (hx) |h| {
            qa.mark(xr, "gif-caption-layer-x:{d}", .{i});
            const xc = xr.x + 9;
            const yc = xr.y + 10;
            const cor = if (h.hovered) ctx.col(.danger) else ctx.col(.muted);
            d.line(dl, xc - 3.5, yc - 3.5, xc + 3.5, yc + 3.5, cor, 1.5);
            d.line(dl, xc + 3.5, yc - 3.5, xc - 3.5, yc + 3.5, cor, 1.5);
            d.tip(ctx, xr, i18n.tr("Tirar este texto (Delete)", "Remove this text (Delete)"), h.hovered);
            if (h.clicked) tirar = i;
        }
        if (hb.clicked and !sel) {
            g.alvo = if (i == 0) .principal else .{ .solto = @intCast(i - 1) };
            g.hex_cor_sync = 0xFFFF_FFFF;
        }
        x = r.right() + 6;
    }
    const ml = i18n.tr("+ Texto", "+ Text");
    const mr: d.Rect = .{ .x = x, .y = y, .w = d.width(f, 12, ml) + 22, .h = 26 };
    const pode = on and g.p.n < pj.max_soltos;
    const hm = d.hit(ctx, id_textos + 40, mr);
    qa.mark(mr, "gif-caption-add", .{});
    if (hm.hovered and pode) d.rect(dl, mr, ctx.col(.hover), 13);
    d.border(dl, mr, ctx.col(.border), 13, 1);
    d.text(dl, f, 12, mr.x + 11, d.centerY(mr, 12), if (pode) ctx.col(.accent) else ctx.col(.faint), ml);
    d.tip(ctx, mr, if (g.p.n < pj.max_soltos) i18n.tr("Mais um texto, para arrastar na imagem", "Another text, to drag on the image") else i18n.tr("São no máximo 6 textos soltos", "Up to 6 loose texts"), hm.hovered);
    if (hm.clicked and pode) if (pj.maisSolto(&g.p)) |i| {
        g.alvo = .{ .solto = i };
        g.trocou();
        focar = true;
    };
    if (tirar) |i| tirarTexto(g, i);
}

fn tirarTexto(g: *Dialogo, i: usize) void {
    if (i == 0) {
        g.p.texto = @splat(0);
        g.p.texto_baixo = @splat(0);
        g.p.modo = .nenhum;
        g.p.leg_ini = 0;
        g.p.leg_fim = 0;
        g.alvo = .{ .solto = 0 };
    } else pj.tirarSolto(&g.p, @intCast(i - 1));
    g.trocou();
}

/// O campo do texto recebe o foco no próximo desenho.
var focar = false;

fn campo(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, r: d.Rect, qual: u8, dica: []const u8, buf: *pj.Texto) void {
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 6));
    var ib: [48]u8 = undefined;
    const id = std.fmt.bufPrintSentinel(&ib, "##legenda-{d}-{d}-{d}", .{ vaga(g.alvo), qual, g.ger }, 0) catch return;
    c.ImGui_PushFontFloat(ctx.ui.get(.regular), 14);
    c.ImGui_SetCursorScreenPos(d.v(r.x + 8, r.y + 5));
    const flags: c_int = c.ImGuiInputTextFlags_WordWrap | (if (g.editavel()) 0 else c.ImGuiInputTextFlags_ReadOnly);
    _ = c.ImGui_InputTextMultilineEx(id.ptr, buf, buf.len, d.v(r.w - 14, r.h - 8), flags, null, null);
    const ativo = c.ImGui_IsItemActive();
    c.ImGui_PopFont();
    if (ativo) d.border(dl, r, ctx.col(.accent).alpha(0.7), @max(ctx.th.radius, 6), 1);
    if (buf[0] == 0) _ = d.textClipped(dl, ctx.ui.get(.regular), 14, r.x + 12, r.y + 8, ctx.col(.faint), dica, r.w - 24);
    pj.limparSobra(buf);
}

// --- A janela ----------------------------------------------------------------------------------------

const id_enviar: usize = 0x7C00;
const id_cancelar: usize = 0x7C01;
const id_fechar: usize = 0x7C02;
const id_reset: usize = 0x7C03;
const id_salvar: usize = 0x7C04;
const id_copiar: usize = 0x7C05;
const id_arquivo: usize = 0x7C06;
const id_previas: usize = 0x7C07;
const id_desfazer: usize = 0x7C08;
const id_refazer: usize = 0x7C09;

const Aviso = struct { texto: []const u8, ruim: bool };

/// O texto de estado embaixo do campo (null = nenhum).
fn estado(buf: []u8, g: *const Dialogo) ?Aviso {
    const mb = limite / (1024 * 1024);
    switch (g.fase) {
        .sem_previas => return null,
        .baixando => return .{ .texto = i18n.tr("Abrindo…", "Opening…"), .ruim = false },
        .falhou => return .{ .texto = if (std.mem.startsWith(u8, g.fonte_url, lf.prefixo_arquivo))
            i18n.tr("Não deu para abrir este arquivo. Vale GIF, PNG, JPEG, WebP, BMP e, com o FFmpeg, vídeo curto, até 64 MB.", "Couldn't open this file. GIF, PNG, JPEG, WebP, BMP and, with FFmpeg, short video work, up to 64 MB.")
        else
            i18n.tr("Não deu para abrir este GIF.", "Couldn't open this GIF."), .ruim = true },
        .sem_ffmpeg => return .{ .texto = i18n.tr("Este GIF só existe em vídeo (MP4), e abrir vídeo precisa do FFmpeg, que não foi encontrado. Ele pode ser escolhido em Configurações → Chat → Vídeos.", "This GIF only exists as a video (MP4), and opening video needs FFmpeg, which wasn't found. You can pick it in Settings → Chat → Videos."), .ruim = true },
        .fazendo => {
            const pct = lf.progresso.load(.acquire) / 10;
            return .{ .texto = if (lf.passada.load(.acquire) == 0)
                i18n.fmt(buf, "Fazendo o arquivo… {d}%", "Making the file… {d}%", .{pct})
            else
                i18n.fmt(buf, "Passou de {d} MB: fazendo menor… {d}%", "Over {d} MB: making it smaller… {d}%", .{ mb, pct }), .ruim = false };
        },
        .pronto => {},
    }
    if (g.sem_fonte) return .{ .texto = i18n.tr("Nenhuma fonte do sistema serve para a legenda.", "No system font works for the caption."), .ruim = true };
    if (semLetras(g)) return .{ .texto = i18n.tr("Nenhuma fonte do sistema tem as letras desta legenda.", "No system font has the letters in this caption."), .ruim = true };
    if (g.grande) return .{ .texto = i18n.fmt(buf, "Nem menor e com menos quadros coube em {d} MB. Corte o tempo ou a imagem.", "Even smaller and with fewer frames, it didn't fit in {d} MB. Trim the time or crop the image.", .{mb}), .ruim = true };
    if (g.erro_fazer) return .{ .texto = i18n.tr("Não deu para fazer o arquivo.", "Couldn't make the file."), .ruim = true };
    if (g.resultado()) |f| {
        if (f.cortou_ms) |ms| return .{ .texto = i18n.fmt(buf, "De trás para a frente, só os primeiros {d} s couberam na memória.", "Backwards, only the first {d} s fit in memory.", .{ms / 1000}), .ruim = false };
        if (f.plano.passo > 1) return .{ .texto = i18n.fmt(buf, "Para caber em {d} MB, saiu em {d}×{d}, com 1 de cada {d} quadros.", "To fit in {d} MB, it came out at {d}×{d}, keeping 1 of every {d} frames.", .{ mb, f.w, f.h, f.plano.passo }), .ruim = false };
        if (f.plano.reduziu()) return .{ .texto = i18n.fmt(buf, "Para caber em {d} MB, saiu menor: {d}×{d}.", "To fit in {d} MB, it came out smaller: {d}×{d}.", .{ mb, f.w, f.h }), .ruim = false };
    }
    return switch (g.aberto.corte) {
        .nenhum => null,
        .tempo => .{ .texto = i18n.fmt(buf, "Só os primeiros {d} s do GIF entram.", "Only the first {d} s of the GIF go in.", .{lc.duracao_max_ms / 1000}), .ruim = false },
        .quadros => .{ .texto = i18n.fmt(buf, "Só os primeiros {d} quadros do GIF entram.", "Only the first {d} frames of the GIF go in.", .{lc.quadros_max}), .ruim = false },
    };
}

/// "480×322 · 1.2 MB": o tamanho do arquivo pronto, ou a conta enquanto ele é feito.
pub fn resumo(buf: []u8, g: *const Dialogo) []const u8 {
    if (!g.aberto.ok) return "";
    var sb: [32]u8 = undefined;
    if (g.resultado()) |f| return std.fmt.bufPrint(buf, "{d}×{d} · {s}", .{ f.w, f.h, attachments.formatSize(&sb, f.size) }) catch "";
    const s = dimsSaida(g);
    const barra: u32 = if (g.cams[0].camada) |*cm| @intFromFloat(@round(@as(f32, @floatFromInt(cm.barra)) * @as(f32, @floatFromInt(s[0])) / @as(f32, @floatFromInt(cm.w)))) else 0;
    if (lf.ocupada() and std.meta.eql(g.fazendo_p, g.p)) {
        const b = lf.previsto.load(.acquire);
        if (b > 0) return std.fmt.bufPrint(buf, "{d}×{d} · ≈ {s}", .{ s[0], s[1] + barra, attachments.formatSize(&sb, b) }) catch "";
        return std.fmt.bufPrint(buf, "{d}×{d} · …", .{ s[0], s[1] + barra }) catch "";
    }
    return std.fmt.bufPrint(buf, "{d}×{d}", .{ s[0], s[1] + barra }) catch "";
}

fn desfazer(g: *Dialogo) void {
    // O que ainda não virou um passo entra antes, para dar para refazer.
    _ = g.hist.guardar(alloc, &g.p) catch {};
    if (g.hist.desfazer()) |p| {
        g.p = p.*;
        g.trocou();
    }
}

fn refazer(g: *Dialogo) void {
    if (g.hist.mudou(&g.p)) return;
    if (g.hist.refazer()) |p| {
        g.p = p.*;
        g.trocou();
    }
}

fn botaoSeta(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, volta: bool, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    if (hb.hovered and on) d.rect(dl, r, ctx.col(.hover), 7);
    const cor = if (on) ctx.col(if (hb.hovered) .text else .muted) else ctx.col(.faint).alpha(0.5);
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2 + 1;
    const s: f32 = if (volta) 1 else -1;
    // Um arco aberto com a ponta para o lado de onde ele vem.
    if (volta) c.ImDrawList_PathArcTo(dl, d.v(cx + 0.5, cy + 0.5), 5.5, -std.math.pi / 2.0, std.math.pi / 2.0, 12) else c.ImDrawList_PathArcTo(dl, d.v(cx - 0.5, cy + 0.5), 5.5, std.math.pi / 2.0, std.math.pi * 1.5, 12);
    c.ImDrawList_PathStroke(dl, cor.u(), 1.7, 0);
    d.line(dl, cx + 0.5 * s, cy - 5, cx - 6 * s, cy - 5, cor, 1.7);
    d.line(dl, cx + 0.5 * s, cy + 6, cx - 3 * s, cy + 6, cor, 1.7);
    d.line(dl, cx - 6.5 * s, cy - 5, cx - 3 * s, cy - 8.5, cor, 1.7);
    d.line(dl, cx - 6.5 * s, cy - 5, cx - 3 * s, cy - 1.5, cor, 1.7);
    d.tip(ctx, r, if (volta) i18n.tr("Desfazer (Ctrl+Z)", "Undo (Ctrl+Z)") else i18n.tr("Refazer (Ctrl+Shift+Z)", "Redo (Ctrl+Shift+Z)"), hb.hovered);
    return on and hb.clicked;
}

fn redefinir(g: *Dialogo) void {
    const modo = g.p.modo;
    var p: pj.Projeto = .{ .texto = g.p.texto, .texto_baixo = g.p.texto_baixo, .lado_gif = g.p.lado_gif, .lado_img = g.p.lado_img, .qualidade = g.p.qualidade };
    // Os textos ficam; a aparência, os tempos, os cortes e os efeitos voltam ao padrão.
    p.modo = modo;
    p.estilo = lc.Estilo.padrao(modo);
    p.n = g.p.n;
    for (p.soltos[0..p.n], g.p.soltos[0..p.n]) |*s, *a| s.* = .{ .texto = a.texto, .x = a.x, .y = a.y };
    g.p = p;
    g.proporcao = 0;
    g.trocou();
}

pub fn draw(ctx: *d.Ctx) void {
    if (escolhido) |e| {
        escolhido = null;
        defer alloc.free(e);
        abrirDoDisco(ctx, e, .arquivo);
    }
    const g: *Dialogo = if (dlg) |*x| x else return popup.close(ctx);
    if (!ctx.st.settings.gif_caption) return sair(ctx, g);
    if (g.fase == .sem_previas and ctx.st.settings.gif_hosts) {
        media_url.allow_gif_hosts.store(true, .release);
        comecarAbrir(g);
    }
    if (g.fase == .fazendo or g.fase == .baixando) anim.at(ctx.now_ms + 120);
    if (g.aba != 3) g.cortando = false;
    atualizarTextos(ctx, g);
    andar(ctx, g);
    atualizarQuadro(ctx, g);
    cuidar(ctx, g);

    const r = forum.dialogRect(ctx, 1020, 690);
    if (trazer_frente) {
        trazer_frente = false;
        c.ImGui_SetNextWindowFocus();
    }
    const dl = popup.beginWindow("##legenda-gif", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "gif-caption-dialog", .{});
    const fam = ctx.ui;

    // --- Cabeçalho ---
    const topo = moldura.dialogo(ctx, dl, r, .{
        .titulo = if (g.parada()) i18n.tr("Legenda na imagem", "Caption image") else i18n.tr("Legenda no GIF", "Caption GIF"),
        .sub = g.titulo,
        .icone = .imagem,
        .fechar = .{ .id = id_fechar, .marca = "gif-caption-close" },
        .direita = 76,
    });
    if (topo.fechou) return cancelar(ctx);
    const sy = topo.faixa.y + topo.faixa.h / 2 - 15;
    const rx: d.Rect = .{ .x = r.right() - moldura.pad - 30 - 42, .y = sy, .w = 30, .h = 30 };
    const ux: d.Rect = .{ .x = rx.x - 34, .y = sy, .w = 30, .h = 30 };
    qa.mark(ux, "gif-caption-undo", .{});
    qa.mark(rx, "gif-caption-redo", .{});
    const pode_des = g.editavel() and (g.hist.podeDesfazer() or g.hist.mudou(&g.p));
    const pode_ref = g.editavel() and g.hist.podeRefazer() and !g.hist.mudou(&g.p);
    if (botaoSeta(ctx, dl, id_desfazer, ux, true, pode_des)) desfazer(g);
    if (botaoSeta(ctx, dl, id_refazer, rx, false, pode_ref)) refazer(g);

    // --- O corpo: duas colunas, ou uma em cima da outra na janela estreita ---
    const rod_h: f32 = 58;
    const x0 = r.x + moldura.pad;
    const larg = r.w - 2 * moldura.pad;
    const corpo: d.Rect = .{ .x = x0, .y = topo.y, .w = larg, .h = r.bottom() - rod_h - topo.y - 10 };
    const estreita = r.w < 760;
    const lado_w: f32 = if (estreita) larg else @min(350, @max(300, r.w * 0.35));
    const esq: d.Rect = if (estreita)
        .{ .x = x0, .y = corpo.y, .w = larg, .h = @max(corpo.h * 0.6, @min(corpo.h - 150, 320)) }
    else
        .{ .x = x0, .y = corpo.y, .w = larg - lado_w - 20, .h = corpo.h };
    const dir: d.Rect = if (estreita)
        .{ .x = x0, .y = esq.bottom() + 10, .w = larg, .h = corpo.bottom() - esq.bottom() - 10 }
    else
        .{ .x = esq.right() + 20, .y = corpo.y, .w = lado_w, .h = corpo.h };

    var sb: [240]u8 = undefined;
    const av = estado(&sb, g);
    const dica: ?[]const u8 = if (av != null or g.fase != .pronto) null else if (g.cortando)
        i18n.tr("Arraste os cantos ou o meio. Os textos voltam quando o corte termina.", "Drag the corners or the middle. The texts come back when you finish cropping.")
    else if (g.alvo == .solto)
        i18n.tr("Arraste o texto na imagem; o canto muda o tamanho.", "Drag the text on the image; the corner resizes it.")
    else switch (g.p.modo) {
        .balao => i18n.tr("Arraste o balão para mover ou clique na imagem para apontar a cauda.", "Drag the bubble to move it, or click the image to aim the tail."),
        .recorte => i18n.tr("Clique na imagem para apontar a cauda do recorte (o texto é opcional).", "Click the image to aim the cutout's tail (text is optional)."),
        else => null,
    };
    const anima = g.aberto.ok and !g.parada() and g.aberto.previa.len > 1;
    const campo_h: f32 = 48;
    const av_h: f32 = if (g.fase == .sem_previas) 64 else if (av) |e|
        inbox.wrapText(null, fam.get(.regular), 12, 0, 0, esq.w, e.texto, 3, ctx.col(.faint)) + (if (g.fase == .fazendo) @as(f32, 18) else 8)
    else if (dica != null) 22 else 0;
    const baixo = (if (anima) linha_h + 12 else 10) + 26 + 8 + campo_h + av_h;
    const pal: d.Rect = .{ .x = esq.x, .y = esq.y, .w = esq.w, .h = @max(esq.h - baixo, 90) };
    palco(ctx, dl, g, pal);
    var y = pal.bottom() + 10;
    if (anima) {
        linhaDoTempo(ctx, dl, g, esq.x, y, esq.w);
        y += linha_h + 2;
    }
    pilulas(ctx, dl, g, esq.x, y, esq.w);
    y += 34;

    // O campo do texto em edição (no meme, o de cima e o de baixo).
    const cr: d.Rect = .{ .x = esq.x, .y = y, .w = esq.w, .h = campo_h };
    if (popup.appearing or focar) c.ImGui_SetKeyboardFocusHere();
    focar = false;
    if (g.alvo == .principal and g.p.modo == .impact) {
        const hw = (cr.w - 8) / 2;
        const c1: d.Rect = .{ .x = cr.x, .y = cr.y, .w = hw, .h = cr.h };
        const c2: d.Rect = .{ .x = cr.x + hw + 8, .y = cr.y, .w = hw, .h = cr.h };
        qa.mark(c1, "gif-caption-text", .{});
        qa.mark(c2, "gif-caption-text-bottom", .{});
        campo(ctx, dl, g, c1, 0, i18n.tr("Texto de cima", "Top text"), &g.p.texto);
        campo(ctx, dl, g, c2, 1, i18n.tr("Texto de baixo", "Bottom text"), &g.p.texto_baixo);
    } else {
        qa.mark(cr, "gif-caption-text", .{});
        const buf = switch (g.alvo) {
            .principal => &g.p.texto,
            .solto => |i| &g.p.soltos[i].texto,
        };
        campo(ctx, dl, g, cr, 0, if (g.alvo == .principal and g.p.modo == .recorte) i18n.tr("Texto opcional no recorte", "Optional text in cutout") else i18n.tr("Escreva a legenda", "Write the caption"), buf);
    }
    y = cr.bottom() + 6;

    if (g.fase == .sem_previas) {
        const br: d.Rect = .{ .x = esq.x, .y = y, .w = esq.w, .h = 56 };
        d.rect(dl, br, ctx.col(.elevated), 6);
        const label = i18n.tr("Ligar prévias", "Turn on previews");
        const bw = moldura.larguraBotao(ctx, label);
        const bb: d.Rect = .{ .x = br.right() - bw - 10, .y = br.y + 13, .w = bw, .h = 30 };
        qa.mark(bb, "gif-caption-previews-on", .{});
        _ = inbox.wrapText(dl, fam.get(.regular), 12, br.x + 10, br.y + 8, bb.x - br.x - 20, i18n.tr("Para legendar, o app baixa o GIF do site dos GIFs (KLIPY ou Tenor), que vê o seu IP.", "To caption it, the app downloads the GIF from the GIF site (KLIPY or Tenor), which sees your IP."), 3, ctx.col(.text));
        if (moldura.botao(ctx, dl, id_previas, bb, label, .primario, true)) {
            ctx.st.settings.gif_hosts = true;
            ctx.act(.save_settings);
        }
    } else if (av) |e| {
        if (g.fase == .fazendo) {
            const bar: d.Rect = .{ .x = esq.x, .y = y + 2, .w = esq.w, .h = 4 };
            d.rect(dl, bar, ctx.col(.rail), 2);
            const frac = @as(f32, @floatFromInt(lf.progresso.load(.acquire))) / 1000;
            d.rect(dl, .{ .x = bar.x, .y = bar.y, .w = @max(4, bar.w * frac), .h = bar.h }, ctx.col(.accent), 2);
            qa.mark(bar, "gif-caption-progress", .{});
            y += 10;
        }
        _ = inbox.wrapText(dl, fam.get(.regular), 12, esq.x, y, esq.w, e.texto, 3, if (e.ruim) ctx.col(.danger) else ctx.col(.muted));
        qa.mark(.{ .x = esq.x, .y = y, .w = esq.w, .h = 16 }, "gif-caption-status:{s}", .{@tagName(g.fase)});
    } else if (dica) |t| _ = d.textClipped(dl, fam.get(.regular), 12, esq.x, y, ctx.col(.muted), t, esq.w);

    if (!estreita) d.line(dl, dir.x - 10, topo.y - 12, dir.x - 10, r.bottom() - rod_h, ctx.col(.border), 1);
    painel.draw(ctx, dl, g, dir);

    // --- Rodapé ---
    var rod = moldura.rodape(ctx, dl, r, rod_h);
    const tem_canal = ctx.st.activeChannel() != null;
    const pode = podeFazer(g);
    const fazendo = g.fase == .fazendo;
    const bandeja = g.origem == .bandeja;
    if (rod.botao(id_enviar, "gif-caption-send", if (bandeja) i18n.tr("Usar na mensagem", "Use in message") else i18n.tr("Enviar", "Send"), .primario, pode and (bandeja or tem_canal))) pedir(ctx, g, .enviar);
    if (rod.botao(id_cancelar, "gif-caption-cancel", if (fazendo) i18n.tr("Parar", "Stop") else i18n.tr("Cancelar", "Cancel"), .secundario, true)) return cancelar(ctx);
    if (!estreita) {
        if (rod.botao(id_salvar, "gif-caption-save", i18n.tr("Salvar…", "Save…"), .secundario, pode)) pedir(ctx, g, .salvar);
        if (rod.botao(id_copiar, "gif-caption-copy", i18n.tr("Copiar", "Copy"), .secundario, pode)) pedir(ctx, g, .copiar);
    }
    const so = rod.sobra();
    var bx = so.x;
    const rl = i18n.tr("Abrir arquivo…", "Open file…");
    const rw = moldura.larguraBotao(ctx, rl);
    if (so.w >= rw) {
        const br: d.Rect = .{ .x = bx, .y = so.y + (so.h - 32) / 2, .w = rw, .h = 32 };
        qa.mark(br, "gif-caption-open", .{});
        if (moldura.botao(ctx, dl, id_arquivo, br, rl, .secundario, !fazendo)) pedirArquivo(ctx);
        bx = br.right() + 8;
    }
    const zl = i18n.tr("Redefinir", "Reset");
    const zw = moldura.larguraBotao(ctx, zl);
    if (so.right() - bx >= zw) {
        const br: d.Rect = .{ .x = bx, .y = so.y + (so.h - 32) / 2, .w = zw, .h = 32 };
        qa.mark(br, "gif-caption-reset", .{});
        if (moldura.botao(ctx, dl, id_reset, br, zl, .secundario, !fazendo)) redefinir(g);
        d.tip(ctx, br, i18n.tr("Tudo ao padrão, menos o que você escreveu", "Everything back to default, except what you wrote"), ctx.hovering(br));
        bx = br.right() + 14;
    }
    var rb: [96]u8 = undefined;
    const rs = resumo(&rb, g);
    const rsw = d.width(fam.get(.medium), 12.5, rs);
    if (so.right() - bx >= rsw) {
        const sr: d.Rect = .{ .x = bx, .y = so.y, .w = rsw, .h = so.h };
        d.text(dl, fam.get(.medium), 12.5, bx, d.centerY(sr, 12.5), ctx.col(.muted), rs);
        qa.mark(sr, "gif-caption-size", .{});
    }

    teclas(ctx, g, pode and (bandeja or tem_canal));
    entregar(ctx, g);
}

fn teclas(ctx: *d.Ctx, g: *Dialogo, pode_enviar: bool) void {
    if (dropdown.anyOpen() or !g.editavel()) return;
    const io = ctx.io;
    const ctrl = io.*.KeyCtrl or io.*.KeySuper;
    if (ctrl and (c.ImGui_IsKeyPressed(c.ImGuiKey_Enter) or c.ImGui_IsKeyPressed(c.ImGuiKey_KeypadEnter))) {
        if (pode_enviar) pedir(ctx, g, .enviar);
        return;
    }
    // Escrevendo, o Ctrl+Z é do campo.
    if (io.*.WantTextInput) return;
    if (ctrl and c.ImGui_IsKeyPressed(c.ImGuiKey_Z)) {
        if (io.*.KeyShift) refazer(g) else desfazer(g);
    } else if (ctrl and c.ImGui_IsKeyPressed(c.ImGuiKey_Y)) {
        refazer(g);
    } else if (c.ImGui_IsKeyPressed(c.ImGuiKey_Delete)) {
        if (g.alvo == .solto and !g.cortando) tirarTexto(g, vaga(g.alvo));
    } else if (c.ImGui_IsKeyPressed(c.ImGuiKey_Space) and !ctrl) g.tocando = !g.tocando;
}
