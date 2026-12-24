//! "Buscar na internet", no painel da mesa de som (ui/mesa_som.zig): os botões de som do
//! MyInstants e do SoundButtonsWorld (core/sons_busca.zig lê, net/sons_busca_net.zig pede).
//! O site, a região do MyInstants (Brasil com o app em português, senão Estados Unidos; dá
//! para trocar), as categorias, a busca (espera a pessoa parar de digitar) e "Carregar
//! mais". A bolinha colorida de cada som toca a prévia só para você (nunca no microfone,
//! uma por vez, e para ao fechar); o "+" baixa o som para a pasta da mesa com o nome do
//! site e ele entra na grade na hora, com os limites de sempre (10 MB e 60 s), guardando o
//! endereço de onde veio: o ✓ de "já está na mesa" compara por ele, não pelo nome.
//!
//! Nada vai para a rede antes de a aba abrir, e fechar cancela o que está no ar. As últimas
//! páginas ficam num cache na memória, e o último som ouvido também (pôr na mesa o que
//! acabou de ouvir não baixa de novo). No modo economia, a lista só carrega quando a pessoa
//! pede. Ids de `d.hit`: 0xE6000 em diante (grep 0xE6).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const mesa_ui = @import("mesa_som.zig");
const core = @import("../core/sons_busca.zig");
const mesa = @import("../core/mesa_som.zig");
const rede = @import("../net/sons_busca_net.zig");
const mesa_audio = @import("../net/mesa_audio.zig");
const voz_audio = @import("../net/voz_audio.zig");
const fsutil = @import("../platform/fsutil.zig");

const ca = std.heap.c_allocator;
const id_base: usize = 0xE6000;
/// Teto da lista (umas 12 páginas): passou, "Carregar mais" some.
const max_itens = 480;
const max_adds = 3;

const Estado = enum { parado, carregando, pronto, falhou };

var consulta: core.Pedido = .{};
var iniciada = false;
var lista: std.ArrayList(core.Item) = .empty;
var mais = false;
var estado: Estado = .parado;
var falha: rede.Falha = .rede;
var cache: core.Cache = .{};
/// A categoria escolhida (índice na lista do site); null: os do momento.
var categoria: ?usize = null;

var busca_buf: [core.texto_max + 1]u8 = @splat(0);
var buscado: [core.texto_max + 1]u8 = @splat(0);
var busca_due: i64 = 0;

var sbw_cats: std.ArrayList([]u8) = .empty;
var sbw_cats_pedidas = false;

/// A prévia: qual som, se está baixando e o último que não tocou (core/sons_busca.zig).
var previa: core.Previa = .{};
/// O último som baixado (prévia), para pôr na mesa sem baixar de novo.
var ultimo_url: [core.url_max]u8 = undefined;
var ultimo_len: usize = 0;
var ultimo_som: []u8 = &.{};
/// Quando != 0, o download de prévia com este `gen` vai direto para a call em vez de só prévia local.
var tocar_call_gen: u32 = 0;

var adds: [max_adds][core.url_max]u8 = undefined;
var adds_len: [max_adds]usize = @splat(0);

comptime {
    // O endereço de um som da busca cabe inteiro no som da mesa (o ✓ compara por ele).
    std.debug.assert(core.url_max <= mesa.src_max);
    std.debug.assert(max_adds <= rede.max_vagas);
}

var visto: c_int = -10;
var visto_pip = false;
var aberta = false;
var rolagem: f32 = 0;
var dd_regiao: u8 = 0;
var dd_categoria: u8 = 0;
var pais_buf: [8]u8 = undefined;
var pais_len: ?usize = null;

const Nome = struct { pt: []const u8, en: []const u8 };

/// Na ordem de core/sons_busca.zig `regioes`.
const nomes_regiao = [_]Nome{
    .{ .pt = "Estados Unidos", .en = "United States" }, .{ .pt = "Brasil", .en = "Brazil" },
    .{ .pt = "Portugal", .en = "Portugal" },             .{ .pt = "México", .en = "Mexico" },
    .{ .pt = "Argentina", .en = "Argentina" },           .{ .pt = "Espanha", .en = "Spain" },
    .{ .pt = "Reino Unido", .en = "United Kingdom" },    .{ .pt = "França", .en = "France" },
    .{ .pt = "Alemanha", .en = "Germany" },              .{ .pt = "Itália", .en = "Italy" },
    .{ .pt = "Japão", .en = "Japan" },                   .{ .pt = "Índia", .en = "India" },
};

/// Na ordem de core/sons_busca.zig `categorias_mi`.
const nomes_categoria = [_]Nome{
    .{ .pt = "Memes", .en = "Memes" },                       .{ .pt = "Reações", .en = "Reactions" },
    .{ .pt = "Jogos", .en = "Games" },                       .{ .pt = "Filmes", .en = "Movies" },
    .{ .pt = "Música", .en = "Music" },                      .{ .pt = "Tendências do TikTok", .en = "TikTok trends" },
    .{ .pt = "Virais", .en = "Viral" },                      .{ .pt = "Efeitos sonoros", .en = "Sound effects" },
    .{ .pt = "Anime e mangá", .en = "Anime & manga" },       .{ .pt = "Televisão", .en = "Television" },
    .{ .pt = "Pegadinhas", .en = "Pranks" },                 .{ .pt = "Esportes", .en = "Sports" },
    .{ .pt = "Política", .en = "Politics" },                 .{ .pt = "Áudios de WhatsApp", .en = "WhatsApp audios" },
};

comptime {
    std.debug.assert(nomes_regiao.len == core.regioes.len);
    std.debug.assert(nomes_categoria.len == core.categorias_mi.len);
}

