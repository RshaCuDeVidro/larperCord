//! Detecção do Spotify local: o que está tocando nele vira a faixa para a
//! presença (net/spotify_presenca.zig). Thread própria (SDL, a interface não
//! bloqueia) que olha o Spotify de 3 s em 3 s, dormindo num semáforo entre uma
//! olhada e outra (desligar acorda e encerra na hora, sem a interface esperar), e
//! só entrega quando muda: faixa nova, tocar↔pausar ou a detecção sumir, acordando
//! a interface. Não é Rich Presence nenhum: a atividade sai daqui mesmo, sem
//! aplicação.
//!
//! Linux: o Spotify fala MPRIS (org.mpris.MediaPlayer2) pelo D-Bus, pela libdbus-1
//! aberta na hora (platform/dbus.zig, a mesma das notificações). Só os players do
//! Spotify contam (o app oficial, o spotifyd, o spotify-player e o ncspot): o vídeo
//! do navegador não vira "Ouvindo Spotify". O nome do player no barramento fica
//! guardado entre uma olhada e outra (o ListNames só quando ele some).
//! Windows: a janela do Spotify tem o título "Artista - Título" (vale até
//! fechada na bandeja); parado, ele vira só "Spotify" (e anúncio não entra),
//! o que a própria comparação descarta. Só uma janela com título de faixa faz
//! abrir o processo dela para ver se é o Spotify.
//!
//! A parte pura (título da janela, Metadata do MPRIS, mudança, a atividade)
//! fica fora das chamadas de sistema, testada sem D-Bus nem janela.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");
const dbus = @import("dbus.zig");
const proto = @import("../net/rpc_proto.zig");

const windows = sys.windows;
const alloc = std.heap.c_allocator;

/// De quanto em quanto tempo a detecção olha o Spotify.
const poll_ms: i32 = 3000;

/// Uma faixa tocando (ou pausada) no Spotify.
pub const Track = struct {
    title: proto.Text = .{},
    artist: proto.Text = .{},
    playing: bool = true,
    /// Onde a faixa está, no momento da detecção (para o cronômetro).
    position_ms: i64 = 0,
};

/// Mudou a faixa, o tocar↔pausar ou apareceu/someu? A posição sozinha não
/// conta: o cronômetro do Discord anda sozinho depois de mandar.
pub fn changed(a: ?Track, b: ?Track) bool {
    const x = a orelse return b != null;
    const y = b orelse return true;
    return !std.mem.eql(u8, x.title.slice(), y.title.slice()) or
        !std.mem.eql(u8, x.artist.slice(), y.artist.slice()) or
        x.playing != y.playing;
}

/// O título da janela do Windows ("Artista - Título") vira faixa. O que não
/// é faixa (parado é só "Spotify", anúncio é "Advertisement") não vira nada.
pub fn parseTitle(out: *Track, title: []const u8) bool {
    for ([_][]const u8{ "", "Spotify", "Spotify Premium", "Spotify Free", "Advertisement" }) |skip| {
        if (std.mem.eql(u8, title, skip)) return false;
    }
    // O artista vem primeiro; o título é o resto ("Título - Ao Vivo" fica
    // todo no título). O separador vale o primeiro " - ".
    const sep = std.mem.indexOf(u8, title, " - ") orelse return false;
    const artist = std.mem.trim(u8, title[0..sep], " \t");
    const name = std.mem.trim(u8, title[sep + 3 ..], " \t");
    if (artist.len == 0 or name.len == 0) return false;
    out.title.set(name, proto.max_text);
    out.artist.set(artist, proto.max_text);
    out.playing = true;
    out.position_ms = 0;
    return true;
}

/// O Metadata do MPRIS (título, artista, duração e posição, em µs) vira faixa.
pub fn fromMetadata(out: *Track, playing: bool, title: []const u8, artist: []const u8, length_us: i64, position_us: i64) bool {
    if (title.len == 0) return false;
    var pos = @divTrunc(if (position_us > 0) position_us else 0, 1000);
    if (length_us > 0) pos = @min(pos, @divTrunc(length_us, 1000));
    out.title.set(title, proto.max_text);
    out.artist.set(artist, proto.max_text);
    out.playing = playing;
    out.position_ms = pos;
    return true;
}

