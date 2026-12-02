//! A aba Mesa de som das configurações do servidor (com "Criar expressões" ou
//! "Gerenciar expressões"): os sons do servidor (core/sons_servidor.zig), quantas vagas
//! sobram pelo nível de impulso, enviar um som (MP3 ou Ogg de até 512 KB e 5,2 s, com
//! nome, emoji e volume), editar nome, emoji e volume e excluir. Quem só cria mexe nos
//! que enviou; com "Gerenciar expressões", em todos. Tocar os sons numa call não é daqui.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const sons = sv.sons;
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const gui = @import("servidor_geral.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

var guild_de: Id = 0;
var lista: []sons.Som = &.{};
var lista_req: u32 = 0;
var lista_ok = false;
var lista_falhou = false;
var req: u32 = 0;
var falha: ?ui.Falha = null;
var confirma: Id = 0;

/// O formulário: 0 = fechado; `novo` = enviando um; senão, o som sendo editado.
var form_de: Id = 0;
const novo: Id = std.math.maxInt(Id);
var nome_buf: [sons.max_nome * 4 + 1]u8 = @splat(0);
var emoji_buf: [33]u8 = @splat(0);
var emoji_id: Id = 0;
var volume: f32 = 1;
var arquivo: ?[:0]u8 = null;
var duracao_ms: ?u32 = null;
var arquivo_erro: ?ErroArquivo = null;
const ErroArquivo = enum { tipo, ler, tamanho, duracao };

fn textoErro(e: ErroArquivo) []const u8 {
    return switch (e) {
        .tipo => i18n.tr("Use um arquivo MP3 ou Ogg.", "Use an MP3 or Ogg file."),
        .ler => i18n.tr("Não consegui ler o arquivo.", "Couldn't read the file."),
        .tamanho => i18n.tr("O arquivo passa de 512 KB.", "The file is over 512 KB."),
        .duracao => i18n.tr("O som passa de 5,2 segundos.", "The sound is longer than 5.2 seconds."),
    };
}
var picking = false;

pub fn limpar() void {
    sons.freeSons(ca, lista);
    lista = &.{};
    guild_de = 0;
    lista_req = 0;
    lista_ok = false;
    lista_falhou = false;
    req = 0;
    falha = null;
    confirma = 0;
    fecharForm();
}

fn fecharForm() void {
    form_de = 0;
    if (arquivo) |a| ca.free(a);
    arquivo = null;
    duracao_ms = null;
    arquivo_erro = null;
    emoji_id = 0;
}

pub fn carregar(ctx: *d.Ctx) void {
    if (guild_de != ui.guild) {
        limpar();
        guild_de = ui.guild;
    }
    lista_req = ui.novoReq();
    lista_falhou = false;
    ctx.act(.{ .servidor = .{ .sons = .{ .req = lista_req, .guild = ui.guild } } });
}

pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .sons => |x| {
            if (x.req != lista_req) return false;
            lista_req = 0;
            sons.freeSons(ca, lista);
            lista = x.list;
            lista_ok = x.ok;
            lista_falhou = !x.ok;
            return true;
        },
        else => return false,
    }
}

var recarregar = false;

pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0 or f.req != req) return false;
    req = 0;
    if (!f.ok) {
        falha = ui.Falha.de(f);
        const er = sv.erro(f.status, f.code);
        st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(er.pt, er.en)});
        return true;
    }
    falha = null;
    confirma = 0;
    fecharForm();
    recarregar = true;
    st.showToast(now_ms, false, "mesa de som atualizada", "soundboard updated", .{});
    return true;
}