// --- O que pedir ---------------------------------------------------------------------------

/// Na demonstração e no QA, as respostas guardadas: nada vai para os sites.
fn falso(ctx: *const d.Ctx) bool {
    return ctx.store.demo or qa.on();
}

fn fonte(ctx: *const d.Ctx) core.Fonte {
    return if (ctx.st.settings.soundboard_find_source == 1) .soundbuttonsworld else .myinstants;
}

fn paisSistema() []const u8 {
    if (pais_len) |n| return pais_buf[0..n];
    pais_len = 0;
    var count: c_int = 0;
    const list = c.SDL_GetPreferredLocales(&count) orelse return "";
    defer c.SDL_free(@ptrCast(list));
    if (count > 0) if (list[0]) |loc| if (loc.*.country) |cc| {
        const s = std.mem.span(cc);
        const n = @min(s.len, pais_buf.len);
        @memcpy(pais_buf[0..n], s[0..n]);
        pais_len = n;
    };
    return pais_buf[0..pais_len.?];
}

fn regiao(ctx: *const d.Ctx) usize {
    const v = ctx.st.settings.soundboard_find_region;
    if (v >= 1 and v <= core.regioes.len) return v - 1;
    return core.regiaoPadrao(i18n.current(), paisSistema());
}

fn limparLista() void {
    for (lista.items) |*it| it.deinit(ca);
    lista.clearRetainingCapacity();
    mais = false;
    rolagem = 0;
}

fn consultar(ctx: *d.Ctx, tipo: core.Tipo, texto: []const u8) void {
    limparLista();
    consulta = .{ .fonte = fonte(ctx), .tipo = tipo };
    consulta.setTexto(texto);
    consulta.regiao = core.regioes[regiao(ctx)].*;
    consulta.idioma = core.idiomaSite(i18n.current()).*;
    iniciada = true;
    carregar(ctx);
}

/// A consulta que a busca e a categoria de agora pedem.
fn recarregar(ctx: *d.Ctx) void {
    const q = std.mem.trim(u8, std.mem.sliceTo(&busca_buf, 0), " ");
    if (q.len > 0) return consultar(ctx, .busca, q);
    if (categoria) |ci| if (slugCategoria(ctx, ci)) |slug| return consultar(ctx, .categoria, slug);
    consultar(ctx, .alta, "");
}

/// A página `consulta.pagina`: do cache, ou pedida.
fn carregar(ctx: *d.Ctx) void {
    var ub: [core.url_max]u8 = undefined;
    const u = consulta.url(&ub) orelse {
        estado = .falhou;
        falha = .site;
        return;
    };
    if (cache.get(u)) |pg| {
        aplicar(pg);
        estado = .pronto;
        return;
    }
    const gen = rede.gen_lista.fetchAdd(1, .acq_rel) + 1;
    if (!rede.pedir(.{ .tarefa = .lista, .gen = gen, .falso = falso(ctx), .busca = consulta })) {
        estado = .falhou;
        falha = .rede;
        return;
    }
    estado = .carregando;
}

fn aplicar(pg: *const core.Pagina) void {
    for (pg.itens.items) |*it| {
        if (lista.items.len >= max_itens) break;
        const copia = it.clone(ca) catch break;
        lista.append(ca, copia) catch {
            copia.deinit(ca);
            break;
        };
    }
    mais = pg.mais and lista.items.len < max_itens;
}

fn slugCategoria(ctx: *const d.Ctx, ci: usize) ?[]const u8 {
    return switch (fonte(ctx)) {
        .myinstants => if (ci < core.categorias_mi.len) core.categorias_mi[ci] else null,
        .soundbuttonsworld => if (ci < sbw_cats.items.len) sbw_cats.items[ci] else null,
    };
}

fn nomeCategoria(ctx: *const d.Ctx, ci: ?usize) []const u8 {
    const i = ci orelse return i18n.tr("Do momento", "Trending");
    return switch (fonte(ctx)) {
        .myinstants => if (i < nomes_categoria.len) i18n.tr(nomes_categoria[i].pt, nomes_categoria[i].en) else "?",
        .soundbuttonsworld => if (i < sbw_cats.items.len) core.nomeCategoriaSbw(sbw_cats.items[i]) else "?",
    };
}

fn nCategorias(ctx: *const d.Ctx) usize {
    return switch (fonte(ctx)) {
        .myinstants => core.categorias_mi.len,
        .soundbuttonsworld => sbw_cats.items.len,
    };
}

fn trocarFonte(ctx: *d.Ctx, i: u8) void {
    ctx.st.settings.soundboard_find_source = i;
    ctx.act(.save_settings);
    categoria = null;
    pararPrevia();
    recarregar(ctx);
}

fn pedirCategorias(ctx: *d.Ctx) void {
    sbw_cats_pedidas = true;
    if (!rede.pedir(.{ .tarefa = .categorias, .falso = falso(ctx) })) sbw_cats_pedidas = false;
}

// --- Abrir, fechar e o que volta da rede ---------------------------------------------------

/// A cada quadro (ui/root.zig): o que voltou da rede, o aviso da prévia que não tocou e,
/// se a aba sumiu (fechou o painel, trocou de aba), cancela o que estava no ar.
pub fn cuidar(ctx: *d.Ctx) void {
    if (rede.pronto()) {
        var buf: [rede.max_prontos]rede.Resultado = undefined;
        const n = rede.colher(&buf);
        for (buf[0..n]) |*r| {
            tratar(ctx, r);
            r.deinit();
        }
    }
    const pf = mesa_audio.previa_falhou.swap(0, .acq_rel);
    if (pf != 0) {
        // O vermelho fica na bolinha do som; o aviso diz o porquê.
        previa.falhar(motivo_audio | pf);
        if (pf == mesa_audio.falha_saida)
            ctx.st.showToast(ctx.now_ms, true, "não há saída de som para tocar a prévia", "there's no sound output to play the preview", .{})
        else
            ctx.st.showToast(ctx.now_ms, true, "não deu para tocar a prévia deste som", "couldn't play this sound's preview", .{});
    }
    if (aberta and ctx.pip == visto_pip and visto < c.ImGui_GetFrameCount() - 1) fechar();
}