/// A faixa como atividade nossa (Listening to Spotify): o nome é o que o
/// gateway manda sem application_id (app 0, net/rpc_proto.zig).
pub fn buildActivity(t: *const Track, now_ms: i64, act: *proto.Activity) void {
    act.* = .{ .kind = 2 };
    act.name.set("Spotify", proto.max_text);
    act.details.set(t.title.slice(), proto.max_text);
    act.state.set(t.artist.slice(), proto.max_text);
    // Como no Rich Presence: texto de menos de 2 caracteres o Discord recusa.
    if ((std.unicode.utf8CountCodepoints(act.details.slice()) catch 0) < 2) act.details.len = 0;
    if ((std.unicode.utf8CountCodepoints(act.state.slice()) catch 0) < 2) act.state.len = 0;
    // Tocando, o cronômetro vem de trás (o que já andou da faixa); pausada,
    // sem cronômetro (a posição congelada ia parecer errada depois).
    const pos = if (t.position_ms > 0) t.position_ms else 0;
    act.start_ms = if (t.playing) now_ms - pos else 0;
}

/// Um player do Spotify no barramento? "org.mpris.MediaPlayer2.spotify" (o app
/// oficial, às vezes com ".instance…"), "…spotifyd", "…spotify_player", "…ncspot".
pub fn isSpotifyBus(name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, mpris_prefix)) return false;
    const rest = name[mpris_prefix.len..];
    const id = rest[0 .. std.mem.indexOfScalar(u8, rest, '.') orelse rest.len];
    return std.ascii.startsWithIgnoreCase(id, "spotify") or std.ascii.eqlIgnoreCase(id, "ncspot");
}

// --- Thread e entrega ------------------------------------------------------------

pub const Wake = struct { ctx: *anyopaque, f: *const fn (*anyopaque) void };

/// A vez de agora: uma thread de antes (desligou e ligou de novo) vê que mudou e
/// sai sem entregar nada.
var gen = std.atomic.Value(u32).init(0);
/// A interface ligou a detecção (só ela mexe).
var on = false;
/// Onde a thread dorme entre uma olhada e outra; desligar acorda.
var sleep_sem: ?*c.SDL_Semaphore = null;
var wake_cb: ?Wake = null;

// Caixa de saída para a interface: só a mais nova importa.
var out_mutex: ?*c.SDL_Mutex = null;
var out_ready: std.atomic.Value(bool) = .init(false);
var out_value: ?Track = null;

pub fn running() bool {
    return on;
}

/// Começa a detecção (já rodando, continua: true). `wake`: a thread acorda a
/// interface quando tem faixa nova (ela pode estar dormindo, até na bandeja).
pub fn start(wake: Wake) bool {
    if (on) return true;
    out_mutex = out_mutex orelse c.SDL_CreateMutex() orelse return false;
    sleep_sem = sleep_sem orelse c.SDL_CreateSemaphore(0) orelse return false;
    wake_cb = wake;
    const mine = gen.fetchAdd(1, .acq_rel) +% 1;
    // A vez vai como o ponteiro do argumento (começa em 1: nunca é nulo).
    const t = c.SDL_CreateThread(threadMain, "spotify", @as(?*anyopaque, @ptrFromInt(@as(usize, mine)))) orelse return false;
    c.SDL_DetachThread(t);
    on = true;
    return true;
}

/// Para a detecção sem esperar a thread: ela acorda, vê que não é mais a vez dela
/// e sai (uma pergunta ao D-Bus no meio leva no máximo meio segundo).
pub fn stop() void {
    if (!on) return;
    on = false;
    _ = gen.fetchAdd(1, .acq_rel);
    if (sleep_sem) |sm| c.SDL_SignalSemaphore(sm);
    // O que não foi entregue fica para trás: quem desliga já manda limpar.
    var resto: ?Track = null;
    _ = take(&resto);
}

