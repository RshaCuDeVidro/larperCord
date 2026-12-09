//! A correção ortográfica da caixa de mensagem: um zigue-zague vermelho embaixo das
//! palavras erradas e, com o botão direito numa delas, as sugestões e "Adicionar ao
//! dicionário".
//!
//! Só confere com a digitação parada (`idle_ms` depois da última tecla), só o que está à
//! vista na caixa, e cada palavra uma vez (core/ortografia.zig `Cache`): enquanto se
//! digita, o que já era conhecido continua marcado no lugar certo e o resto espera a
//! pausa. Pula código, links, menções, emoji e palavras com número. O dicionário é o do
//! sistema (platform/corretor.zig) e o pessoal fica em <config>/larpercord/dicionario.txt.
//! Desligada (Configurações → Chat), nada disso roda.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const ime = @import("ime.zig");
const popup = @import("popup.zig");
const autocomplete = @import("autocomplete.zig");
const ort = @import("../core/ortografia.zig");
const corretor = @import("../platform/corretor.zig");
const fsutil = @import("../platform/fsutil.zig");
const ca = std.heap.c_allocator;

extern fn larper_input_wrap(font: *c.ImFont, size: f32, s: [*]const u8, end: [*]const u8, w: f32) [*]const u8;
extern fn larper_input_origin(x: *f32, y: *f32) bool;

/// Quanto a digitação fica parada antes de o dicionário ser consultado.
pub const idle_ms: i64 = 450;
const max_bad = 64;
const max_rows = 256;

var cache: ort.Cache = .{};
var pessoal: ort.Pessoal = .{};
var pessoal_loaded = false;
/// As palavras erradas do texto de `bad_hash`.
var bad: [max_bad]ort.Range = undefined;
var n_bad: usize = 0;
var bad_hash: u64 = 0;
/// O texto da última vez e quando ele mudou.
var seen_hash: u64 = 0;
var edit_ms: i64 = 0;
/// Há palavra à vista que o dicionário ainda não viu.
var pending = false;
var gen_seen: u32 = std.math.maxInt(u32);
/// Os idiomas pedidos ao corretor (o da interface muda: pede de novo).
var started_lang: [16]u8 = @splat(0);

const dict_file = "dicionario.txt";
const dict_dir = "dicionarios";

fn hashText(s: []const u8) u64 {
    return std.hash.Wyhash.hash(0x0c0e, s);
}

// --- Idiomas ---------------------------------------------------------------------------------

var wants_buf: [4][2][8]u8 = undefined;

