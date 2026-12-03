//! A nossa câmera, do lado da tela: o botão da barra da call (liga e desliga; apagado com o
//! porquê quando não dá), a prévia no nosso quadro (espelhada, como no Discord; desenhada
//! por ui/video_chamada.zig) e Configurações → Voz → Vídeo: qual câmera (a lista só é
//! procurada quando a pessoa abre a escolha), a resolução, os quadros por segundo, a placa
//! de vídeo e a prévia (só quando a pessoa clica: é ela que abre a câmera).
//!
//! Quem liga, desliga e mantém as opções em dia é o app (app_camera.zig); a câmera em si é
//! de net/camera_envia.zig.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const dropdown = @import("dropdown.zig");
const S = @import("settings_state.zig");
const sys = @import("../platform/sys.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const camera = @import("../platform/camera.zig");
const camera_envia = @import("../net/camera_envia.zig");
const video_envia = @import("../net/video_envia.zig");
const video_chamada = @import("video_chamada.zig");

/// Ids de `d.hit` daqui (longe dos de ui/video_chamada.zig, 0x5A3000 em diante).
const id_base: usize = 0x5A3200;
/// O `[câmera]` dos temas de terminal.
pub const id_barra: usize = id_base + 2;

// --- O botão da barra da call -----------------------------------------------------

/// Por que não dá para ligar a câmera agora (null: dá).
pub fn motivo(st: *const @import("state.zig").State) ?[]const u8 {
    if (st.voice == null) return i18n.tr("Entre numa call para ligar a câmera.", "Join a call to turn on your camera.");
    if (st.voice_status != .connected) return i18n.tr("A call ainda está conectando.", "The call is still connecting.");
    if (!camera.tem_aparelho and !camera.so_teste.load(.acquire)) return i18n.tr("Câmera não suportada neste sistema.", "Camera isn't supported on this system.");
    if (ffmpeg.known() == false) return i18n.tr("A câmera precisa do FFmpeg (Configurações → Chat → Vídeos).", "The camera needs FFmpeg (Settings → Chat → Videos).");
    if (video_envia.sem_camada.load(.acquire)) return i18n.tr("O servidor de voz não aceitou vídeo nesta call.", "The voice server didn't accept video in this call.");
    return null;
}

/// O que deu errado com a câmera ligada (null: nada).
pub fn erro() ?[]const u8 {
    return switch (camera_envia.situacao()) {
        .sem_ffmpeg => i18n.tr("A câmera precisa do FFmpeg (Configurações → Chat → Vídeos).", "The camera needs FFmpeg (Settings → Chat → Videos)."),
        .sem_codificador => i18n.tr("O FFmpeg daqui não tem codificador de H.264 nem de VP8 (instale o libx264 ou o libvpx).", "This FFmpeg has no H.264 or VP8 encoder (install libx264 or libvpx)."),
        .sem_camera => i18n.tr("Nenhuma câmera encontrada.", "No camera found."),
        .falhou_camera => i18n.tr("A câmera não abriu (outro programa usando, ou sem permissão).", "The camera didn't open (another app is using it, or no permission)."),
        .falhou_codificador => i18n.tr("O codificador de vídeo não abriu.", "The video encoder didn't open."),
        else => null,
    };
}

/// O ícone da câmera: o corpo, a lente em triângulo e, desligada, o risco.
pub fn icone(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba, ligada: bool) void {
    const u = col.u();
    c.ImDrawList_AddRectEx(dl, d.v(cx - 9, cy - 5.5), d.v(cx + 3, cy + 5.5), u, 2.5, 1.7, 0);
    c.ImDrawList_AddTriangleFilled(dl, d.v(cx + 4, cy), d.v(cx + 9, cy - 4.5), d.v(cx + 9, cy + 4.5), u);
    if (!ligada) d.line(dl, cx - 9, cy - 8, cx + 8, cy + 8, col, 1.8);
}

/// O botão da câmera na barra de ícones da call (`br` já com o fundo de quem chama).
pub fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, br: d.Rect, raio: f32) void {
    const on = ctx.st.camera;
    const porque = if (on) null else motivo(ctx.st);
    const hb = d.hit(ctx, id_base + 1, br);
    qa.mark(br, "grid-camera-button", .{});
    const k = anim.to(anim.id("grid-camera", 0), if (hb.hovered and porque == null) 1 else 0, 24);
    const falhou = on and erro() != null;
    const base = if (on and !falhou) ctx.col(.text) else ctx.col(.elevated);
    d.rect(dl, br, base.mix(ctx.col(.hover), k * 0.5), raio);
    const ink = if (porque != null) ctx.col(.muted).alpha(0.45) else if (on and !falhou) ctx.col(.bg) else if (falhou) ctx.col(.danger) else ctx.col(.muted).mix(ctx.col(.text), k);
    icone(dl, br.x + br.w / 2, br.y + br.h / 2, ink, on);
    const dica = porque orelse (if (falhou) erro().? else if (on) i18n.tr("Desligar a câmera", "Turn Off Camera") else i18n.tr("Ligar a câmera", "Turn On Camera"));
    d.tip(ctx, br, dica, hb.hovered);
    if (hb.clicked and porque == null) ctx.act(.{ .camera = .alternar });
}

