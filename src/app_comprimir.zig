//! Os anexos e o limite do Discord, do lado do app: quanto cabe na conversa aberta (o Nitro
//! da conta e o nível do servidor, core/compressao.zig), o arquivo que entra na bandeja, o
//! que passou do limite e vai para a janela de comprimir (ui/comprimir.zig), e o comprimido
//! que volta para a bandeja da mesma conversa. Nada aqui manda mensagem.
//!
//! O arquivo escolhido é lido só no começo (as dimensões e o tipo): um vídeo de gigabytes
//! não passa pela memória.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const cp = @import("core/compressao.zig");
const types = @import("core/types.zig");
const comprimir = @import("ui/comprimir.zig");
const Upload = @import("ui/state.zig").Upload;
const formatSize = @import("ui/attachments.zig").formatSize;
const temporarios = @import("platform/temporarios.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

const alloc = std.heap.c_allocator;
/// Arquivos por mensagem (do Discord).
const max_arquivos = 10;
/// O começo do arquivo que lemos para saber o que ele é.
const max_cabeca = 1024 * 1024;

/// Quanto pode ter cada arquivo enviado em `ch`.
pub fn limite(app: *const App, ch: Id) u64 {
    const cs = app.store.channel(ch) orelse return cp.limite(app.store.premium_type, null);
    const g = app.store.guild(cs.info.guild) orelse return cp.limite(app.store.premium_type, null);
    return cp.limite(app.store.premium_type, g.boost_tier);
}

const Olhada = struct { tipo: cp.Tipo = .outro, w: u16 = 0, h: u16 = 0, editavel: bool = false };

fn lerIo(ud: ?*anyopaque, data: [*c]u8, n: c_int) callconv(.c) c_int {
    if (n <= 0) return 0;
    return @intCast(c.SDL_ReadIO(@ptrCast(ud), data, @intCast(n)));
}

fn pularIo(ud: ?*anyopaque, n: c_int) callconv(.c) void {
    _ = c.SDL_SeekIO(@ptrCast(ud), n, c.SDL_IO_SEEK_CUR);
}

fn fimIo(ud: ?*anyopaque) callconv(.c) c_int {
    return @intFromBool(c.SDL_GetIOStatus(@ptrCast(ud)) != c.SDL_IO_STATUS_READY);
}

/// O tipo e as dimensões, só pelo cabeçalho.
fn olhar(path: [:0]const u8) Olhada {
    const io = c.SDL_IOFromFile(path.ptr, "rb") orelse return .{};
    defer _ = c.SDL_CloseIO(io);
    const buf = alloc.alloc(u8, max_cabeca) catch return .{};
    defer alloc.free(buf);
    var n: usize = 0;
    while (n < buf.len) {
        const k = c.SDL_ReadIO(io, buf[n..].ptr, buf.len - n);
        if (k == 0) break;
        n += k;
    }
    const cabeca = buf[0..n];
    var o: Olhada = .{ .tipo = cp.tipoDe(cabeca) };
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const ok = if (o.tipo == .webp or o.tipo == .webp_animado)
        c.WebPGetInfo(cabeca.ptr, cabeca.len, &w, &h) != 0
    else blk: {
        if (c.SDL_SeekIO(io, 0, c.SDL_IO_SEEK_SET) != 0) break :blk false;
        const cb: c.stbi_io_callbacks = .{ .read = lerIo, .skip = pularIo, .eof = fimIo };
        break :blk c.stbi_info_from_callbacks(&cb, io, &w, &h, &comp) != 0;
    };
    if (ok and w > 0 and h > 0) {
        o.w = @intCast(@min(w, 65535));
        o.h = @intCast(@min(h, 65535));
        // Imagem parada: ganha o Editar (cortar e esconder pedaços).
        o.editavel = @import("core/imagem_edicao.zig").podeEditar(cabeca);
    }
    return o;
}

/// Coloca um arquivo na bandeja da próxima mensagem; se passou do limite, na janela de
/// comprimir.
pub fn anexar(app: *App, path: []const u8) void {
    // Uma imagem colada que não entrou era só nossa.
    if (!tentar(app, path) and types.isPastedFile(path)) temporarios.apagar(path);
}

fn tentar(app: *App, path: []const u8) bool {
    const st = &app.st;
    const agora = nowMs();
    const ch = st.activeChannel();
    const a_caminho = if (ch) |id| comprimir.aCaminho(id) else 0;
    if (st.uploads.items.len + a_caminho >= max_arquivos) {
        st.showToast(agora, true, "no máximo 10 arquivos por mensagem", "at most 10 files per message", .{});
        return false;
    }
    const z = alloc.dupeSentinel(u8, path, 0) catch return false;
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(z.ptr, &info) or info.type != c.SDL_PATHTYPE_FILE) {
        alloc.free(z);
        st.showToast(agora, true, "não consegui abrir esse arquivo", "couldn't open that file", .{});
        return false;
    }
    const o = olhar(z);
    const lim = if (ch) |id| limite(app, id) else cp.limite(app.store.premium_type, null);
    if (info.size > lim) {
        defer alloc.free(z);
        if (ch != null and comprimir.ligado(st) and o.tipo.comprime()) {
            const sozinho = st.settings.comprimir_sozinho;
            if (comprimir.adicionar(.{ .path = z, .tamanho = info.size, .tipo = o.tipo, .limite = lim, .canal = ch.?, .conta = conta(app) }, sozinho)) {
                if (!sozinho) comprimir.abrir(st, ch.?);
                return true;
            }
        }
        avisarGrande(app, lim);
        return false;
    }
    st.uploads.append(app.gpa, .{ .path = z, .size = info.size, .width = o.w, .height = o.h, .editavel = o.editavel, .comprime = o.tipo.comprime() }) catch {
        alloc.free(z);
        return false;
    };
    st.focus_input = true;
    return true;
}