fn abrir(ctx: *d.Ctx) void {
    aberta = true;
    if (!iniciada) {
        // Modo economia: espera a pessoa pedir.
        if (!ctx.st.settings.data_saver) recarregar(ctx);
    } else if (lista.items.len == 0 and estado != .carregando and estado != .pronto) carregar(ctx);
}

fn fechar() void {
    aberta = false;
    _ = rede.gen_lista.fetchAdd(1, .acq_rel);
    pararPrevia();
    busca_due = 0;
    if (estado == .carregando) {
        estado = .parado;
        if (consulta.pagina > 1) consulta.pagina -= 1;
    }
}

fn tratar(ctx: *d.Ctx, r: *rede.Resultado) void {
    switch (r.pedido.tarefa) {
        .lista => {
            if (r.pedido.gen != rede.gen_lista.load(.acquire)) return;
            if (!r.pedido.busca.mesmaConsulta(&consulta) or r.pedido.busca.pagina != consulta.pagina) return;
            if (r.falha) |f| {
                estado = .falhou;
                falha = f;
                return;
            }
            var ub: [core.url_max]u8 = undefined;
            if (consulta.url(&ub)) |u| cache.put(ca, u, &r.pagina) catch {};
            aplicar(&r.pagina);
            estado = .pronto;
        },
        .categorias => {
            if (r.falha != null) {
                sbw_cats_pedidas = false;
                return;
            }
            for (sbw_cats.items) |s| ca.free(s);
            sbw_cats.deinit(ca);
            sbw_cats = r.categorias;
            r.categorias = .empty;
        },
        .previa => {
            if (r.pedido.gen != rede.gen_previa.load(.acquire)) return;
            const para_call = tocar_call_gen != 0 and r.pedido.gen == tocar_call_gen;
            if (para_call) tocar_call_gen = 0;
            if (r.falha) |f| {
                if (previa.naoChegou(r.pedido.gen, @intFromEnum(f))) avisoSom(ctx, f);
                return;
            }
            if (!previa.chegou(r.pedido.gen)) return;
            guardarUltimo(r.pedido.url(), r.som);
            r.som = &.{};
            if (para_call) {
                previa.parar();
                // Chegou depois de a pessoa sair da call: não toca (nem só para ela).
                if (ctx.st.voice == null) return ctx.st.showToast(ctx.now_ms, true, "o som chegou depois que você saiu da call: não tocou", "the sound arrived after you left the call: it didn't play", .{});
                tocarNaCallBytes(ctx, ultimo_som);
            } else tocar(ultimo_som);
        },
        .adicionar => {
            soltarAdd(r.pedido.url());
            if (r.falha) |f| return avisoSom(ctx, f);
            salvar(ctx, r.pedido.nome(), r.pedido.url(), r.som);
        },
    }
}

fn avisoSom(ctx: *d.Ctx, f: rede.Falha) void {
    const st = ctx.st;
    const now = ctx.now_ms;
    switch (f) {
        .rede => st.showToast(now, true, "não deu para baixar o som: sem conexão com o site", "couldn't download the sound: no connection to the site", .{}),
        .site, .mudou, .proibido => st.showToast(now, true, "o site não entregou o som; tente de novo daqui a pouco", "the site didn't send the sound; try again in a bit", .{}),
        .grande => st.showToast(now, true, "esse som passa de 10 MB: não cabe na mesa", "this sound is over 10 MB: it doesn't fit the soundboard", .{}),
        .longo => st.showToast(now, true, "esse som passa de 60 s: não cabe na mesa", "this sound is longer than 60 s: it doesn't fit the soundboard", .{}),
        .formato => st.showToast(now, true, "esse arquivo não é um som que a mesa toca", "that file isn't a sound the soundboard can play", .{}),
        .estragado, .vazio => st.showToast(now, true, "o arquivo do som está estragado ou não tem som", "the sound file is damaged or empty", .{}),
        .memoria => st.showToast(now, true, "sem memória para baixar o som", "out of memory downloading the sound", .{}),
    }
}

// --- Prévia e pôr na mesa -----------------------------------------------------------------

/// O motivo de uma prévia que a thread dos sons não tocou (os da rede são `rede.Falha`).
const motivo_audio: u8 = 0x80;

fn estadoPrevia(it: *const core.Item) core.Previa.Estado {
    const a: core.Previa.Audio = switch (mesa_audio.previa_estado.load(.acquire)) {
        0 => .parada,
        1 => .esperando,
        else => .tocando,
    };
    return previa.estado(it.audio, a);
}

