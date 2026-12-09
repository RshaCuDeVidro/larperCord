//! Os sons em Configurações → Notificações: os pacotes (Suave, Clássico e 8 bits: um
//! clique troca todos os sons embutidos, com o Ouvir de cada um), a linha do som do
//! gatilho, e o pacote num arquivo só (core/pacote_sons.zig): Exportar grava um
//! .zip com o que cada som usa e os arquivos da pessoa; Importar lê um, confere cada
//! arquivo (WAV ou Ogg Opus, até 2 MB e o tempo do som) e troca os sons. O arquivo de
//! cada som escolhido à mão continua valendo por cima do pacote.
//!
//! O seletor do sistema roda numa thread dele: a resposta volta por `cuidar`, a cada quadro.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const S = @import("settings_state.zig");
const sons = @import("../core/sons.zig");
const pacote = @import("../core/pacote_sons.zig");
const arq = @import("../core/som_arquivo.zig");
const voz_audio = @import("../net/voz_audio.zig");
const settings_voz = @import("settings_voz.zig");
const pastas = @import("../platform/pastas.zig");
const PacoteSonsAcao = @import("../core/event.zig").PacoteSonsAcao;

const base_id: usize = 0x6C000;
const alloc = std.heap.c_allocator;

// --- A página ---------------------------------------------------------------------

fn nomeDoPacote(pk: sons.Pacote) []const u8 {
    return settings_voz.variantLabel(pk.variante());
}

fn descDoPacote(pk: sons.Pacote) []const u8 {
    return switch (pk) {
        .suave => i18n.tr("Corda dedilhada, macia", "A soft plucked string"),
        .classico => i18n.tr("Os bipes de antes", "The beeps from before"),
        .oito_bits => i18n.tr("Arpejos de videogame", "Video game arpeggios"),
    };
}

/// As variantes de agora (o "arquivo" sem arquivo conta como o de começo).
fn variantes(s: *const S.Settings) [sons.Event.count]sons.Variant {
    var out: [sons.Event.count]sons.Variant = undefined;
    for (std.enums.values(sons.Event), 0..) |e, i| {
        const v = sons.Variant.fromByte(S.soundVariantC(s, e));
        out[i] = if (v == .custom and S.soundFileC(s, e).len == 0) sons.padrao else v;
    }
    return out;
}