/// O seletor de arquivos devolveu o som: confere tipo, tamanho e duração aqui mesmo.
pub fn takePicked(st: *State, now_ms: i64, path: [:0]const u8) bool {
    if (!picking) return false;
    picking = false;
    if (!ui.aberto or ui.aba != .sons or form_de != novo) return false;
    _ = st;
    _ = now_ms;
    if (arquivo) |a| ca.free(a);
    arquivo = null;
    duracao_ms = null;
    arquivo_erro = null;
    if (sons.tipo(path) == null) {
        arquivo_erro = .tipo;
        return true;
    }
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse {
        arquivo_erro = .ler;
        return true;
    };
    defer c.SDL_free(data);
    if (size > sons.max_bytes) {
        arquivo_erro = .tamanho;
        return true;
    }
    const bytes: [*]const u8 = @ptrCast(data);
    duracao_ms = sons.duracaoMs(bytes[0..size]);
    if (duracao_ms) |ms| if (ms > sons.max_ms) {
        arquivo_erro = .duracao;
        return true;
    };
    arquivo = ca.dupeSentinel(u8, path, 0) catch null;
    // O nome do arquivo vira o nome do som, se ainda não há um.
    if (std.mem.sliceTo(&nome_buf, 0).len == 0) {
        const stem = std.fs.path.stem(path);
        const head = d.utf8Prefix(stem, sons.max_nome);
        @memcpy(nome_buf[0..head.len], head);
    }
    return true;
}

fn abrirForm(s: ?*const sons.Som) void {
    fecharForm();
    @memset(&nome_buf, 0);
    @memset(&emoji_buf, 0);
    if (s) |x| {
        form_de = x.id;
        const head = d.utf8Prefix(x.nome, nome_buf.len - 1);
        @memcpy(nome_buf[0..head.len], head);
        const eh = d.utf8Prefix(x.emoji, emoji_buf.len - 1);
        @memcpy(emoji_buf[0..eh.len], eh);
        emoji_id = x.emoji_id;
        volume = x.volume;
    } else {
        form_de = novo;
        volume = 1;
    }
}

pub fn pagina(p: *ui.Pg) void {
    const ctx = p.ctx;
    if (guild_de != ui.guild) carregar(ctx);
    if (recarregar and lista_req == 0) {
        recarregar = false;
        carregar(ctx);
    }
    p.titulo(i18n.tr("Mesa de som", "Soundboard"));
    p.nota(i18n.tr("Sons curtos que quem está numa call do servidor pode tocar para todos.", "Short sounds anyone in one of the server's calls can play for everyone."));
    if (!lista_ok) {
        if (lista_falhou) {
            p.nota(i18n.tr("Não consegui ler os sons.", "Couldn't load the sounds."));
            if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, lista_req == 0)) carregar(ctx);
        } else {
            w.typingDots(p.dl, p.x + 20, p.y + 10, ctx.col(.muted), ctx.now_ms);
            p.y += 30;
        }
        return;
    }
    const g = ctx.store.guild(ui.guild) orelse return;
    const mais = if (gui.config()) |cfg| cfg.tem(.mais_sons) else false;
    const vagas = sons.vagas(g.boost_tier, mais);
    var vb: [120]u8 = undefined;
    p.cabecalho(i18n.fmt(&vb, "{d} de {d} vagas", "{d} of {d} slots", .{ lista.len, vagas }));
    const e = ui.euEm(ctx.store, ui.guild);
    const cheio = lista.len >= vagas;
    if (form_de == novo) form(p, null) else {
        if (p.botao(i18n.tr("Enviar som", "Upload Sound"), .primario, req == 0 and !cheio and sv.podeCriarExpressao(e))) abrirForm(null);
        if (cheio) p.nota(i18n.tr("Sem vagas: o nível de impulso do servidor dá mais.", "No slots left: a higher boost level gives more."));
    }
    p.divisoria();
    if (lista.len == 0) p.nota(i18n.tr("Nenhum som ainda.", "No sounds yet."));
    for (lista, 0..) |*s, i| linha(p, s, i, e);
}