fn conta(app: *const App) Id {
    return app.store.me;
}

fn avisarGrande(app: *App, lim: u64) void {
    var b: [32]u8 = undefined;
    app.st.showToast(nowMs(), true, "arquivo grande demais: aqui o Discord aceita até {s}", "file too large: Discord accepts up to {s} here", .{formatSize(&b, lim)});
}

/// O botão "Comprimir" do cartão `i` da bandeja.
pub fn daBandeja(app: *App, i: usize) void {
    const st = &app.st;
    const ch = st.activeChannel() orelse return;
    if (!comprimir.ligado(st) or i >= st.uploads.items.len) return;
    const u = st.uploads.items[i];
    const tipo = olhar(u.path).tipo;
    if (tipo.comprime() and comprimir.adicionar(.{ .path = u.path, .tamanho = u.size, .tipo = tipo, .limite = limite(app, ch), .canal = ch, .conta = conta(app), .bandeja = true }, false)) {
        comprimir.abrir(st, ch);
    } else st.showToast(nowMs(), true, "não dá para comprimir este arquivo", "this file can't be compressed", .{});
}

/// Antes de mandar o que está na bandeja em `ch`: nada pode estar sendo comprimido, e cada
/// arquivo tem de caber no limite dali (a pessoa pode ter anexado noutro servidor).
pub fn podeEnviar(app: *App, ch: Id) bool {
    const st = &app.st;
    if (comprimir.trabalhando(ch)) {
        st.showToast(nowMs(), false, "ainda comprimindo: espere acabar, ou tire o arquivo", "still compressing: wait for it, or remove the file", .{});
        return false;
    }
    const lim = limite(app, ch);
    var abriu = false;
    var grande = false;
    for (st.uploads.items) |u| if (u.size > lim) {
        grande = true;
        if (!comprimir.ligado(st) or !u.comprime) continue;
        const sozinho = st.settings.comprimir_sozinho;
        if (comprimir.adicionar(.{ .path = u.path, .tamanho = u.size, .tipo = olhar(u.path).tipo, .limite = lim, .canal = ch, .conta = conta(app), .bandeja = true }, sozinho) and !sozinho) abriu = true;
    };
    if (abriu) comprimir.abrir(st, ch) else if (grande) avisarGrande(app, lim);
    return !grande;
}