/// Por que a prévia não tocou, para a dica da bolinha vermelha.
fn motivoTexto(m: u8) []const u8 {
    if (m & motivo_audio != 0) return switch (m & 0x7f) {
        mesa_audio.falha_saida => i18n.tr("sem saída de som", "no sound output"),
        1 => i18n.tr("passa de 10 MB", "over 10 MB"),
        2 => i18n.tr("passa de 60 s", "longer than 60 s"),
        3 => i18n.tr("formato que a mesa não toca", "a format the soundboard can't play"),
        7 => i18n.tr("sem memória", "out of memory"),
        else => i18n.tr("arquivo estragado ou sem som", "damaged or empty file"),
    };
    const f: rede.Falha = std.enums.fromInt(rede.Falha, m) orelse .rede;
    return switch (f) {
        .rede => i18n.tr("sem conexão com o site", "no connection to the site"),
        .site, .mudou, .proibido => i18n.tr("o site não entregou o som", "the site didn't send the sound"),
        .grande => i18n.tr("passa de 10 MB", "over 10 MB"),
        .longo => i18n.tr("passa de 60 s", "longer than 60 s"),
        .formato => i18n.tr("formato que a mesa não toca", "a format the soundboard can't play"),
        .estragado, .vazio => i18n.tr("arquivo estragado ou sem som", "damaged or empty file"),
        .memoria => i18n.tr("sem memória", "out of memory"),
    };
}

fn ehUltimo(url: []const u8) bool {
    return ultimo_len > 0 and std.mem.eql(u8, ultimo_url[0..ultimo_len], url);
}

fn guardarUltimo(url: []const u8, som: []u8) void {
    if (ultimo_som.len > 0) ca.free(ultimo_som);
    ultimo_som = &.{};
    ultimo_len = 0;
    if (url.len > ultimo_url.len) return ca.free(som);
    @memcpy(ultimo_url[0..url.len], url);
    ultimo_len = url.len;
    ultimo_som = som;
}

/// Uma cópia vai para a thread dos sons, que toca só para você.
fn tocar(bytes: []const u8) void {
    if (bytes.len == 0) return;
    const copia = ca.dupe(u8, bytes) catch return;
    mesa_audio.previa(copia);
    voz_audio.wakeBoard();
}

/// Toca o som direto para dentro do microfone na call sem precisar salvar na lista. Só na
/// call: o que chega à thread que decodifica depois de a pessoa sair dela não toca.
fn tocarNaCallBytes(ctx: *d.Ctx, bytes: []const u8) void {
    if (bytes.len == 0) return;
    if (ctx.st.voice == null) return ctx.st.showToast(ctx.now_ms, true, "você não está numa call", "you're not in a call", .{});
    const f = ctx.store.voiceFlags(ctx.store.me);
    if (mesa_ui.blocked(ctx.st, f.deaf or f.serverMuted())) {
        return ctx.st.showToast(ctx.now_ms, true, "você está mudo: o som não sairia", "you're muted: the sound wouldn't go out", .{});
    }
    const copia = ca.dupe(u8, bytes) catch return;
    mesa_audio.liberarLugar(mesa_audio.busca_call_slot);
    if (!mesa_audio.request(.{
        .bytes = copia,
        .gain = 1,
        .call_only = true,
        .slot = mesa_audio.busca_call_slot,
        .overlap = ctx.st.settings.soundboard_overlap,
        .fila = ctx.st.settings.soundboard_queue,
    })) {
        ca.free(copia);
        return ctx.st.showToast(ctx.now_ms, true, "sons demais na fila", "too many sounds queued", .{});
    }
    voz_audio.wakeBoard();
}

fn tocarNaCall(ctx: *d.Ctx, it: *const core.Item) void {
    // O nome para o aviso, se não tocar (o som não está na lista).
    mesa_ui.lembrarNomeBusca(it.nome);
    if (ehUltimo(it.audio)) {
        tocarNaCallBytes(ctx, ultimo_som);
        return;
    }
    pararPrevia();
    const gen = rede.gen_previa.fetchAdd(1, .acq_rel) + 1;
    var p: rede.Pedido = .{ .tarefa = .previa, .gen = gen, .falso = falso(ctx) };
    if (!p.setUrl(it.audio) or !previa.pedir(it.audio, gen)) return;
    tocar_call_gen = gen;
    if (!rede.pedir(p)) {
        tocar_call_gen = 0;
        previa.falhar(@intFromEnum(rede.Falha.rede));
        return ctx.st.showToast(ctx.now_ms, true, "não deu para baixar o som", "couldn't download the sound", .{});
    }
}

fn tocarPrevia(ctx: *d.Ctx, it: *const core.Item) void {
    // O mesmo som de novo (carregando ou tocando): para. Vermelho: tenta de novo.
    switch (estadoPrevia(it)) {
        .carregando, .tocando => return pararPrevia(),
        .nada, .falhou => {},
    }
    pararPrevia();
    if (ehUltimo(it.audio)) {
        if (previa.jaBaixado(it.audio)) tocar(ultimo_som);
        return;
    }
    const gen = rede.gen_previa.fetchAdd(1, .acq_rel) + 1;
    var p: rede.Pedido = .{ .tarefa = .previa, .gen = gen, .falso = falso(ctx) };
    if (!p.setUrl(it.audio) or !previa.pedir(it.audio, gen)) return;
    if (!rede.pedir(p)) {
        previa.falhar(@intFromEnum(rede.Falha.rede));
        return ctx.st.showToast(ctx.now_ms, true, "não deu para começar a prévia", "couldn't start the preview", .{});
    }
}

fn pararPrevia() void {
    tocar_call_gen = 0;
    if (!previa.ativa() and mesa_audio.previa_estado.load(.acquire) == 0) return;
    mesa_audio.pararPrevia();
    _ = rede.gen_previa.fetchAdd(1, .acq_rel);
    previa.parar();
}

fn adicionando(url: []const u8) bool {
    for (&adds, adds_len) |*u, n| if (n > 0 and std.mem.eql(u8, u[0..n], url)) return true;
    return false;
}

/// Quanto do download de `url` já chegou (0 a 1).
fn andamentoAdd(url: []const u8) f32 {
    for (&adds, adds_len, 0..) |*u, n, i| if (n > 0 and std.mem.eql(u8, u[0..n], url))
        return @as(f32, @floatFromInt(rede.andamento[i].load(.monotonic))) / 1000;
    return 0;
}