fn linha(p: *ui.Pg, s: *const sons.Som, i: usize, e: sv.Eu) void {
    const ctx = p.ctx;
    if (form_de == s.id) return form(p, s);
    const alto: f32 = 58;
    const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = alto };
    p.y += alto + 6;
    if (!p.visivel(alto)) return;
    qa.mark(row, "sv-som:{s}", .{s.nome});
    d.rect(p.dl, row, ctx.col(.rail).alpha(if (s.disponivel) 0.5 else 0.25), ctx.th.radius);
    const em: []const u8 = if (s.emoji.len > 0) s.emoji else "🔊";
    _ = d.textClipped(p.dl, p.font(.regular), 20, row.x + 14, row.y + 15, ctx.col(.text), em, 30);
    _ = d.textClipped(p.dl, p.font(.semibold), 15, row.x + 52, row.y + 9, ctx.col(.text).alpha(if (s.disponivel) 1 else 0.6), s.nome, row.w - 280);
    var sb: [160]u8 = undefined;
    const quem = if (s.autor != 0) (if (ctx.store.user(s.autor)) |u| u.name else "?") else "";
    const pct: u32 = @intFromFloat(@round(s.volume * 100));
    const sub = if (!s.disponivel)
        i18n.tr("Indisponível: o servidor perdeu o nível de impulso dessa vaga.", "Unavailable: the server lost the boost level for this slot.")
    else if (quem.len > 0)
        i18n.fmt(&sb, "volume {d}% · enviado por {s}", "volume {d}% · uploaded by {s}", .{ pct, quem })
    else
        i18n.fmt(&sb, "volume {d}%", "volume {d}%", .{pct});
    _ = d.textClipped(p.dl, p.font(.regular), 12.5, row.x + 52, row.y + 32, ctx.col(.muted), sub, row.w - 280);
    if (!sv.podeMexerExpressao(e, s.autor, ctx.store.me)) return;
    var x = row.right() - 10;
    const del = if (confirma == s.id) i18n.tr("Confirmar", "Confirm") else i18n.tr("Excluir", "Delete");
    const dw = d.width(p.font(.semibold), 14, del) + 24;
    x -= dw;
    if (ui.botaoEm(ctx, p.dl, 0x4700 + (i % 120) * 2, .{ .x = x, .y = row.y + 12, .w = dw, .h = 34 }, del, .perigo, req == 0)) {
        if (confirma != s.id) confirma = s.id else {
            req = ui.novoReq();
            falha = null;
            ctx.act(.{ .servidor = .{ .apagar_som = .{ .req = req, .guild = ui.guild, .som = s.id } } });
        }
    }
    const ed = i18n.tr("Editar", "Edit");
    const ew = d.width(p.font(.semibold), 14, ed) + 24;
    x -= ew + 8;
    if (ui.botaoEm(ctx, p.dl, 0x4701 + (i % 120) * 2, .{ .x = x, .y = row.y + 12, .w = ew, .h = 34 }, ed, .suave, req == 0)) abrirForm(s);
}