/// O mesmo nos temas de terminal: `[câmera]` / `[câmera ●]`.
pub fn rotuloTty(ctx: *const d.Ctx) []const u8 {
    return if (ctx.st.camera) i18n.tr("[câmera ●]", "[camera ●]") else i18n.tr("[câmera]", "[camera]");
}

pub fn cliqueTty(ctx: *d.Ctx, clicked: bool, r: d.Rect, hovered: bool) void {
    const porque = if (ctx.st.camera) null else motivo(ctx.st);
    const dica = porque orelse (if (ctx.st.camera and erro() != null) erro().? else if (ctx.st.camera) i18n.tr("Desligar a câmera", "Turn Off Camera") else i18n.tr("Ligar a câmera", "Turn On Camera"));
    d.tip(ctx, r, dica, hovered);
    if (clicked and porque == null) ctx.act(.{ .camera = .alternar });
}

// --- Configurações → Voz → Vídeo --------------------------------------------------

/// A lista de câmeras, procurada numa thread quando a pessoa abre a escolha.
var lista: [16]camera.Item = undefined;
var n_lista: std.atomic.Value(u32) = .init(0);
/// 0 = nunca procurou, 1 = procurando, 2 = pronta.
var lista_estado: std.atomic.Value(u8) = .init(0);

fn procura(_: ?*anyopaque) callconv(.c) c_int {
    const n = camera.lista(&lista);
    n_lista.store(@intCast(n), .release);
    lista_estado.store(2, .release);
    return 0;
}

fn procurar() void {
    if (lista_estado.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null and lista_estado.cmpxchgStrong(2, 1, .acq_rel, .acquire) != null) return;
    if (c.SDL_CreateThread(procura, "cameras", null)) |th| c.SDL_DetachThread(th) else lista_estado.store(2, .release);
}

fn escolha(p: anytype, s: *S.Settings) void {
    const ctx = p.ctx;
    d.text(p.dl, p.font(.bold), 12, p.x, p.y, ctx.col(.muted), i18n.tr("CÂMERA", "CAMERA"));
    p.y += 20;
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 42 };
    const key = id_base + 10;
    const hb = d.hit(ctx, key, r);
    qa.mark(r, "camera-pick", .{});
    if (hb.clicked) {
        // Só agora procura as câmeras (abrir cada uma o tempo de pedir o nome).
        if (!dropdown.isOpen(key)) procurar();
        dropdown.toggle(key);
    }
    const aberto = dropdown.isOpen(key);
    d.rect(p.dl, r, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), ctx.th.radius);
    d.border(p.dl, r, if (hb.hovered or aberto) ctx.col(.accent).alpha(0.6) else ctx.col(.border), ctx.th.radius, 1);
    const padrao = i18n.tr("A primeira que achar", "The first one found");
    const nome = s.video_camera_nome.slice();
    _ = d.textClipped(p.dl, p.font(.medium), 15, r.x + 12, d.centerY(r, 15), ctx.col(.text), if (s.video_camera.len > 0 and nome.len > 0) nome else padrao, r.w - 44);
    icons.chevron(p.dl, r.right() - 20, r.y + 21, ctx.col(.muted).u(), if (aberto) 0 else 1);
    p.y += 52;
    const estado = lista_estado.load(.acquire);
    const n: usize = if (estado == 2) n_lista.load(.acquire) else 0;
    const row_h: f32 = 34;
    const linhas = 1 + @max(n, 1);
    if (dropdown.beginAt(ctx, key, r, p.w, row_h * @as(f32, @floatFromInt(linhas)), 0)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        // A primeira linha: a primeira que achar.
        {
            const sel = s.video_camera.len == 0;
            const ro = dd.row(row_h, sel);
            qa.mark(ro.rect, "camera-pick-opt:0", .{});
            if (ro.hit.clicked) {
                s.video_camera = .{};
                s.video_camera_nome = .{};
                dropdown.close();
            }
            _ = d.textClipped(dd.dl, p.font(if (sel) .semibold else .regular), 14, ro.rect.x + 8, d.centerY(ro.rect, 14), if (sel) ctx.col(.text) else ctx.col(.muted), padrao, ro.rect.w - 16);
        }
        if (n == 0) {
            const ro = dd.row(row_h, false);
            const t = if (estado == 2) i18n.tr("Nenhuma câmera encontrada.", "No camera found.") else i18n.tr("Procurando câmeras…", "Looking for cameras…");
            if (estado != 2) anim.every(100);
            _ = d.textClipped(dd.dl, p.font(.regular), 14, ro.rect.x + 8, d.centerY(ro.rect, 14), ctx.col(.faint), t, ro.rect.w - 16);
        }
        for (lista[0..n], 0..) |*it, i| {
            const sel = std.mem.eql(u8, s.video_camera.slice(), it.idSlice());
            const ro = dd.row(row_h, sel);
            qa.mark(ro.rect, "camera-pick-opt:{d}", .{i + 1});
            if (ro.hit.clicked) {
                s.video_camera.set(it.idSlice());
                s.video_camera_nome.set(it.nomeSlice());
                dropdown.close();
            }
            _ = d.textClipped(dd.dl, p.font(if (sel) .semibold else .regular), 14, ro.rect.x + 8, d.centerY(ro.rect, 14), if (sel) ctx.col(.text) else ctx.col(.muted), it.nomeSlice(), ro.rect.w - 16);
        }
    }
}