fn soltarAdd(url: []const u8) void {
    for (&adds, &adds_len) |*u, *n| if (n.* > 0 and std.mem.eql(u8, u[0..n.*], url)) {
        n.* = 0;
    };
}

fn adicionar(ctx: *d.Ctx, it: *const core.Item) void {
    if (mesa_ui.hasSoundFrom(it.audio) or adicionando(it.audio)) return;
    if (mesa_ui.cfg.n == mesa.max_sounds) return ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
    if (ehUltimo(it.audio)) return salvar(ctx, it.nome, it.audio, ultimo_som);
    const slot = for (adds_len, 0..) |n, i| {
        if (n == 0) break i;
    } else return ctx.st.showToast(ctx.now_ms, true, "espere os sons que estão baixando", "wait for the sounds that are downloading", .{});
    var p: rede.Pedido = .{ .tarefa = .adicionar, .falso = falso(ctx), .vaga = @intCast(slot) };
    rede.andamento[slot].store(0, .monotonic);
    if (!p.setUrl(it.audio)) return;
    p.setNome(it.nome);
    if (!rede.pedir(p)) return ctx.st.showToast(ctx.now_ms, true, "não deu para começar o download", "couldn't start the download", .{});
    @memcpy(adds[slot][0..it.audio.len], it.audio);
    adds_len[slot] = it.audio.len;
}

/// Grava na pasta da mesa como o "Adicionar som…" (pelo SDL: nome com acento funciona
/// também no Windows).
const Disco = struct {
    pub fn gravar(_: *Disco, arquivo: []const u8, bytes: []const u8) bool {
        var pb: [600]u8 = undefined;
        const dst = mesa_audio.soundPath(&pb, arquivo) orelse return false;
        if (std.mem.lastIndexOfScalar(u8, dst, '/')) |slash| _ = fsutil.ensureDir(dst[0..slash]);
        if (!c.SDL_SaveFile(dst.ptr, bytes.ptr, bytes.len)) {
            _ = c.SDL_RemovePath(dst.ptr);
            return false;
        }
        return true;
    }
};

/// O som (já conferido na thread da rede) entra na mesa; a lista vai para o settings.kdl no
/// próximo quadro (ui/mesa_som.zig `keys`).
fn salvar(ctx: *d.Ctx, nome: []const u8, url: []const u8, bytes: []const u8) void {
    var disco: Disco = .{};
    const i = core.adicionarConferido(&mesa_ui.cfg, nome, bytes, &disco) catch |e| return switch (e) {
        error.Cheia => ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds}),
        error.Gravar => ctx.st.showToast(ctx.now_ms, true, "não consegui copiar o arquivo para a pasta do larperCord", "couldn't copy the file into larperCord's folder", .{}),
        else => ctx.st.showToast(ctx.now_ms, true, "esse arquivo não é um som que a mesa toca", "that file isn't a sound the soundboard can play", .{}),
    };
    // A duração, para o cartão (já conferido: só lê o cabeçalho), e de onde veio (o ✓).
    mesa_ui.cfg.sounds[i].ms = mesa.check(ca, bytes, mesa.max_ms) catch 0;
    mesa_ui.cfg.sounds[i].setSrc(url);
    ctx.st.showToast(ctx.now_ms, false, "som novo na mesa: {s}", "new sound on the soundboard: {s}", .{nome});
}

// --- Desenho --------------------------------------------------------------------------------

fn caixa(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, key: usize, mark: []const u8) bool {
    const open = dropdown.isOpen(key);
    const hb = d.hit(ctx, id, r);
    qa.mark(r, "{s}", .{mark});
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), 7);
    d.border(dl, r, if (open) ctx.col(.accent) else ctx.col(.border), 7, 1);
    _ = d.textClipped(dl, ctx.ui.get(.medium), 12, r.x + 9, d.centerY(r, 12), ctx.col(.text), label, r.w - 30);
    icons.chevron(dl, r.right() - 13, r.y + r.h / 2, ctx.col(.muted).u(), if (open) 1 else 0);
    return hb.clicked;
}