fn setPart(buf: *[8]u8, s: []const u8) []const u8 {
    const n = @min(s.len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

/// O idioma da interface (com o país do sistema, se é o mesmo idioma) e os do sistema.
fn wantsNow(out: *[4]ort.Want) []ort.Want {
    var n: usize = 0;
    var sys_lang: []const u8 = "";
    var sys_country: []const u8 = "";
    var count: c_int = 0;
    const list = c.SDL_GetPreferredLocales(&count);
    defer if (list) |l| c.SDL_free(@ptrCast(l));
    const ui_code: []const u8 = i18n.current();
    const cut = std.mem.indexOfAny(u8, ui_code, "-_") orelse ui_code.len;
    const ui_lang = ui_code[0..cut];
    var ui_country: []const u8 = if (cut < ui_code.len) ui_code[cut + 1 ..] else "";
    if (list) |l| for (0..@as(usize, @intCast(@max(count, 0)))) |k| {
        const loc = l[k] orelse continue;
        const lang = std.mem.span(loc.*.language orelse continue);
        const country = if (loc.*.country) |cc| std.mem.span(cc) else "";
        if (k == 0) {
            sys_lang = lang;
            sys_country = country;
        }
        if (ui_country.len == 0 and std.ascii.eqlIgnoreCase(lang, ui_lang)) ui_country = country;
    };
    out[n] = .{ .lang = setPart(&wants_buf[n][0], ui_lang), .country = setPart(&wants_buf[n][1], ui_country) };
    n += 1;
    if (list) |l| for (0..@as(usize, @intCast(@max(count, 0)))) |k| {
        if (n == out.len) break;
        const loc = l[k] orelse continue;
        const lang = std.mem.span(loc.*.language orelse continue);
        const country = if (loc.*.country) |cc| std.mem.span(cc) else "";
        out[n] = .{ .lang = setPart(&wants_buf[n][0], lang), .country = setPart(&wants_buf[n][1], country) };
        n += 1;
    };
    return out[0..n];
}

/// Pede o dicionário ao corretor na primeira vez e quando o idioma da interface muda.
fn ensureStarted() void {
    const cur: []const u8 = i18n.current();
    var key: [16]u8 = @splat(0);
    @memcpy(key[0..@min(cur.len, key.len)], cur[0..@min(cur.len, key.len)]);
    if (std.mem.eql(u8, &key, &started_lang) and corretor.info().estado != .parado) return;
    if (corretor.busy()) return;
    started_lang = key;
    var wb: [4]ort.Want = undefined;
    var pb: [400]u8 = undefined;
    const dir = fsutil.configPath(&pb, dict_dir) orelse "";
    corretor.start(wantsNow(&wb), dir);
}

fn loadPessoal() void {
    if (pessoal_loaded) return;
    pessoal_loaded = true;
    var pb: [400]u8 = undefined;
    const path = fsutil.configPath(&pb, dict_file) orelse return;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return;
    defer c.SDL_free(data);
    const bytes: [*]const u8 = @ptrCast(data);
    pessoal.load(ca, bytes[0..size]) catch {};
}

fn savePessoal() bool {
    var pb: [400]u8 = undefined;
    const path = fsutil.configPath(&pb, dict_file) orelse return false;
    var out: std.Io.Writer.Allocating = .init(ca);
    defer out.deinit();
    pessoal.write(&out.writer) catch return false;
    return fsutil.writePrivate(path, out.written());
}

// --- Conferir --------------------------------------------------------------------------------

/// A palavra está certa? null = ainda não se sabe (o dicionário não foi consultado e
/// `ask` é falso).
fn known(word: []const u8, ask: bool) ?bool {
    if (pessoal.has(word)) return true;
    if (cache.get(word)) |ok| return ok;
    if (!ask) return null;
    var ok = corretor.check(word) orelse return null;
    // "guarda-chuva" que o dicionário não tem inteiro: vale se cada parte está certa.
    if (!ok and std.mem.indexOfScalar(u8, word, '-') != null) {
        ok = true;
        var it = std.mem.splitScalar(u8, word, '-');
        while (it.next()) |part| {
            if (part.len < 2) continue;
            if (corretor.check(part) == false) ok = false;
        }
    }
    cache.put(word, ok);
    return ok;
}

/// Refaz a lista das erradas em [lo, hi) do texto. `ask`: pode consultar o dicionário.
fn recompute(text: []const u8, lo: usize, hi: usize, ask: bool) void {
    n_bad = 0;
    pending = false;
    bad_hash = hashText(text);
    var it: ort.Words = .{ .text = text };
    while (it.next()) |r| {
        if (r.end <= lo) continue;
        if (r.start >= hi) break;
        const word = text[r.start..r.end];
        const ok = known(word, ask) orelse {
            pending = true;
            continue;
        };
        if (!ok and n_bad < max_bad) {
            bad[n_bad] = r;
            n_bad += 1;
        }
    }
}

// --- As linhas da caixa -------------------------------------------------------------------

const Layout = struct {
    starts: [max_rows]u32 = undefined,
    ends: [max_rows]u32 = undefined,
    n: usize = 0,
};

/// Onde cada linha da caixa começa e termina, quebrando como o ImGui quebra (WordWrap).
fn layout(font: *c.ImFont, font_px: f32, text: []const u8, wrap_w: f32, out: *Layout) void {
    out.n = 0;
    if (text.len == 0) return;
    const start: [*]const u8 = text.ptr;
    const end: [*]const u8 = text.ptr + text.len;
    var at: usize = 0;
    while (at < text.len and out.n < max_rows) {
        const stop_ptr = larper_input_wrap(font, font_px, start + at, end, wrap_w);
        var stop = @intFromPtr(stop_ptr) - @intFromPtr(start);
        if (stop <= at and text[at] != '\n') stop = at + 1;
        out.starts[out.n] = @intCast(at);
        out.ends[out.n] = @intCast(stop);
        out.n += 1;
        at = if (stop < text.len and text[stop] == '\n') stop + 1 else stop;
    }
}

fn rowWidth(font: *c.ImFont, font_px: f32, s: []const u8) f32 {
    if (s.len == 0) return 0;
    const b: [*]const u8 = s.ptr;
    return c.ImFont_CalcTextSizeAEx(font, font_px, std.math.floatMax(f32), 0, b, b + s.len, null).x;
}

/// Linha com árabe ou hebraico: a ordem na tela não é a dos bytes, e o zigue-zague não vai.
fn hasRtl(s: []const u8) bool {
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    while (it.nextCodepoint()) |cp| {
        if ((cp >= 0x0590 and cp <= 0x08FF) or (cp >= 0xFB1D and cp <= 0xFDFF) or (cp >= 0xFE70 and cp <= 0xFEFF)) return true;
    }
    return false;
}

fn zigzag(dl: *c.ImDrawList, x0: f32, x1: f32, y: f32, color: d.Rgba) void {
    const step: f32 = 2.5;
    var x = x0;
    var up = false;
    while (x < x1) : (x += step) {
        const nx = @min(x + step, x1);
        const y0: f32 = if (up) y - 1.5 else y;
        const y1: f32 = if (up) y else y - 1.5;
        d.line(dl, x, y0, nx, y1, color, 1);
        up = !up;
    }
}

var lay: Layout = .{};

/// Depois da caixa de texto (comp_messages.zig, ao lado da do LSP): confere com a
/// digitação parada, desenha embaixo das erradas e abre as sugestões no botão direito.
/// `frame`: o retângulo da caixa; `active`: ela tem o foco; `settled`: a altura parou de
/// mudar (o texto está onde vai ficar).
pub fn afterInput(ctx: *d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, frame: d.Rect, font_px: f32, active: bool, settled: bool) void {
    if (!ctx.st.settings.spellcheck) return;
    ensureStarted();
    if (!corretor.ready()) return;
    loadPessoal();
    const gen = corretor.generation.load(.acquire);
    if (gen != gen_seen) {
        gen_seen = gen;
        cache.clear();
        seen_hash = 0;
    }
    if (ime.isComposing()) return;
    const text = std.mem.sliceTo(&ctx.st.input, 0);
    if (text.len == 0) {
        n_bad = 0;
        seen_hash = 0;
        return;
    }
    const style = c.ImGui_GetStyle();
    const pad_x = style.*.FramePadding.x;
    const pad_y = style.*.FramePadding.y;
    const wrap_w = @max(1, frame.w - pad_x * 2 - style.*.ScrollbarSize);
    layout(font, font_px, text, wrap_w, &lay);
    // Onde a linha 0 está: com a caixa ativa, a posição que o ImGui usou (com a rolagem);
    // solta e com mais linhas do que cabem, não dá para saber a rolagem: nada se marca.
    var ox: f32 = frame.x + pad_x;
    var oy: f32 = frame.y + pad_y;
    if (active) {
        if (!larper_input_origin(&ox, &oy)) return;
    } else {
        const visible = @floor((frame.h - pad_y * 2) / font_px + 0.25);
        if (@as(f32, @floatFromInt(lay.n)) > visible) return;
    }
    // Só as linhas à vista.
    var first: usize = lay.n;
    var last: usize = 0;
    for (0..lay.n) |row| {
        const y = oy + @as(f32, @floatFromInt(row)) * font_px;
        if (y + font_px <= frame.y or y >= frame.bottom()) continue;
        first = @min(first, row);
        last = row;
    }
    if (first == lay.n) return;
    const lo: usize = lay.starts[first];
    const hi: usize = lay.ends[last];
    const h = hashText(text) ^ (@as(u64, lo) << 32) ^ hi;
    if (h != seen_hash) {
        seen_hash = h;
        edit_ms = ctx.now_ms;
        // O que já se sabe continua marcado, nas posições novas.
        recompute(text, lo, hi, false);
    }
    if (pending) {
        if (ctx.now_ms - edit_ms >= idle_ms) recompute(text, lo, hi, true) else anim.at(edit_ms + idle_ms);
    }
    if (settled and bad_hash == hashText(text)) draw(ctx, dl, font, font_px, text, frame, ox, oy, first, last);
    rightClick(ctx, font, font_px, text, frame, ox, oy, first, last);
}

fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, font_px: f32, text: []const u8, frame: d.Rect, ox: f32, oy: f32, first: usize, last: usize) void {
    if (n_bad == 0) return;
    const color = ctx.col(.danger);
    c.ImDrawList_PushClipRect(dl, d.v(frame.x, frame.y), d.v(frame.right(), frame.bottom() + 2), true);
    defer c.ImDrawList_PopClipRect(dl);
    for (first..last + 1) |row| {
        const at: usize = lay.starts[row];
        const stop: usize = lay.ends[row];
        if (hasRtl(text[at..stop])) continue;
        const y = oy + @as(f32, @floatFromInt(row)) * font_px + font_px - 1;
        for (bad[0..n_bad]) |r| {
            if (r.end <= at or r.start >= stop) continue;
            const a = @max(r.start, at);
            const b = @min(r.end, stop);
            const x0 = ox + rowWidth(font, font_px, text[at..a]);
            const x1 = ox + rowWidth(font, font_px, text[at..b]);
            zigzag(dl, x0, x1, y, color);
            if (qa.on()) qa.mark(.{ .x = x0, .y = y - font_px + 1, .w = x1 - x0, .h = font_px }, "spell-bad:{s}", .{text[r.start..r.end]});
        }
    }
}

// --- Sugestões -------------------------------------------------------------------------------

/// A palavra do menu de sugestões aberto.
var menu_word_buf: [ort.max_word * 2]u8 = undefined;
var menu_word_len: usize = 0;
var menu_range: ort.Range = .{ .start = 0, .end = 0 };
var sugs: corretor.Sugestoes = .{};

fn menuWord() []const u8 {
    return menu_word_buf[0..menu_word_len];
}

/// O byte do texto sob (mx, my), pelas mesmas linhas desenhadas.
fn offsetAt(font: *c.ImFont, font_px: f32, text: []const u8, ox: f32, oy: f32, mx: f32, my: f32, first: usize, last: usize) ?usize {
    if (my < oy) return null;
    const row: usize = @intFromFloat(@floor((my - oy) / font_px));
    if (row < first or row > last or row >= lay.n) return null;
    const at: usize = lay.starts[row];
    const stop: usize = lay.ends[row];
    if (hasRtl(text[at..stop])) return null;
    var i = at;
    while (i < stop) {
        const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const next = @min(i + n, stop);
        if (ox + rowWidth(font, font_px, text[at..next]) > mx) return i;
        i = next;
    }
    return null;
}

fn rightClick(ctx: *d.Ctx, font: *c.ImFont, font_px: f32, text: []const u8, frame: d.Rect, ox: f32, oy: f32, first: usize, last: usize) void {
    if (ctx.st.popup != .none or !c.ImGui_IsMouseClicked(1)) return;
    if (!frame.contains(ctx.mouse.x, ctx.mouse.y)) return;
    const at = offsetAt(font, font_px, text, ox, oy, ctx.mouse.x, ctx.mouse.y, first, last) orelse return;
    const r = ort.wordAt(text, at) orelse return;
    const word = text[r.start..r.end];
    if (known(word, true) != false) return;
    menu_range = r;
    menu_word_len = @min(word.len, menu_word_buf.len);
    @memcpy(menu_word_buf[0..menu_word_len], word[0..menu_word_len]);
    corretor.suggest(word, &sugs);
    ctx.popup(.{ .corretor = .{ .x = ctx.mouse.x, .y = ctx.mouse.y } });
}

/// O menu das sugestões (popup `corretor`): cada uma troca a palavra na caixa; embaixo,
/// "Adicionar ao dicionário".
pub fn drawPopup(ctx: *d.Ctx, x: f32, y: f32) void {
    const row_h: f32 = 30;
    const n_rows: f32 = @floatFromInt(@max(sugs.n, 1));
    const mw: f32 = 240;
    const mh = 30 + n_rows * row_h + 9 + row_h + 12;
    const r = popup.fit(ctx, x + 2, y - mh - 6, mw, mh);
    const dl = popup.beginWindow("##spell", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "spell-menu", .{});
    const radius = @max(ctx.th.radius, 4);
    d.shadow(dl, r, radius, 14, ctx.col(.shadow));
    d.rect(dl, r, ctx.col(.overlay), radius);
    d.border(dl, r, ctx.col(.border), radius, 1);
    const fam = ctx.ui;
    var yy = r.y + 8;
    var hb_buf: [128]u8 = undefined;
    _ = d.textClipped(dl, fam.get(.semibold), 12, r.x + 16, yy, ctx.col(.muted), i18n.fmt(&hb_buf, "«{s}»", "“{s}”", .{menuWord()}), r.w - 32);
    yy += 22;
    var picked: ?usize = null;
    var add = false;
    if (sugs.n == 0) {
        d.text(dl, fam.get(.italic), 14, r.x + 16, yy + 7, ctx.col(.faint), i18n.tr("Nenhuma sugestão", "No suggestions"));
        yy += row_h;
    }
    for (0..sugs.n) |i| {
        const ir: d.Rect = .{ .x = r.x + 6, .y = yy, .w = r.w - 12, .h = row_h - 2 };
        const hb = d.hit(ctx, 0x5c00 + i, ir);
        qa.mark(ir, "spell-sugg:{d}", .{i});
        if (hb.hovered) d.rect(dl, ir, ctx.col(.accent), @max(ctx.th.radius - 2, 2));
        _ = d.textClipped(dl, fam.get(.semibold), 14, ir.x + 10, d.centerY(ir, 14), if (hb.hovered) ctx.col(.accent_text) else ctx.col(.text), sugs.get(i), ir.w - 18);
        if (hb.clicked) picked = i;
        yy += row_h;
    }
    d.line(dl, r.x + 10, yy + 4, r.right() - 10, yy + 4, ctx.col(.border), 1);
    yy += 9;
    {
        const ir: d.Rect = .{ .x = r.x + 6, .y = yy, .w = r.w - 12, .h = row_h - 2 };
        const hb = d.hit(ctx, 0x5c40, ir);
        qa.mark(ir, "spell-add", .{});
        if (hb.hovered) d.rect(dl, ir, ctx.col(.accent), @max(ctx.th.radius - 2, 2));
        _ = d.textClipped(dl, fam.get(.medium), 14, ir.x + 10, d.centerY(ir, 14), if (hb.hovered) ctx.col(.accent_text) else ctx.col(.text).mix(ctx.col(.muted), 0.15), i18n.tr("Adicionar ao dicionário", "Add to dictionary"), ir.w - 18);
        if (hb.clicked) add = true;
    }
    if (picked) |i| {
        popup.close(ctx);
        replace(ctx, sugs.get(i));
    } else if (add) {
        popup.close(ctx);
        addWord(ctx);
    }
}

/// Troca a palavra do menu na caixa (se o texto ainda é o mesmo ali).
fn replace(ctx: *d.Ctx, with: []const u8) void {
    const st = ctx.st;
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    const a: usize = menu_range.start;
    const b: usize = menu_range.end;
    if (b > len or !std.mem.eql(u8, st.input[a..b], menuWord())) return st.showToast(ctx.now_ms, true, "o texto mudou: clique de novo na palavra", "the text changed: right-click the word again", .{});
    const new_len = len - (b - a) + with.len;
    if (new_len + 1 > st.input.len) return st.showToast(ctx.now_ms, true, "não cabe na caixa", "it doesn't fit in the box", .{});
    std.mem.copyBackwards(u8, st.input[a + with.len .. new_len], st.input[b..len]);
    @memcpy(st.input[a .. a + with.len], with);
    @memset(st.input[new_len..], 0);
    st.input_sync = true;
    st.focus_input = true;
    autocomplete.pending_cursor = a + with.len;
}

fn addWord(ctx: *d.Ctx) void {
    const word = menuWord();
    const added = pessoal.add(ca, word) catch false;
    if (!added) return;
    cache.put(word, true);
    seen_hash = 0;
    if (!savePessoal()) return ctx.st.showToast(ctx.now_ms, true, "não deu para gravar o dicionário pessoal", "couldn't save the personal dictionary", .{});
    var tb: [128]u8 = undefined;
    ctx.st.showToast(ctx.now_ms, false, "{s}", "{s}", .{i18n.fmt(&tb, "«{s}» no seu dicionário", "“{s}” added to your dictionary", .{word})});
}

// --- Configurações ---------------------------------------------------------------------------

/// O estado do corretor, embaixo da chave (Configurações → Chat).
pub fn settingsNote(p: anytype) void {
    const s = &p.ctx.st.settings;
    if (!s.spellcheck) return;
    // A busca das Configurações lendo a página fora da tela (ui/coleta.zig), também em
    // inglês: não pede dicionário nenhum.
    if (!@import("coleta.zig").ativa) {
        ensureStarted();
        loadPessoal();
    }
    const inf = corretor.info();
    const windows = @import("builtin").os.tag == .windows;
    var b: [600]u8 = undefined;
    switch (inf.estado) {
        .parado, .procurando => p.note(i18n.tr("Procurando o dicionário…", "Looking for the dictionary…")),
        .pronto => p.note(if (inf.motor == .windows)
            i18n.fmt(&b, "Dicionário {s}, do corretor do Windows.", "{s} dictionary, from the Windows spell checker.", .{inf.nome()})
        else
            i18n.fmt(&b, "Dicionário {s}, pelo Hunspell.", "{s} dictionary, through Hunspell.", .{inf.nome()})),
        .sem_motor => p.note(if (windows)
            i18n.tr("Esta versão do Windows não tem o corretor ortográfico (precisa do Windows 8 ou mais novo).", "This version of Windows has no spell checker (it needs Windows 8 or newer).")
        else
            i18n.tr("O Hunspell não está instalado: instale o pacote hunspell da sua distribuição.", "Hunspell isn't installed: install your distribution's hunspell package.")),
        .sem_dicionario => if (windows) {
            p.note(i18n.fmt(&b, "O Windows não tem o corretor do idioma \"{s}\": adicione o idioma em Configurações → Hora e idioma → Idioma.", "Windows has no spell checker for \"{s}\": add the language in Settings → Time & language → Language.", .{inf.lang()}));
        } else {
            const pk = ort.pacotes(inf.lang());
            var db: [400]u8 = undefined;
            const dir = fsutil.configPath(&db, dict_dir) orelse "";
            p.note(i18n.fmt(&b, "Nenhum dicionário de \"{s}\" instalado. Arch: {s} · Debian e Ubuntu: {s} · Fedora: {s}. Ou ponha os arquivos .aff e .dic em {s}.", "No \"{s}\" dictionary installed. Arch: {s} · Debian and Ubuntu: {s} · Fedora: {s}. Or put the .aff and .dic files in {s}.", .{ inf.lang(), pk.arch, pk.debian, pk.fedora, dir }));
        },
        .falhou => p.note(i18n.fmt(&b, "O dicionário {s} não abriu (arquivo estragado ou numa codificação que o app não lê).", "The {s} dictionary didn't open (a damaged file or an encoding the app doesn't read).", .{inf.nome()})),
    }
    if (pessoal.words.items.len > 0) {
        var pb: [400]u8 = undefined;
        const path = fsutil.configPath(&pb, dict_file) orelse "";
        p.note(i18n.plural(&b, pessoal.words.items.len, "{d} palavra no seu dicionário ({s}).", "{d} palavras no seu dicionário ({s}).", "{d} word in your dictionary ({s}).", "{d} words in your dictionary ({s}).", .{ pessoal.words.items.len, path }));
    }
}