pub fn secao(p: anytype, s: *S.Settings) void {
    const ctx = p.ctx;
    p.heading(i18n.tr("Sons", "Sounds"));
    p.note(i18n.tr("Um pacote troca todos os sons de uma vez: a mensagem nova, o gatilho e os da call (página Voz). Um som com arquivo seu continua com o arquivo.", "A pack swaps every sound at once: the new message, the trigger and the call sounds (Voice page). A sound with your own file keeps the file."));
    var vs = variantes(s);
    const atual = sons.pacoteDe(&vs);
    const gap: f32 = 8;
    const todos = std.enums.values(sons.Pacote);
    const bw = (p.w - gap * @as(f32, @floatFromInt(todos.len - 1))) / @as(f32, @floatFromInt(todos.len));
    const y0 = p.y;
    for (todos, 0..) |pk, i| {
        const r: d.Rect = .{ .x = p.x + @as(f32, @floatFromInt(i)) * (bw + gap), .y = y0, .w = bw, .h = 64 };
        const play: d.Rect = .{ .x = r.right() - 40, .y = r.y + 14, .w = 36, .h = 36 };
        const hb = d.hit(ctx, base_id + i * 2, r);
        const ph = d.hit(ctx, base_id + i * 2 + 1, play);
        qa.mark(r, "pacote-sons:{s}", .{@tagName(pk)});
        qa.mark(play, "pacote-ouvir:{s}", .{@tagName(pk)});
        const sel = atual == pk;
        const k = anim.to(anim.id("pacote-sons", i), if (sel) 1 else if (hb.hovered) 0.4 else 0, 20);
        d.rect(p.dl, r, ctx.col(.rail).alpha(0.6).mix(ctx.col(.accent).alpha(0.22), k), ctx.th.radius + 2);
        d.border(p.dl, r, if (sel) ctx.col(.accent) else ctx.col(.border), ctx.th.radius + 2, if (sel) 2 else 1);
        const tw = r.w - 56;
        _ = d.textClipped(p.dl, p.font(.semibold), 15, r.x + 12, r.y + 12, if (sel) ctx.col(.text) else ctx.col(.muted), nomeDoPacote(pk), tw);
        _ = d.textClipped(p.dl, p.font(.regular), 12.5, r.x + 12, r.y + 36, ctx.col(.faint), descDoPacote(pk), tw);
        // Ouvir: a mensagem nova no timbre do pacote, sem escolher.
        const pk_hover = anim.to(anim.id("pacote-ouvir", i), if (ph.hovered) 1 else 0, 20);
        d.circle(p.dl, play.x + 18, play.y + 18, 15, ctx.col(.accent).mix(d.Rgba.white, 0.1 * pk_hover));
        const cx = play.x + 18;
        const cy = play.y + 18;
        c.ImDrawList_AddTriangleFilled(p.dl, d.v(cx - 4, cy - 6), d.v(cx - 4, cy + 6), d.v(cx + 6, cy), ctx.col(.accent_text).u());
        d.tip(ctx, play, i18n.tr("Ouvir", "Preview"), ph.hovered);
        if (ph.clicked) {
            voz_audio.previewVariant(.message, pk.variante());
        } else if (hb.clicked and !sel) {
            sons.aplicarPacote(&vs, pk);
            for (std.enums.values(sons.Event), 0..) |e, j| {
                // O "arquivo" sem arquivo continua como estava (ele já toca o de começo).
                const antes = sons.Variant.fromByte(S.soundVariantC(s, e));
                if (antes == .custom) continue;
                S.soundVariant(s, e).* = @backingInt(vs[j]);
            }
            voz_audio.apply(s);
            voz_audio.previewVariant(.message, pk.variante());
            ctx.act(.save_settings);
        }
    }
    p.y = y0 + 76;
    if (atual == null) p.note(i18n.tr("Misturado: cada som com o que foi escolhido para ele (as linhas abaixo e a página Voz).", "Mixed: each sound with what was chosen for it (the rows below and the Voice page)."));
    p.y += 4;
    // A mensagem nova fica lá em cima, com a chave dela; aqui, o som dos gatilhos.
    settings_voz.soundRow(p, s, .trigger);
    if (p.buttonSoft(i18n.tr("Exportar pacote…", "Export pack…"))) ctx.act(.{ .pacote_sons = .exportar });
    p.sameLine();
    if (p.buttonSoft(i18n.tr("Importar pacote…", "Import pack…"))) ctx.act(.{ .pacote_sons = .importar });
    p.note(i18n.tr("Um .zip com o que cada som usa e os seus arquivos de som, para levar para outro computador ou passar para alguém.", "A .zip with what each sound uses and your sound files, to take to another computer or share with someone."));
}

// --- O seletor do sistema ---------------------------------------------------------

var lock: ?*c.SDL_Mutex = null;
var resp_buf: [1100]u8 = undefined;
var resp_len: usize = 0;
var resp: enum { nada, caminho, cancelado } = .nada;
var pedido: PacoteSonsAcao = .importar;
var aberto: std.atomic.Value(bool) = .init(false);
/// Fora da pilha: o seletor lê os filtros e o lugar na thread dele, depois daqui.
const filtros_zip = [_]c.SDL_DialogFileFilter{.{ .name = "ZIP", .pattern = "zip" }};
var lugar: [900:0]u8 = undefined;