/// Detecção nova desde a última leva (null = o Spotify sumiu). true = mudou.
pub fn take(out: *?Track) bool {
    if (!out_ready.load(.acquire)) return false;
    const m = out_mutex orelse return false;
    c.SDL_LockMutex(m);
    defer c.SDL_UnlockMutex(m);
    out_ready.store(false, .release);
    out.* = out_value;
    out_value = null;
    return true;
}

fn put(next: ?Track) void {
    const m = out_mutex orelse return;
    c.SDL_LockMutex(m);
    out_value = next;
    out_ready.store(true, .release);
    c.SDL_UnlockMutex(m);
}

/// Da thread: entrega se ainda é a vez dela, e acorda a interface.
fn deliver(mine: u32, next: ?Track) void {
    if (gen.load(.acquire) != mine) return;
    put(next);
    if (wake_cb) |w| w.f(w.ctx);
}

/// O que a injeção do QA viu por último (o mesmo portão da thread).
var qa_current: ?Track = null;

/// Cola de QA: a detecção "viu" esta faixa (ou nenhuma), sem thread. No QA
/// quem manda é a injeção: o Spotify de quem testa não entra no caminho.
/// Pelo mesmo portão da detecção: só o que muda é entregue.
pub fn qaInject(t: ?Track) void {
    out_mutex = out_mutex orelse c.SDL_CreateMutex() orelse return;
    if (changed(qa_current, t)) {
        qa_current = t;
        put(t);
    }
}

fn threadMain(arg: ?*anyopaque) callconv(.c) c_int {
    const mine: u32 = @truncate(@intFromPtr(arg orelse return 0));
    var looker: Looker = .{};
    defer looker.deinit();
    var current: ?Track = null;
    while (gen.load(.acquire) == mine) {
        var t: Track = .{};
        const next: ?Track = if (looker.look(&t)) t else null;
        if (changed(current, next)) {
            current = next;
            deliver(mine, next);
        }
        const sm = sleep_sem orelse break;
        _ = c.SDL_WaitSemaphoreTimeout(sm, poll_ms);
    }
    return 0;
}

/// O que a thread guarda entre uma olhada e outra.
const Looker = struct {
    /// Linux: a conexão com o barramento da sessão e o nome do player.
    conn: ?*dbus.Conn = null,
    name_buf: [128]u8 = undefined,
    name_len: usize = 0,
    /// Windows: o processo do Spotify da última vez.
    pid: u32 = 0,

    fn deinit(l: *Looker) void {
        if (comptime windows) return;
        if (l.conn) |cn| {
            dbus.d.dbus_connection_close(cn);
            dbus.d.dbus_connection_unref(cn);
            l.conn = null;
        }
    }

    fn look(l: *Looker, out: *Track) bool {
        if (comptime windows) return detectWindows(out, &l.pid);
        return l.detectLinux(out);
    }

    // --- Linux: o Spotify falando MPRIS no D-Bus -----------------------------------

    fn ensureConn(l: *Looker) ?*dbus.Conn {
        const d = &dbus.d;
        if (l.conn) |cn| {
            if (d.dbus_connection_get_is_connected(cn) != 0) return cn;
            l.deinit();
        }
        var err: dbus.Err = undefined;
        d.dbus_error_init(&err);
        defer d.dbus_error_free(&err);
        const cn = d.dbus_bus_get_private(dbus.bus_session, &err) orelse return null;
        // Por padrão a libdbus derruba o processo quando a conexão cai; aqui quem
        // sai é a olhada, e a próxima refaz a conexão.
        d.dbus_connection_set_exit_on_disconnect(cn, 0);
        l.conn = cn;
        return cn;
    }

    /// O que a detecção vê no Linux: um player do Spotify tocando ou pausado.
    fn detectLinux(l: *Looker, out: *Track) bool {
        if (!dbus.load()) return false;
        const cn = l.ensureConn() orelse return false;
        if (l.name_len == 0) {
            const n = spotifyName(cn, &l.name_buf) orelse return false;
            l.name_len = n.len;
        }
        const name = l.name_buf[0..l.name_len :0];
        if (readPlayer(cn, name, out)) return true;
        // Saiu do barramento (fechou): da próxima vez procura de novo.
        l.name_len = 0;
        return false;
    }
};