/// O conteúdo da aba no painel, em `r`.
pub fn painel(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    visto = c.ImGui_GetFrameCount();
    visto_pip = ctx.pip;
    if (!aberta) abrir(ctx);
    const src = fonte(ctx);
    if (src == .soundbuttonsworld and !sbw_cats_pedidas and iniciada) pedirCategorias(ctx);
    var y = r.y;

    // O site e, no MyInstants, a região.
    var x = r.x;
    const fontes = [_][]const u8{ "MyInstants", "SoundButtonsWorld" };
    for (fontes, 0..) |nome, i| {
        const w = d.width(ctx.ui.get(.medium), 12, nome) + 22;
        const pr: d.Rect = .{ .x = x, .y = y, .w = w, .h = 26 };
        x += w + 6;
        const hb = d.hit(ctx, id_base + 1 + i, pr);
        qa.mark(pr, "sons-busca-fonte:{d}", .{i});
        const on = @intFromEnum(src) == i;
        d.rect(dl, pr, if (on) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 13);
        d.border(dl, pr, if (on) ctx.col(.accent) else ctx.col(.border), 13, 1);
        d.text(dl, ctx.ui.get(.medium), 12, pr.x + 11, d.centerY(pr, 12), if (on) ctx.col(.text) else ctx.col(.muted), nome);
        if (hb.clicked and !on) trocarFonte(ctx, @intCast(i));
    }
    if (src == .myinstants and r.right() - x > 60) {
        const reg = regiao(ctx);
        const rr: d.Rect = .{ .x = x + 4, .y = y, .w = @min(r.right() - x - 4, 220), .h = 26 };
        const key = @intFromPtr(&dd_regiao);
        if (caixa(ctx, dl, id_base + 4, rr, i18n.tr(nomes_regiao[reg].pt, nomes_regiao[reg].en), key, "sons-busca-regiao")) dropdown.toggle(key);
        if (dropdown.begin(ctx, key, rr, @max(rr.w, 170), @as(f32, @floatFromInt(core.regioes.len)) * 28)) |dd_c| {
            var dd = dd_c;
            defer dd.end();
            for (0..core.regioes.len) |i| {
                const row = dd.row(28, i == reg);
                _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.text), i18n.tr(nomes_regiao[i].pt, nomes_regiao[i].en), row.rect.w - 20);
                if (row.hit.clicked) {
                    ctx.st.settings.soundboard_find_region = @intCast(i + 1);
                    ctx.act(.save_settings);
                    dropdown.close();
                    recarregar(ctx);
                }
            }
        }
    }
    y += 34;

    // A busca: espera a pessoa parar de digitar (ou o Enter).
    const sr: d.Rect = .{ .x = r.x, .y = y, .w = r.w, .h = 32 };
    qa.mark(sr, "sons-busca-campo", .{});
    const hint = if (src == .myinstants) i18n.trZ("Buscar no MyInstants", "Search MyInstants") else i18n.trZ("Buscar no SoundButtonsWorld", "Search SoundButtonsWorld");
    const enter = forum.textInput(ctx, dl, sr, "##sons-busca-q", hint.ptr, &busca_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    if (!std.mem.eql(u8, std.mem.sliceTo(&busca_buf, 0), std.mem.sliceTo(&buscado, 0))) {
        buscado = busca_buf;
        busca_due = ctx.now_ms + 450;
    }
    if (busca_due != 0 and (enter or ctx.now_ms >= busca_due)) {
        busca_due = 0;
        if (std.mem.trim(u8, std.mem.sliceTo(&busca_buf, 0), " ").len > 0) categoria = null;
        recarregar(ctx);
    }
    if (busca_due != 0) anim.at(busca_due);
    y += 40;

    // A categoria e quantos sons há.
    const cr: d.Rect = .{ .x = r.x, .y = y, .w = @min(200, r.w * 0.55), .h = 26 };
    const ckey = @intFromPtr(&dd_categoria);
    if (caixa(ctx, dl, id_base + 5, cr, nomeCategoria(ctx, categoria), ckey, "sons-busca-categoria")) dropdown.toggle(ckey);
    const nc = nCategorias(ctx);
    if (dropdown.begin(ctx, ckey, cr, @max(cr.w, 200), @as(f32, @floatFromInt(nc + 1)) * 28)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (0..nc + 1) |k| {
            const ci: ?usize = if (k == 0) null else k - 1;
            const row = dd.row(28, std.meta.eql(ci, categoria));
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.text), nomeCategoria(ctx, ci), row.rect.w - 20);
            if (row.hit.clicked) {
                categoria = ci;
                @memset(&busca_buf, 0);
                buscado = busca_buf;
                busca_due = 0;
                dropdown.close();
                recarregar(ctx);
            }
        }
    }
    if (lista.items.len > 0) {
        var nb: [48]u8 = undefined;
        const t = i18n.plural(&nb, lista.items.len, "{d} som", "{d} sons", "{d} sound", "{d} sounds", .{lista.items.len});
        const tw = d.width(ctx.ui.get(.regular), 11.5, t);
        d.text(dl, ctx.ui.get(.regular), 11.5, r.right() - tw, d.centerY(cr, 11.5), ctx.col(.faint), t);
    }
    y += 34;

    listaSons(ctx, dl, .{ .x = r.x, .y = y, .w = r.w, .h = @max(r.bottom() - y, 0) });
}