fn form(p: *ui.Pg, atual: ?*const sons.Som) void {
    const ctx = p.ctx;
    const box_top = p.y;
    p.y += 12;
    const x0 = p.x;
    p.x += 14;
    p.w -= 28;
    defer {
        p.x = x0;
        p.w += 28;
    }
    _ = d.textClipped(p.dl, p.font(.bold), 15, p.x, p.y, ctx.col(.text), if (atual == null) i18n.tr("Enviar som", "Upload Sound") else i18n.tr("Editar som", "Edit Sound"), p.w);
    p.y += 28;
    const on = req == 0;
    if (atual == null) {
        p.cabecalho(i18n.tr("Arquivo", "File"));
        var db: [160]u8 = undefined;
        const ft: []const u8 = if (arquivo) |a| (if (duracao_ms) |ms| std.fmt.bufPrint(&db, "{s} · {d}.{d} s", .{ std.fs.path.basename(a), ms / 1000, (ms % 1000) / 100 }) catch std.fs.path.basename(a) else std.fs.path.basename(a)) else i18n.tr("Nenhum arquivo", "No file");
        _ = d.textClipped(p.dl, p.font(.regular), 13.5, p.x, p.y + 2, ctx.col(.muted), ft, p.w);
        p.y += 26;
        if (p.botao(i18n.tr("Escolher arquivo…", "Choose File…"), .suave, on)) {
            picking = true;
            ctx.act(.pick_board_sound);
        }
        p.nota(i18n.tr("MP3 ou Ogg, até 512 KB e 5,2 segundos.", "MP3 or Ogg, up to 512 KB and 5.2 seconds."));
        if (arquivo_erro) |er| {
            const h = @import("inbox.zig").wrapText(p.dl, p.font(.medium), 13.5, p.x, p.y, p.w, textoErro(er), 2, ctx.col(.danger));
            qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = h }, "sv-som-arquivo-erro", .{});
            p.y += h + 8;
        }
        if (arquivo != null and duracao_ms == null) p.nota(i18n.tr("Não deu para medir a duração aqui: o Discord confere ao receber.", "Couldn't measure the length here: Discord checks it on upload."));
    }
    _ = p.campo(i18n.tr("Nome do som", "Sound name"), "##sv-som-nome", i18n.trZ("De 2 a 32 caracteres", "2 to 32 characters").ptr, &nome_buf, on);
    _ = p.campo(i18n.tr("Emoji (opcional)", "Emoji (optional)"), "##sv-som-emoji", i18n.trZ("📯", "📯").ptr, &emoji_buf, on);
    if (emoji_id != 0 and std.mem.sliceTo(&emoji_buf, 0).len == 0) {
        p.y -= 10;
        p.nota(i18n.tr("Com um emoji do servidor (fica enquanto o campo estiver vazio).", "With a server emoji (kept while the field is empty)."));
    }
    p.cabecalho(i18n.tr("Volume", "Volume"));
    var vb: [16]u8 = undefined;
    var v = volume * 100;
    if (ui.deslizar(p, &v, 0, 100, std.fmt.bufPrint(&vb, "{d}%", .{@as(u32, @intFromFloat(@round(v)))}) catch "", on)) volume = @round(v / 5) * 5 / 100;
    const nome = std.mem.sliceTo(&nome_buf, 0);
    const emoji = std.mem.trim(u8, std.mem.sliceTo(&emoji_buf, 0), " ");
    const emoji_ok = emoji.len == 0 or sv.emojiValido(emoji);
    const valido = sons.nomeValido(nome) and emoji_ok and (atual != null or (arquivo != null and arquivo_erro == null));
    if (!sons.nomeValido(nome)) p.nota(i18n.tr("O nome tem de 2 a 32 caracteres.", "The name is 2 to 32 characters."));
    if (!emoji_ok) p.nota(i18n.tr("Isso não é um emoji.", "That isn't an emoji."));
    if (falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    const sl = if (req != 0) i18n.tr("Enviando…", "Sending…") else if (atual == null) i18n.tr("Enviar", "Upload") else i18n.tr("Salvar alterações", "Save Changes");
    if (p.botao(sl, .primario, on and valido)) salvar(ctx, atual, nome, emoji);
    p.lado();
    if (p.botao(i18n.tr("Cancelar", "Cancel"), .suave, on)) fecharForm();
    const box: d.Rect = .{ .x = x0, .y = box_top, .w = p.w + 28, .h = p.y - box_top + 4 };
    d.border(p.dl, box, ctx.col(.accent).alpha(0.6), ctx.th.radius, 1);
    p.y += 14;
}

fn salvar(ctx: *d.Ctx, atual: ?*const sons.Som, nome: []const u8, emoji: []const u8) void {
    const n = ca.dupe(u8, nome) catch return;
    const em = ca.dupe(u8, emoji) catch {
        ca.free(n);
        return;
    };
    falha = null;
    req = ui.novoReq();
    if (atual) |s| {
        ctx.act(.{ .servidor = .{ .editar_som = .{ .req = req, .guild = ui.guild, .som = s.id, .nome = n, .volume = volume, .emoji = em, .emoji_id = emoji_id } } });
    } else {
        const arq = ca.dupeSentinel(u8, arquivo.?, 0) catch {
            ca.free(n);
            ca.free(em);
            req = 0;
            return;
        };
        ctx.act(.{ .servidor = .{ .criar_som = .{ .req = req, .guild = ui.guild, .nome = n, .volume = volume, .emoji = em, .arquivo = arq } } });
    }
}