/// Os campos de um player: PlaybackStatus, Metadata (xesam:title, o primeiro de
/// xesam:artist e mpris:length) e Position, em µs.
fn readPlayer(cn: *dbus.Conn, name: [:0]const u8, out: *Track) bool {
    const d = &dbus.d;
    // Sem resposta do Metadata o player sumiu (ou não é um player de verdade).
    const meta = getProp(cn, name, "Metadata") orelse return false;
    defer d.dbus_message_unref(meta);

    // Estado de reprodução: "Playing" toca, o resto (Paused, Stopped) não.
    var playing = true;
    if (getProp(cn, name, "PlaybackStatus")) |m| {
        defer d.dbus_message_unref(m);
        var v: dbus.Iter = undefined;
        if (variantIter(m, &v)) |vi| if (basicString(vi)) |st| {
            playing = std.mem.eql(u8, std.mem.span(st), "Playing");
        };
    }

    var title: []const u8 = "";
    var artist: []const u8 = "";
    var length_us: i64 = 0;
    var mv: dbus.Iter = undefined;
    const mi = variantIter(meta, &mv) orelse return false;
    if (d.dbus_message_iter_get_arg_type(mi) != 'a') return false;
    var arr: dbus.Iter = undefined;
    d.dbus_message_iter_recurse(mi, &arr);
    while (d.dbus_message_iter_get_arg_type(&arr) == 'e') {
        var entry: dbus.Iter = undefined;
        d.dbus_message_iter_recurse(&arr, &entry);
        if (basicString(&entry)) |kp| {
            _ = d.dbus_message_iter_next(&entry);
            var val: dbus.Iter = undefined;
            d.dbus_message_iter_recurse(&entry, &val);
            const key = std.mem.span(kp);
            if (std.mem.eql(u8, key, "xesam:title")) {
                if (basicString(&val)) |x| title = std.mem.span(x);
            } else if (std.mem.eql(u8, key, "xesam:artist")) {
                // Array de artistas: o primeiro já basta.
                if (d.dbus_message_iter_get_arg_type(&val) == 'a') {
                    var li: dbus.Iter = undefined;
                    d.dbus_message_iter_recurse(&val, &li);
                    if (basicString(&li)) |x| artist = std.mem.span(x);
                }
            } else if (std.mem.eql(u8, key, "mpris:length")) {
                if (basicI64(&val)) |x| length_us = x;
            }
        }
        _ = d.dbus_message_iter_next(&arr);
    }
    // Aberto sem faixa nenhuma: nada a mostrar (mas o player continua lá).
    if (title.len == 0) return false;

    // Posição (µs): falta (player sem a propriedade), fica em 0.
    var pos_us: i64 = 0;
    if (getProp(cn, name, "Position")) |m| {
        defer d.dbus_message_unref(m);
        var v: dbus.Iter = undefined;
        if (variantIter(m, &v)) |vi| if (basicI64(vi)) |x| {
            pos_us = x;
        };
    }
    return fromMetadata(out, playing, title, artist, length_us, pos_us);
}

const dbus_name = "org.freedesktop.DBus";
const player_path = "/org/mpris/MediaPlayer2";
const player_iface = "org.mpris.MediaPlayer2.Player";
const props_iface = "org.freedesktop.DBus.Properties";
const mpris_prefix = "org.mpris.MediaPlayer2.";

/// Uma chamada com resposta (bloqueia até ela ou o prazo).
fn call(cn: *dbus.Conn, msg: *dbus.Msg) ?*dbus.Msg {
    const d = &dbus.d;
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    return d.dbus_connection_send_with_reply_and_block(cn, msg, 500, &err);
}