fn listaSons(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect) void {
    if (ctx.hovering(area) and ctx.io.*.MouseWheel != 0 and !dropdown.anyOpen()) rolagem -= ctx.io.*.MouseWheel * 40;
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    defer c.ImDrawList_PopClipRect(dl);
    const gap: f32 = 8;
    const tile_h: f32 = 46;
    // Quantas colunas cabem com o nome ainda legível.
    const cols: usize = @intFromFloat(std.math.clamp(@floor((area.w + gap) / (205 + gap)), 1, 6));
    const tw = (area.w - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    const top = area.y - rolagem;
    for (lista.items, 0..) |*it, i| {
        const tr: d.Rect = .{ .x = area.x + @as(f32, @floatFromInt(i % cols)) * (tw + gap), .y = top + @as(f32, @floatFromInt(i / cols)) * (tile_h + gap), .w = tw, .h = tile_h };
        // Fora da área à vista: nem desenha nem recebe clique.
        if (tr.y + tr.h / 2 < area.y or tr.y + tr.h / 2 > area.bottom()) continue;
        tile(ctx, dl, it, i, tr);
    }
    var yy = top + @as(f32, @floatFromInt((lista.items.len + cols - 1) / cols)) * (tile_h + gap);
    const fs: f32 = 12.5;
    const msg_w = area.w;
    if (!iniciada) {
        _ = inbox.wrapText(dl, ctx.ui.get(.regular), fs, area.x, yy + 4, msg_w, i18n.tr("Modo economia: a lista só carrega quando você pedir.", "Data saver: the list only loads when you ask."), 3, ctx.col(.faint));
        yy += 44;
        if (botao(ctx, dl, id_base + 6, area.x, yy, i18n.tr("Carregar sons", "Load sounds"))) recarregar(ctx);
        yy += 40;
    } else switch (estado) {
        .carregando => {
            const tt = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
            c.ImDrawList_PathArcTo(dl, d.v(area.x + 10, yy + 16), 7, tt * 6, tt * 6 + 4.2, 20);
            c.ImDrawList_PathStroke(dl, ctx.col(.muted).u(), 2, 0);
            d.text(dl, ctx.ui.get(.regular), fs, area.x + 26, yy + 8, ctx.col(.muted), i18n.tr("Carregando…", "Loading…"));
            anim.every(50);
            yy += 40;
        },
        .falhou => {
            const nome = if (consulta.fonte == .myinstants) "MyInstants" else "SoundButtonsWorld";
            var mb: [256]u8 = undefined;
            const msg = switch (falha) {
                .mudou => i18n.fmt(&mb, "O {s} mudou e esta versão não consegue mais ler as páginas dele. Atualize o larperCord.", "{s} changed and this version can't read its pages anymore. Update larperCord.", .{nome}),
                .site => i18n.fmt(&mb, "O {s} não respondeu agora. Tente de novo daqui a pouco.", "{s} isn't answering right now. Try again in a bit.", .{nome}),
                .memoria => i18n.tr("Sem memória para a lista.", "Out of memory for the list."),
                else => i18n.fmt(&mb, "Sem conexão com o {s}.", "Couldn't reach {s}.", .{nome}),
            };
            const h = inbox.wrapText(dl, ctx.ui.get(.regular), fs, area.x, yy + 4, msg_w, msg, 4, ctx.col(.danger));
            yy += h + 14;
            if (botao(ctx, dl, id_base + 7, area.x, yy, i18n.tr("Tentar de novo", "Try again"))) carregar(ctx);
            yy += 40;
        },
        .pronto, .parado => {
            if (lista.items.len == 0 and estado == .pronto) {
                var mb: [160]u8 = undefined;
                const msg = if (consulta.tipo == .busca) i18n.fmt(&mb, "Nenhum som com \"{s}\".", "No sounds for \"{s}\".", .{consulta.texto()}) else i18n.tr("Nenhum som aqui.", "No sounds here.");
                _ = d.textClipped(dl, ctx.ui.get(.regular), fs, area.x, yy + 6, ctx.col(.faint), msg, msg_w);
                yy += 36;
            } else if (mais) {
                if (botao(ctx, dl, id_base + 8, area.x, yy, i18n.tr("Carregar mais", "Load more"))) {
                    consulta.pagina += 1;
                    carregar(ctx);
                }
                yy += 40;
            }
        },
    }
    const total = yy + rolagem - area.y;
    rolagem = std.math.clamp(rolagem, 0, @max(total - area.h, 0));
}

fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, label: []const u8) bool {
    const br: d.Rect = .{ .x = x, .y = y, .w = inbox.buttonWidth(ctx, label), .h = 30 };
    qa.mark(br, "sons-busca-botao:{d}", .{id - id_base});
    return inbox.button(ctx, dl, id, br, label, false);
}