/// O app abre o seletor (Action.pacote_sons). No QA, nada abre.
pub fn dialogo(window: ?*c.SDL_Window, k: PacoteSonsAcao, qa_mode: bool) void {
    if (qa_mode or aberto.load(.acquire)) return;
    if (lock == null) lock = c.SDL_CreateMutex();
    if (lock == null) return;
    pedido = k;
    aberto.store(true, .release);
    switch (k) {
        .importar => c.SDL_ShowOpenFileDialog(responder, null, window, &filtros_zip, filtros_zip.len, null, false),
        .exportar => {
            // Começa na Downloads, com um nome pronto.
            var db: [600]u8 = undefined;
            const loc: ?[*:0]const u8 = if (pastas.downloads(&db)) |dir| (if (std.fmt.bufPrintSentinel(&lugar, "{s}/larpercord-sons.zip", .{dir}, 0)) |z| z.ptr else |_| null) else null;
            c.SDL_ShowSaveFileDialog(responder, null, window, &filtros_zip, filtros_zip.len, loc);
        },
    }
}

fn responder(_: ?*anyopaque, list: [*c]const [*c]const u8, _: c_int) callconv(.c) void {
    if (lock) |l| {
        c.SDL_LockMutex(l);
        if (list != null and list[0] != null) {
            const p = std.mem.span(list[0]);
            resp_len = @min(p.len, resp_buf.len);
            @memcpy(resp_buf[0..resp_len], p[0..resp_len]);
            resp = .caminho;
        } else resp = .cancelado;
        c.SDL_UnlockMutex(l);
    }
    aberto.store(false, .release);
    @import("exportar.zig").wakeUi();
}

/// A cada quadro: a resposta do seletor.
pub fn cuidar(ctx: *d.Ctx) void {
    const l = lock orelse return;
    var pb: [1104]u8 = undefined;
    c.SDL_LockMutex(l);
    const r = resp;
    const n = resp_len;
    if (r == .caminho) @memcpy(pb[0..n], resp_buf[0..n]);
    resp = .nada;
    c.SDL_UnlockMutex(l);
    if (r != .caminho) return;
    switch (pedido) {
        .importar => importar(ctx, pb[0..n]),
        .exportar => {
            // Sem extensão (o seletor deixa digitar só o nome): .zip.
            const base = pb[0..n][if (std.mem.lastIndexOfAny(u8, pb[0..n], "/\\")) |k| k + 1 else 0..];
            const ext = std.mem.endsWith(u8, base, ".zip") or std.mem.endsWith(u8, base, ".ZIP");
            if (!ext) {
                @memcpy(pb[n..][0..4], ".zip");
                exportar(ctx, pb[0 .. n + 4]);
            } else exportar(ctx, pb[0..n]);
        },
    }
}