/// O nome do player do Spotify no barramento, copiado para `buf`.
fn spotifyName(cn: *dbus.Conn, buf: []u8) ?[:0]const u8 {
    const d = &dbus.d;
    const msg = d.dbus_message_new_method_call(dbus_name, "/", dbus_name, "ListNames") orelse return null;
    defer d.dbus_message_unref(msg);
    const reply = call(cn, msg) orelse return null;
    defer d.dbus_message_unref(reply);
    var it: dbus.Iter = undefined;
    if (d.dbus_message_iter_init(reply, &it) == 0) return null;
    if (d.dbus_message_iter_get_arg_type(&it) != 'a') return null;
    var sub: dbus.Iter = undefined;
    d.dbus_message_iter_recurse(&it, &sub);
    while (d.dbus_message_iter_get_arg_type(&sub) == 's') {
        var p: [*:0]const u8 = undefined;
        d.dbus_message_iter_get_basic(&sub, @ptrCast(&p));
        const s = std.mem.span(p);
        if (isSpotifyBus(s)) return std.fmt.bufPrintSentinel(buf, "{s}", .{s}, 0) catch null;
        _ = d.dbus_message_iter_next(&sub);
    }
    return null;
}

/// Propriedade do player como resposta (o corpo é a variante pedida).
fn getProp(cn: *dbus.Conn, dest: [:0]const u8, prop: [*:0]const u8) ?*dbus.Msg {
    const d = &dbus.d;
    const msg = d.dbus_message_new_method_call(dest.ptr, player_path, props_iface, "Get") orelse return null;
    defer d.dbus_message_unref(msg);
    var it: dbus.Iter = undefined;
    d.dbus_message_iter_init_append(msg, &it);
    var iface: [*:0]const u8 = player_iface;
    if (d.dbus_message_iter_append_basic(&it, 's', @ptrCast(&iface)) == 0) return null;
    var p: [*:0]const u8 = prop;
    if (d.dbus_message_iter_append_basic(&it, 's', @ptrCast(&p)) == 0) return null;
    return call(cn, msg);
}

/// O iterador dentro da variante da resposta (o primeiro tipo real).
fn variantIter(reply: *dbus.Msg, v: *dbus.Iter) ?*dbus.Iter {
    const d = &dbus.d;
    var it: dbus.Iter = undefined;
    if (d.dbus_message_iter_init(reply, &it) == 0) return null;
    if (d.dbus_message_iter_get_arg_type(&it) != 'v') return null;
    d.dbus_message_iter_recurse(&it, v);
    return v;
}

fn basicString(it: *dbus.Iter) ?[*:0]const u8 {
    const d = &dbus.d;
    if (d.dbus_message_iter_get_arg_type(it) != 's') return null;
    var p: [*:0]const u8 = undefined;
    d.dbus_message_iter_get_basic(it, @ptrCast(&p));
    return p;
}

fn basicI64(it: *dbus.Iter) ?i64 {
    const d = &dbus.d;
    if (d.dbus_message_iter_get_arg_type(it) != 'x') return null;
    var x: i64 = undefined;
    d.dbus_message_iter_get_basic(it, @ptrCast(&x));
    return x;
}

// --- Windows: a janela do Spotify ------------------------------------------------

const ProcessWin = struct {
    out: *Track,
    /// O processo do Spotify da última vez (0 = não se sabe): não abre de novo.
    pid: *u32,
    found: bool = false,
};

fn detectWindows(out: *Track, pid: *u32) bool {
    var w = ProcessWin{ .out = out, .pid = pid };
    _ = c.EnumWindows(windowProc, @intCast(@intFromPtr(&w)));
    // Sem o Spotify desta vez: o número do processo pode ir para outro programa.
    if (!w.found) pid.* = 0;
    return w.found;
}

fn windowProc(hwnd: c.HWND, lparam: c.LPARAM) callconv(.c) c_int {
    const w: *ProcessWin = @ptrFromInt(@as(usize, @intCast(lparam)));
    if (w.found) return 0;
    // A janela nem precisa estar aberta: fechada na bandeja, o título segue
    // mudando enquanto toca ("Spotify Premium" parado não vira faixa).
    var len: c_int = c.GetWindowTextLengthW(hwnd);
    if (len <= 0) return 1;
    var wbuf: [512]u16 = undefined;
    if (len > wbuf.len - 1) len = wbuf.len - 1;
    const got = c.GetWindowTextW(hwnd, &wbuf, len + 1);
    if (got <= 0) return 1;
    var ubuf: [1024]u8 = undefined;
    const title = utf16To8(&ubuf, wbuf[0..@intCast(got)]) orelse return 1;
    // Só um título com cara de faixa faz valer a pena abrir o processo da janela.
    var t: Track = .{};
    if (!parseTitle(&t, title)) return 1;
    var pid: c.DWORD = 0;
    _ = c.GetWindowThreadProcessId(hwnd, &pid);
    if (pid == 0) return 1;
    const id: u32 = @intCast(pid);
    if (id != w.pid.* and !spotifyProcess(pid)) return 1;
    w.pid.* = id;
    w.out.* = t;
    w.found = true;
    return 0;
}