/// Um som: a bolinha colorida do site (a prévia), o nome e o "+" (pôr na mesa).
fn tile(ctx: *d.Ctx, dl: *c.ImDrawList, it: *const core.Item, i: usize, tr: d.Rect) void {
    const base = id_base + 0x100 + i * 4;
    d.rect(dl, tr, ctx.col(.rail).alpha(0.7), 9);
    d.border(dl, tr, ctx.col(.border), 9, 1);

    const rad: f32 = 15;
    const cx = tr.x + 8 + rad;
    const cy = tr.y + tr.h / 2 - 1;
    const br: d.Rect = .{ .x = cx - rad - 2, .y = cy - rad - 2, .w = rad * 2 + 4, .h = rad * 2 + 6 };
    const hb = d.hit(ctx, base, br);
    qa.mark(br, "sons-busca-previa:{d}", .{i});
    const pv = estadoPrevia(it);
    bolinha(ctx, dl, cx, cy, rad, it.cor, pv, hb.hovered, hb.held);
    switch (pv) {
        .nada => d.tip(ctx, br, i18n.tr("Ouvir (só você)", "Listen (only you)"), hb.hovered),
        .carregando => d.tip(ctx, br, i18n.tr("Carregando… (clique para parar)", "Loading… (click to stop)"), hb.hovered),
        .tocando => d.tip(ctx, br, i18n.tr("Parar", "Stop"), hb.hovered),
        .falhou => {
            var mb: [200]u8 = undefined;
            const why = motivoTexto(previa.motivoDe(it.audio) orelse 0);
            d.tip(ctx, br, i18n.fmt(&mb, "Não tocou: {s}. Clique para tentar de novo.", "Didn't play: {s}. Click to try again.", .{why}), hb.hovered);
        },
    }
    if (pv == .falhou) qa.mark(br, "sons-busca-previa-falhou:{d}", .{i});
    if (hb.clicked) tocarPrevia(ctx, it);

    const ar: d.Rect = .{ .x = tr.right() - 34, .y = tr.y + (tr.h - 26) / 2, .w = 26, .h = 26 };
    const ah = d.hit(ctx, base + 1, ar);
    qa.mark(ar, "sons-busca-adicionar:{d}", .{i});
    // Pelo endereço do som no site (guardado no settings.kdl), não pelo nome.
    const feito = mesa_ui.hasSoundFrom(it.audio);
    const indo = adicionando(it.audio);
    d.rect(dl, ar, if (feito) ctx.col(.online).alpha(0.22) else if (ah.hovered and !indo) ctx.col(.accent) else ctx.col(.hover), 7);
    const acx = ar.x + ar.w / 2;
    const acy = ar.y + ar.h / 2;
    if (feito) {
        d.line(dl, acx - 5, acy, acx - 1, acy + 4, ctx.col(.online), 2);
        d.line(dl, acx - 1, acy + 4, acx + 6, acy - 4, ctx.col(.online), 2);
    } else if (indo) {
        // O anel enche com o que já chegou; antes de o site dizer o tamanho, gira.
        const k = andamentoAdd(it.audio);
        if (k > 0) {
            c.ImDrawList_AddCircleEx(dl, d.v(acx, acy), 7, ctx.col(.border).u(), 0, 2.4, 0);
            c.ImDrawList_PathArcTo(dl, d.v(acx, acy), 7, -std.math.pi / 2.0, -std.math.pi / 2.0 + k * std.math.tau, 24);
            c.ImDrawList_PathStroke(dl, ctx.col(.accent).u(), 2.4, 0);
            anim.every(50);
        } else girando(ctx, dl, acx, acy, 6, ctx.col(.muted));
    } else icons.plus(dl, acx, acy, 6, (if (ah.hovered) ctx.col(.accent_text) else ctx.col(.text)).u());
    d.tip(ctx, ar, if (feito) i18n.tr("Já está na mesa", "Already on the soundboard") else if (indo) i18n.tr("Baixando…", "Downloading…") else i18n.tr("Pôr na mesa de som", "Add to the soundboard"), ah.hovered);
    if (ah.clicked and !feito and !indo) adicionar(ctx, it);

    // Numa call: botãozinho de microfone para tocar direto na call sem precisar salvar.
    const vf = ctx.store.voiceFlags(ctx.store.me);
    const pode_call = ctx.st.voice != null and ctx.st.settings.voice_soundboard and !mesa_ui.blocked(ctx.st, vf.deaf or vf.serverMuted());
    var right_edge = ar.x - 6;
    if (pode_call) {
        const cr: d.Rect = .{ .x = ar.x - 30, .y = ar.y, .w = 26, .h = 26 };
        const ch = d.hit(ctx, base + 2, cr);
        qa.mark(cr, "sons-busca-call:{d}", .{i});
        d.rect(dl, cr, if (ch.hovered) ctx.col(.accent) else ctx.col(.hover), 7);
        icons.mic(dl, cr.x + cr.w / 2, cr.y + cr.h / 2, (if (ch.hovered) ctx.col(.accent_text) else ctx.col(.muted)).u());
        d.tip(ctx, cr, i18n.tr("Tocar direto na call", "Play directly in the call"), ch.hovered);
        if (ch.clicked) tocarNaCall(ctx, it);
        right_edge = cr.x - 6;
    }

    const nx = cx + rad + 9;
    const nr: d.Rect = .{ .x = nx, .y = tr.y, .w = @max(right_edge - nx, 10), .h = tr.h };
    const lw = d.textClipped(dl, ctx.ui.get(.semibold), 12.5, nx, d.centerY(tr, 12.5), ctx.col(.text), it.nome, nr.w);
    if (lw >= nr.w - 1) d.tip(ctx, nr, it.nome, ctx.hovering(nr));
}

/// O botão redondo como nos sites: a cor do som, a sombra embaixo e o brilho em cima.
fn bolinha(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, cy0: f32, rad: f32, cor: u32, pv: core.Previa.Estado, hover: bool, held: bool) void {
    const col = d.Rgba.hex(cor);
    const cy = cy0 + (if (held) @as(f32, 2) else 0);
    d.circle(dl, cx, cy0 + 3, rad, col.mix(d.Rgba.black, 0.45));
    d.circle(dl, cx, cy, rad, col.mix(d.Rgba.white, if (hover) 0.14 else 0));
    c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), rad, ctx.col(.border).u(), 0, 1, 0);
    d.circle(dl, cx - rad * 0.32, cy - rad * 0.36, rad * 0.26, d.Rgba.white.alpha(0.28));
    const ink = if (col.luminance() > 0.6) d.Rgba.hex(0x1a1a1f) else d.Rgba.white;
    switch (pv) {
        .nada => c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 4, cy - 6), d.v(cx - 4, cy + 6), d.v(cx + 6, cy), ink.u()),
        .tocando => {
            d.rect(dl, .{ .x = cx - 4.5, .y = cy - 4.5, .w = 9, .h = 9 }, ink, 1.5);
            // Quanto já tocou, num anel em volta.
            if (anim.on(.voz)) if (mesa_audio.progressoDe(mesa_audio.previa_slot)) |k| if (k > 0) {
                const a0 = -std.math.pi / 2.0;
                c.ImDrawList_PathArcTo(dl, d.v(cx, cy), rad + 3.5, a0, a0 + k * std.math.tau, 32);
                c.ImDrawList_PathStroke(dl, ctx.col(.accent).u(), 2.5, 0);
            };
            anim.every(50);
        },
        .carregando => girando(ctx, dl, cx, cy, rad * 0.5, ink),
        .falhou => {
            // Vermelho, com um "!": a dica diz o porquê.
            c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), rad + 2.5, ctx.col(.danger).u(), 0, 2.2, 0);
            d.circle(dl, cx, cy, rad * 0.62, ctx.col(.danger));
            d.line(dl, cx, cy - 5, cx, cy + 1.5, d.Rgba.white, 2.2);
            d.circle(dl, cx, cy + 4.5, 1.4, d.Rgba.white);
        },
    }
}

fn girando(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, cy: f32, rad: f32, col: d.Rgba) void {
    const tt = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
    c.ImDrawList_PathArcTo(dl, d.v(cx, cy), rad, tt * 6, tt * 6 + 4.2, 20);
    c.ImDrawList_PathStroke(dl, col.u(), 2, 0);
    anim.every(50);
}