/// A cada volta do laço. true = a tela muda.
pub fn pump(app: *App) bool {
    const st = &app.st;
    const ch = st.activeChannel();
    // Os outros lugares que conferem o tamanho (ui/interact.zig, ui/editor_imagem.zig).
    st.limite_anexo = if (ch) |id| limite(app, id) else cp.limite(app.store.premium_type, null);
    if (comprimir.vazio()) return false;
    const agora = nowMs();
    var mudou = comprimir.pump(st, agora);
    // A conversa sumiu (saiu do servidor, canal apagado): o arquivo não tem para onde ir.
    if (app.store.ready) comprimir.largarSem(app, existe);
    if (comprimir.falhouFora()) |_| st.showToast(agora, true, "não deu para comprimir: clique no arquivo para ver o motivo", "couldn't compress: click the file to see why", .{});
    const aberto = ch orelse return mudou;
    while (comprimir.tirarPronto(aberto, st.uploads.items.len < max_arquivos)) |p| {
        entrar(app, p);
        mudou = true;
    }
    if (comprimir.avisarPronto(aberto)) |outro| {
        var nb: [96]u8 = undefined;
        const nome = if (app.store.channel(outro)) |cs| std.fmt.bufPrint(&nb, "{s}", .{cs.info.name}) catch "" else "";
        if (nome.len > 0)
            st.showToast(agora, false, "arquivo comprimido: espera por você em {s}", "file compressed: it's waiting for you in {s}", .{nome})
        else
            st.showToast(agora, false, "arquivo comprimido: espera por você na outra conversa", "file compressed: it's waiting for you in the other chat", .{});
    }
    return mudou;
}

fn existe(app: *App, ch: Id) bool {
    return app.store.channel(ch) != null;
}

/// O comprimido entra na bandeja (no lugar do original, se ele já estava nela).
fn entrar(app: *App, p: comprimir.Pronto) void {
    const st = &app.st;
    defer p.soltar();
    if (p.era_nosso) |x| temporarios.apagar(x);
    const largar = p.conta != conta(app);
    const novo = olhar(p.path);
    if (!largar) if (p.no_lugar) |velho| {
        for (st.uploads.items) |*u| if (std.mem.eql(u8, u.path, velho)) {
            if (types.isPastedFile(u.path)) temporarios.apagar(u.path);
            alloc.free(u.path);
            // O spoiler e o texto alternativo ficam.
            u.path = p.path;
            u.size = p.size;
            u.width = novo.w;
            u.height = novo.h;
            u.editavel = novo.editavel;
            u.comprime = novo.tipo.comprime();
            avisarPronto(app, p);
            return;
        };
    } else {
        st.uploads.append(app.gpa, .{ .path = p.path, .size = p.size, .width = novo.w, .height = novo.h, .editavel = novo.editavel, .comprime = novo.tipo.comprime() }) catch {
            temporarios.apagar(p.path);
            alloc.free(p.path);
            return;
        };
        st.focus_input = true;
        avisarPronto(app, p);
        return;
    };
    temporarios.apagar(p.path);
    alloc.free(p.path);
}

fn avisarPronto(app: *App, p: comprimir.Pronto) void {
    var a: [32]u8 = undefined;
    var b: [32]u8 = undefined;
    app.st.showToast(nowMs(), false, "comprimido: de {s} para {s}", "compressed: from {s} to {s}", .{ formatSize(&a, p.antes), formatSize(&b, p.size) });
}