/// O processo da janela é o Spotify? (Vale o exe dele mesmo, não um navegador.)
fn spotifyProcess(pid: c.DWORD) bool {
    // 0x1000 = PROCESS_QUERY_LIMITED_INFORMATION.
    const h = c.OpenProcess(0x1000, 0, pid) orelse return false;
    defer _ = c.CloseHandle(h);
    var buf: [1024]u16 = undefined;
    var size: c.DWORD = buf.len;
    if (c.QueryFullProcessImageNameW(h, 0, &buf, &size) == 0) return false;
    const path = std.mem.sliceTo(buf[0..size], 0);
    const base = std.mem.lastIndexOfScalar(u16, path, '\\') orelse return false;
    const name = path[base + 1 ..];
    if (name.len != "spotify.exe".len) return false;
    for (name, "spotify.exe") |ch, want| {
        const lower = std.ascii.toLower(std.math.cast(u8, ch) orelse return false);
        if (lower != want) return false;
    }
    return true;
}

/// UTF-16 do Windows vira UTF-8 (o que a faixa tem de texto).
fn utf16To8(buf: []u8, s: []const u16) ?[]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and s[i] != 0) {
        var ch: u32 = s[i];
        i += 1;
        if (ch >= 0xD800 and ch < 0xDC00) {
            if (i >= s.len or s[i] < 0xDC00 or s[i] >= 0xE000) return null;
            ch = 0x10000 + ((ch - 0xD800) << 10) + (s[i] - 0xDC00);
            i += 1;
        } else if (ch >= 0xDC00 and ch < 0xE000) return null;
        const m = std.unicode.utf8Encode(@intCast(ch), buf[n..]) catch return null;
        n += m;
    }
    return buf[0..n];
}

// --- Testes -----------------------------------------------------------------------

const testing = std.testing;
const ta = testing.allocator;

fn track(title: []const u8, artist: []const u8, playing: bool, position_ms: i64) Track {
    var t: Track = .{};
    t.title.set(title, proto.max_text);
    t.artist.set(artist, proto.max_text);
    t.playing = playing;
    t.position_ms = position_ms;
    return t;
}

test "título da janela do Windows: artista e faixa" {
    var t: Track = .{};
    try testing.expect(parseTitle(&t, "Artista de Teste - Musica de Teste"));
    try testing.expectEqualStrings("Musica de Teste", t.title.slice());
    try testing.expectEqualStrings("Artista de Teste", t.artist.slice());
    try testing.expect(t.playing);
    try testing.expectEqual(@as(i64, 0), t.position_ms);
    // Vários artistas ficam inteiros no artista; o título pode ter " - ".
    try testing.expect(parseTitle(&t, "Um, Dois e Três - Nome da Música - Ao Vivo"));
    try testing.expectEqualStrings("Nome da Música - Ao Vivo", t.title.slice());
    try testing.expectEqualStrings("Um, Dois e Três", t.artist.slice());
}

test "títulos que não são faixa ficam de fora" {
    var t: Track = .{};
    for ([_][]const u8{ "", "Spotify", "Spotify Premium", "Spotify Free", "Advertisement", "sem separador" }) |title| {
        try testing.expect(!parseTitle(&t, title));
    }
}