/// A prévia (quando ligada) num quadro 16:9, espelhada como o nosso quadro na call.
fn previa(p: anytype) void {
    const ctx = p.ctx;
    const w = @min(p.w, 420);
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = w, .h = @round(w * 9 / 16) };
    qa.mark(r, "camera-preview", .{});
    video_chamada.camera(ctx, p.dl, ctx.store.me, r, ctx.th.radius + 2);
    p.y += r.h + 12;
    if (erro()) |e| p.note(e);
}

pub fn section(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    p.heading(i18n.tr("Sua câmera", "Your camera"));
    if (sys.web) {
        p.note(i18n.tr("No navegador não há câmera.", "There's no camera in the browser."));
        return;
    }
    escolha(p, s);
    d.text(p.dl, p.font(.bold), 12, p.x, p.y, ctx.col(.muted), i18n.tr("RESOLUÇÃO", "RESOLUTION"));
    p.y += 22;
    p.segmented(&.{ "480p", "720p" }, &s.video_res);
    d.text(p.dl, p.font(.bold), 12, p.x, p.y, ctx.col(.muted), i18n.tr("QUADROS POR SEGUNDO", "FRAME RATE"));
    p.y += 22;
    p.segmented(&.{ "15", "30" }, &s.video_fps);
    p.toggle(i18n.tr("Codificar pela placa de vídeo", "Hardware encoding"), i18n.tr("Manda a câmera em H.264 pela placa de vídeo quando o FFmpeg oferece (VA-API, NVENC ou Quick Sync no Linux; Media Foundation, NVENC, Quick Sync ou AMF no Windows); senão, pelo processador (libopenh264, libx264 ou, em VP8, libvpx).", "Sends your camera as H.264 through the graphics card when FFmpeg offers it (VA-API, NVENC or Quick Sync on Linux; Media Foundation, NVENC, Quick Sync or AMF on Windows); otherwise on the CPU (libopenh264, libx264 or, as VP8, libvpx)."), &s.video_hw_encode);
    const ligada = ctx.st.camera or ctx.st.camera_previa;
    if (ctx.st.camera) {
        p.note(i18n.tr("A câmera está ligada na call. Mudar aqui vale na hora.", "Your camera is on in the call. Changes here apply right away."));
    } else if (!ctx.st.camera_previa) {
        if (p.buttonSoft(i18n.tr("Ver a prévia", "Preview"))) ctx.act(.{ .camera = .previa_abrir });
    } else if (p.buttonSoft(i18n.tr("Parar a prévia", "Stop Preview"))) ctx.act(.{ .camera = .previa_fechar });
    if (ligada) {
        previa(p);
        const nome = camera_envia.codificador();
        if (ctx.st.camera and nome.len > 0) {
            var b: [96]u8 = undefined;
            p.note(i18n.fmt(&b, "Codificando com {s}.", "Encoding with {s}.", .{nome}));
        }
    }
    if (ffmpeg.known() == false) p.note(i18n.tr("Sem FFmpeg, a câmera não manda vídeo (Configurações → Chat → Vídeos).", "Without FFmpeg, the camera can't send video (Settings → Chat → Videos)."));
    // A prévia some quando a página fecha (só dura enquanto a pessoa olha).
    previa_vista_ms = ctx.now_ms;
}

/// A última vez que a página com a prévia foi desenhada (o app fecha a prévia depois).
pub var previa_vista_ms: i64 = 0;