fn exportar(ctx: *d.Ctx, path: []const u8) void {
    const s = &ctx.st.settings;
    var p: pacote.Pacote = .{ .nome = "larperCord" };
    var dados: [sons.Event.count]?[]u8 = @splat(null);
    defer for (dados) |x| if (x) |b| alloc.free(b);
    var faltou: usize = 0;
    for (std.enums.values(sons.Event), 0..) |e, i| {
        const v = sons.Variant.fromByte(S.soundVariantC(s, e));
        var som: pacote.Som = .{ .variante = v, .volume = S.soundVolumeC(s, e) };
        if (v == .custom) {
            const file = S.soundFileC(s, e).slice();
            if (file.len > 0) dados[i] = voz_audio.bytesDaCopia(alloc, file);
            if (dados[i]) |b| som.dados = b else {
                // O arquivo sumiu da pasta: vai como o de começo (que é o que toca).
                som.variante = sons.padrao;
                if (file.len > 0) faltou += 1;
            }
        }
        p.sons[i] = som;
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    pacote.escrever(alloc, &out, p) catch {
        ctx.st.showToast(ctx.now_ms, true, "não deu para montar o pacote de sons", "couldn't build the sound pack", .{});
        return;
    };
    const z = alloc.dupeSentinel(u8, path, 0) catch return;
    defer alloc.free(z);
    if (!c.SDL_SaveFile(z.ptr, out.items.ptr, out.items.len)) {
        ctx.st.showToast(ctx.now_ms, true, "não deu para gravar o pacote: {s}", "couldn't save the pack: {s}", .{baseName(path)});
        return;
    }
    if (faltou > 0)
        ctx.st.showToast(ctx.now_ms, true, "pacote exportado, mas {d} arquivo(s) de som não estavam na pasta", "pack exported, but {d} sound file(s) weren't in the folder", .{faltou})
    else
        ctx.st.showToast(ctx.now_ms, false, "pacote de sons exportado: {s}", "sound pack exported: {s}", .{baseName(path)});
}

fn importar(ctx: *d.Ctx, path: []const u8) void {
    const s = &ctx.st.settings;
    const z = alloc.dupeSentinel(u8, path, 0) catch return;
    defer alloc.free(z);
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(z.ptr, &info) or info.type != c.SDL_PATHTYPE_FILE) {
        ctx.st.showToast(ctx.now_ms, true, "não consegui abrir esse arquivo", "couldn't open that file", .{});
        return;
    }
    if (info.size > pacote.max_pacote) {
        ctx.st.showToast(ctx.now_ms, true, "o pacote passa de {d} MB", "the pack is over {d} MB", .{pacote.max_pacote / (1024 * 1024)});
        return;
    }
    var size: usize = 0;
    const raw = c.SDL_LoadFile(z.ptr, &size) orelse {
        ctx.st.showToast(ctx.now_ms, true, "não consegui ler o arquivo", "couldn't read the file", .{});
        return;
    };
    defer c.SDL_free(raw);
    const bytes = @as([*]const u8, @ptrCast(raw))[0..size];
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const pk = pacote.ler(arena.allocator(), bytes, arq.max_bytes) catch |err| {
        switch (err) {
            error.NaoZip => ctx.st.showToast(ctx.now_ms, true, "não é um .zip que o app abra", "not a .zip the app can open", .{}),
            error.SemManifesto => ctx.st.showToast(ctx.now_ms, true, "esse .zip não é um pacote de sons do larperCord", "that .zip isn't a larperCord sound pack", .{}),
            error.Versao => ctx.st.showToast(ctx.now_ms, true, "o pacote é de uma versão mais nova do app", "the pack is from a newer version of the app", .{}),
            error.Faltando => ctx.st.showToast(ctx.now_ms, true, "falta um arquivo no pacote, ou ele está estragado", "a file is missing from the pack, or it's damaged", .{}),
            error.Grande => ctx.st.showToast(ctx.now_ms, true, "um som do pacote passa de 2 MB", "a sound in the pack is over 2 MB", .{}),
            error.OutOfMemory => ctx.st.showToast(ctx.now_ms, true, "sem memória para abrir o pacote", "out of memory opening the pack", .{}),
        }
        return;
    };
    var trocados: usize = 0;
    var recusados: usize = 0;
    for (std.enums.values(sons.Event), 0..) |e, i| {
        const som = pk.sons[i] orelse continue;
        if (som.variante == .custom) {
            var name: S.Text = .{};
            voz_audio.importBytes(e, som.dados, som.arquivo, S.soundFileC(s, e).slice(), &name) catch {
                recusados += 1;
                continue;
            };
            S.soundFile(s, e).* = name;
        }
        S.soundVariant(s, e).* = @backingInt(som.variante);
        S.soundVolume(s, e).* = som.volume;
        trocados += 1;
    }
    voz_audio.apply(s);
    ctx.act(.save_settings);
    const nome = if (pk.nome.len > 0) pk.nome else baseName(path);
    if (recusados > 0)
        ctx.st.showToast(ctx.now_ms, true, "pacote \"{s}\": {d} sons trocados, {d} arquivos recusados", "pack \"{s}\": {d} sounds changed, {d} files refused", .{ nome, trocados, recusados })
    else
        ctx.st.showToast(ctx.now_ms, false, "pacote \"{s}\": {d} sons trocados", "pack \"{s}\": {d} sounds changed", .{ nome, trocados });
}

fn baseName(path: []const u8) []const u8 {
    return path[if (std.mem.lastIndexOfAny(u8, path, "/\\")) |k| k + 1 else 0..];
}