test "Metadata do MPRIS vira faixa, com pausa e posição no lugar" {
    var t: Track = .{};
    // 30 s tocando numa faixa de 3 min.
    try testing.expect(fromMetadata(&t, true, "Fase 3", "Artista", 180_000_000, 30_000_000));
    try testing.expectEqualStrings("Fase 3", t.title.slice());
    try testing.expectEqualStrings("Artista", t.artist.slice());
    try testing.expect(t.playing);
    try testing.expectEqual(@as(i64, 30_000), t.position_ms);
    // Pausada depois do fim da faixa: a posição fica na duração.
    try testing.expect(fromMetadata(&t, false, "Fase 3", "Artista", 180_000_000, 999_000_000));
    try testing.expect(!t.playing);
    try testing.expectEqual(@as(i64, 180_000), t.position_ms);
    // Artista vazio vale; sem título, não é faixa.
    try testing.expect(fromMetadata(&t, true, "Solo", "", 0, 0));
    try testing.expectEqualStrings("", t.artist.slice());
    try testing.expect(!fromMetadata(&t, true, "", "Artista", 0, 0));
}

test "mudança: faixa e tocar↔pausar contam, a posição sozinha não" {
    const a = track("Fase 3", "Artista", true, 30_000);
    try testing.expect(!changed(a, a));
    try testing.expect(changed(a, track("Fase 4", "Artista", true, 30_000)));
    try testing.expect(changed(a, track("Fase 3", "Outro", true, 30_000)));
    try testing.expect(changed(a, track("Fase 3", "Artista", false, 30_000)));
    // A posição andou sozinha (o Spotify continua tocando): nada muda.
    try testing.expect(!changed(a, track("Fase 3", "Artista", true, 45_000)));
    // Aparecer e sumir contam.
    try testing.expect(changed(null, a));
    try testing.expect(changed(a, null));
    try testing.expect(!changed(null, null));
}

test "a faixa vira atividade Listening to Spotify (pausada, sem cronômetro)" {
    var act: proto.Activity = .{};
    const t = track("Fase 3", "Artista de Teste", true, 30_000);
    buildActivity(&t, 1_000_000, &act);
    try testing.expectEqual(@as(u8, 2), act.kind);
    try testing.expectEqualStrings("Spotify", act.name.slice());
    try testing.expectEqualStrings("Fase 3", act.details.slice());
    try testing.expectEqualStrings("Artista de Teste", act.state.slice());
    try testing.expectEqual(@as(i64, 970_000), act.start_ms);
    try testing.expectEqual(@as(i64, 0), act.end_ms);
    // Pausada: sem cronômetro nenhum.
    var p: Track = t;
    p.playing = false;
    buildActivity(&p, 1_000_000, &act);
    try testing.expectEqual(@as(i64, 0), act.start_ms);
}
test "só os players do Spotify no barramento" {
    try testing.expect(isSpotifyBus("org.mpris.MediaPlayer2.spotify"));
    try testing.expect(isSpotifyBus("org.mpris.MediaPlayer2.spotify.instance4242"));
    try testing.expect(isSpotifyBus("org.mpris.MediaPlayer2.spotifyd"));
    try testing.expect(isSpotifyBus("org.mpris.MediaPlayer2.spotify_player"));
    try testing.expect(isSpotifyBus("org.mpris.MediaPlayer2.ncspot"));
    // O vídeo do navegador, o VLC e outro nome que só contém "spotify" não.
    try testing.expect(!isSpotifyBus("org.mpris.MediaPlayer2.firefox.instance_1_84"));
    try testing.expect(!isSpotifyBus("org.mpris.MediaPlayer2.vlc"));
    try testing.expect(!isSpotifyBus("org.mpris.MediaPlayer2.chromium.notspotify"));
    try testing.expect(!isSpotifyBus("org.freedesktop.spotify"));
}

test "texto de um caractere não vai na atividade" {
    var act: proto.Activity = .{};
    buildActivity(&track("X", "Banda", true, 0), 5, &act);
    try testing.expectEqualStrings("", act.details.slice());
    try testing.expectEqualStrings("Banda", act.state.slice());
    buildActivity(&track("Música", "ゆ", true, 0), 5, &act);
    try testing.expectEqualStrings("Música", act.details.slice());
    try testing.expectEqualStrings("", act.state.slice());
}

// A entrega (take/qaInject) toca o mutex da SDL: fica para a QA, que injeta
// pelo mesmo caminho (suíte "spotify").
