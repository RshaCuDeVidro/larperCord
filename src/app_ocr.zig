//! Texto dentro das imagens, do lado da interface: liga e desliga a coleta conforme a
//! opção (Configurações → Privacidade) e o Tesseract instalado, descobre de que mensagem é
//! cada imagem que as threads de mídia guardaram, põe o texto lido no índice da busca
//! local (net/busca_local.zig) e atende "Copiar texto da imagem" e "Ler as imagens desta
//! conversa". O trabalho pesado é de net/ocr_imagens.zig; as regras, de core/ocr.zig.
//!
//! Custo com a opção desligada: uma comparação por volta do laço. Ligada e sem imagem nova,
//! uma leitura atômica e uma trava curta.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const ocr = @import("core/ocr.zig");
const bi = @import("core/busca_indice.zig");
const types = @import("core/types.zig");
const Store = @import("core/store.zig").Store;
const State = @import("ui/state.zig").State;
const tess = @import("platform/tesseract.zig");
const ocr_imagens = @import("net/ocr_imagens.zig");
const busca_local = @import("net/busca_local.zig");
const media_refresh = @import("core/media_refresh.zig");
const images = @import("ui/images.zig");
const i18n = @import("ui/i18n.zig");
const app_ausente = @import("app_ausente.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

const alloc = std.heap.c_allocator;
const Id = types.Id;

var was_on = false;
var first_ms: i64 = 0;
/// O que o Tesseract tinha quando os idiomas foram escolhidos, e o idioma da interface.
var langs_for: u32 = std.math.maxInt(u32);
var lang_ui: [16]u8 = undefined;
var lang_ui_len: usize = 0;
/// Imagens já tentadas nesta sessão (com ou sem texto, ou que falharam): não voltam.
var tried: std.AutoHashMapUnmanaged(u64, void) = .empty;
/// "Ler as imagens desta conversa": quantas foram pedidas, lidas e com texto.
var batch: struct { asked: u32 = 0, done: u32 = 0, found: u32 = 0 } = .{};

fn key(msg: Id, idx: u8) u64 {
    return msg *% 37 +% idx;
}

/// Uma imagem que pode ser lida: anexo parado de verdade (não vídeo, GIF, spoiler nem
/// conteúdo sensível: o texto escondido não vai parar num resultado de busca) e de um
/// tamanho que o Tesseract lê num tempo razoável.
pub fn wanted(a: *const types.Attachment) bool {
    if (!a.isImage() or a.video or a.animated or a.spoiler or a.sensitive or a.embed or a.voice or a.audio) return false;
    if (@as(u64, a.width) * a.height > 40_000_000) return false;
    if (a.size > 25 << 20) return false;
    return a.width >= 32 and a.height >= 16;
}

/// O Tesseract achado e com algum idioma (sem procurar: só o que já se sabe). Guardado
/// por procura: a cópia do estado não acontece a cada volta do laço.
var usable_gen: u32 = std.math.maxInt(u32);
var usable_now = false;
pub fn usable() bool {
    if (!tess.probed()) return false;
    const gen = tess.generation.load(.acquire);
    if (gen != usable_gen) {
        usable_gen = gen;
        usable_now = tess.current().usable();
    }
    return usable_now;
}

/// A cada volta do laço.
pub fn pump(app: *App) void {
    const s = &app.st.settings;
    const wake = app.win.wake_type;
    // A opção ligada: procura o Tesseract (uma vez, numa thread).
    if (s.ocr_images and !tess.probed()) ocr_imagens.requestProbe(wake);
    const on = s.ocr_images and tess.probed() and usable();
    if (on != was_on) {
        was_on = on;
        if (!on) ocr_imagens.dropAuto();
        // As threads de mídia só passam a guardar com a opção ligada (antes, nem o ponteiro).
        if (on) images.ocr_tap = &ocr_imagens.offer;
    }
    ocr_imagens.enabled.store(on, .monotonic);
    if (tess.probed()) chooseLangs();
    const busy = on or ocr_imagens.pendingKind(.index) > 0 or ocr_imagens.pendingKind(.copy) > 0;
    if (first_ms == 0) first_ms = nowMs();
    // Ninguém mexeu ainda: conta a partir da abertura (o app recém-aberto não está parado).
    const input = app_ausente.lastInputMs();
    if (busy) ocr_imagens.last_input_ms.store(if (input > 0) input else first_ms, .monotonic);
    takeResults(app);
    if (on) mapStash(&app.store, wake);
}

/// Os idiomas: o da interface, se instalado, e o inglês (core/ocr.zig `pickLangs`).
fn chooseLangs() void {
    const gen = tess.generation.load(.acquire);
    const ui = i18n.current();
    if (gen == langs_for and std.mem.eql(u8, ui, lang_ui[0..lang_ui_len])) return;
    langs_for = gen;
    lang_ui_len = @min(ui.len, lang_ui.len);
    @memcpy(lang_ui[0..lang_ui_len], ui[0..lang_ui_len]);
    const st = tess.current();
    var list: [tess.max_langs][]const u8 = undefined;
    var lb: [64]u8 = undefined;
    ocr_imagens.setLangs(ocr.pickLangs(&lb, st.langList(&list), ui));
}

fn takeResults(app: *App) void {
    var list: std.ArrayList(ocr_imagens.Result) = .empty;
    defer list.deinit(alloc);
    ocr_imagens.takeResults(&list);
    for (list.items) |*r| {
        defer if (r.text.len > 0) alloc.free(r.text);
        if (r.msg != 0) tried.put(alloc, key(r.msg, r.idx), {}) catch {};
        // Lido: entra no índice (também o que não tinha texto, para não ler de novo).
        if (r.msg != 0 and (r.status == .ok or r.status == .no_text)) _ = busca_local.setOcr(r.msg, r.idx, r.name(), r.text);
        switch (r.kind) {
            // Um pedaço da imagem: a resposta fica para o visualizador mostrar.
            .copy => if (r.pedido != 0) pedacoLido(r) else copied(app, r),
            .index => {
                batch.done += 1;
                if (r.status == .ok) batch.found += 1;
                if (r.status == .no_tesseract) {
                    ocr_imagens.clearAll();
                    batch = .{};
                    app.st.showToast(nowMs(), true, "o Tesseract não está instalado (Configurações → Privacidade mostra como)", "Tesseract isn't installed (Settings → Privacy shows how)", .{});
                } else if (ocr_imagens.pendingKind(.index) == 0) {
                    app.st.showToast(nowMs(), false, "{d} imagens lidas, {d} com texto: a busca já acha", "{d} images read, {d} with text: search finds them now", .{ batch.done, batch.found });
                    batch = .{};
                }
            },
            .auto => {},
        }
    }
}

fn copied(app: *App, r: *const ocr_imagens.Result) void {
    switch (r.status) {
        .ok => {
            var z: std.ArrayList(u8) = .empty;
            defer z.deinit(alloc);
            z.appendSlice(alloc, r.text) catch return;
            z.append(alloc, 0) catch return;
            if (c.SDL_SetClipboardText(@ptrCast(z.items.ptr))) {
                const chars = std.unicode.utf8CountCodepoints(r.text) catch r.text.len;
                app.st.showToast(nowMs(), false, "texto da imagem copiado ({d} caracteres)", "text from the image copied ({d} characters)", .{chars});
            } else app.st.showToast(nowMs(), true, "não deu para copiar o texto", "couldn't copy the text", .{});
        },
        .no_text => app.st.showToast(nowMs(), false, "nenhum texto achado na imagem", "no text found in the image", .{}),
        .no_tesseract => app.st.showToast(nowMs(), true, "o Tesseract não está instalado (Configurações → Privacidade mostra como)", "Tesseract isn't installed (Settings → Privacy shows how)", .{}),
        .download_failed => app.st.showToast(nowMs(), true, "não deu para baixar a imagem", "couldn't download the image", .{}),
        .failed => app.st.showToast(nowMs(), true, "não deu para ler a imagem", "couldn't read the image", .{}),
    }
}

/// As imagens que as threads de mídia guardaram: de que mensagem e anexo cada uma é. A
/// que não é de nenhuma mensagem conhecida (ou já lida) sai.
fn mapStash(store: *const Store, wake: u32) void {
    if (ocr_imagens.stashCount() == 0) return;
    var items: [ocr.Stash.max_items]?ocr.Stash.Item = undefined;
    const n = ocr_imagens.takeStash(&items);
    var left = n;
    var it = store.channels.valueIterator();
    outer: while (it.next()) |cs| {
        for (cs.*.messages.items) |*m| {
            if (m.pending or m.deleted or m.msg.id == 0) continue;
            for (m.msg.attachments, 0..) |*a, ai| {
                if (!wanted(a) or ai > bi.ocr_max_idx) continue;
                const k1 = ocr.keyOf(a.url);
                const k2 = ocr.keyOf(media_refresh.global.resolve(a.url));
                for (items[0..n]) |*slot| if (slot.*) |x| if (x.key == k1 or x.key == k2) {
                    slot.* = null;
                    left -= 1;
                    const idx: u8 = @intCast(ai);
                    if (tried.contains(key(m.msg.id, idx)) or busca_local.hasOcr(m.msg.id, idx) or ocr_imagens.queued(m.msg.id, idx)) {
                        alloc.free(x.bytes);
                    } else {
                        var j: ocr.Job = .{ .kind = .auto, .msg = m.msg.id, .chan = m.msg.channel, .idx = idx, .bytes = x.bytes };
                        j.setName(a.filename);
                        _ = ocr_imagens.push(j, wake);
                    }
                };
                if (left == 0) break :outer;
            }
        }
    }
    for (items[0..n]) |slot| if (slot) |x| alloc.free(x.bytes);
}

// --- Pedidos da pessoa ------------------------------------------------------------------

pub const Ask = enum { ok, none, no_tesseract, not_probed };

/// "Ler as imagens desta conversa": as carregadas que ainda não foram lidas, baixadas de
/// novo num tamanho bom para ler (é o único caso que baixa).
pub fn indexChannel(store: *const Store, ch: Id) struct { ask: Ask, count: u32 } {
    if (!tess.probed()) return .{ .ask = .not_probed, .count = 0 };
    if (!usable()) return .{ .ask = .no_tesseract, .count = 0 };
    const cs = store.channel(ch) orelse return .{ .ask = .none, .count = 0 };
    var n: u32 = 0;
    for (cs.messages.items) |*m| {
        if (m.pending or m.deleted or m.msg.id == 0) continue;
        for (m.msg.attachments, 0..) |*a, ai| {
            if (!wanted(a) or ai > bi.ocr_max_idx) continue;
            const idx: u8 = @intCast(ai);
            if (busca_local.hasOcr(m.msg.id, idx) or ocr_imagens.queued(m.msg.id, idx)) continue;
            const url = media_refresh.global.resolve(a.url);
            if (!ocr.isAttachmentUrl(url)) continue;
            var j: ocr.Job = .{ .kind = .index, .msg = m.msg.id, .chan = ch, .idx = idx };
            j.url = alloc.dupe(u8, url) catch continue;
            j.setName(a.filename);
            // Pedido de novo: o que falhou nesta sessão pode ir outra vez.
            _ = tried.remove(key(m.msg.id, idx));
            if (ocr_imagens.push(j, 0)) n += 1;
        }
    }
    if (n > 0) ocr_imagens.setUiLang(i18n.current());
    batch.asked += n;
    return .{ .ask = if (n == 0) .none else .ok, .count = n };
}

/// "Copiar texto da imagem" no visualizador: na frente da fila e na hora (o texto vai
/// para a área de transferência; de um anexo, também para a busca).
pub fn copyText(url: []const u8, msg: Id, idx: u8, name: []const u8) bool {
    var j: ocr.Job = .{ .kind = .copy, .msg = msg, .idx = if (idx <= bi.ocr_max_idx) idx else 0 };
    if (idx > bi.ocr_max_idx) j.msg = 0;
    j.url = alloc.dupe(u8, url) catch return false;
    j.setName(name);
    ocr_imagens.setUiLang(i18n.current());
    return ocr_imagens.push(j, 0);
}

// --- Um pedaço da imagem ----------------------------------------------------------------

/// O que um pedido de pedaço respondeu: o texto (do c_allocator, solto quando chega outro)
/// e como terminou. O visualizador (ui/attachments.zig) mostra e copia.
pub const Pedaco = struct { pedido: u32 = 0, status: ocr_imagens.Status = .failed, text: []u8 = &.{} };
var pedaco: Pedaco = .{};
var ultimo_pedido: u32 = 0;

/// "Ler um pedaço" no visualizador: só a parte `reg` da imagem, na frente da fila e na
/// hora. O texto não entra na busca (é só um pedaço da imagem). Devolve o número do pedido
/// (0 = não entrou na fila).
pub fn readRegion(url: []const u8, name: []const u8, reg: ocr.Regiao) u32 {
    ultimo_pedido +%= 1;
    if (ultimo_pedido == 0) ultimo_pedido = 1;
    var j: ocr.Job = .{ .kind = .copy, .regiao = reg, .pedido = ultimo_pedido };
    j.url = alloc.dupe(u8, url) catch return 0;
    j.setName(name);
    ocr_imagens.setUiLang(i18n.current());
    return if (ocr_imagens.push(j, 0)) ultimo_pedido else 0;
}

fn pedacoLido(r: *ocr_imagens.Result) void {
    if (pedaco.text.len > 0) alloc.free(pedaco.text);
    pedaco = .{ .pedido = r.pedido, .status = r.status, .text = r.text };
    // Só nos builds com o robô, com o QA ou uma cena rodando: o texto lido vai para o
    // registro, para comparar a leitura de um pedaço sem olhar o print.
    if (@import("ui/qa.zig").on()) std.log.info("ocr: pedaço {d} ({s}):\n{s}", .{ r.pedido, @tagName(r.status), r.text });
    // O texto agora é daqui (quem chamou não solta).
    r.text = &.{};
}

/// A resposta do pedido `pedido`, quando já chegou.
pub fn regionResult(pedido: u32) ?Pedaco {
    if (pedido == 0 or pedaco.pedido != pedido) return null;
    return pedaco;
}

/// Saiu da conta ou apagou o cache: o que estava na fila e a memória da sessão vão junto.
pub fn reset() void {
    ocr_imagens.clearAll();
    tried.clearRetainingCapacity();
    batch = .{};
    if (pedaco.text.len > 0) alloc.free(pedaco.text);
    pedaco = .{};
}
