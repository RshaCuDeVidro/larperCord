//! Layout e desenho dos trechos de uma mensagem (já interpretados pelo
//! `core/markdown`). Quebra por palavra; código, menções, links e emoji
//! personalizado não quebram, a não ser maiores que a linha (ui/quebra_linha.zig).
const std = @import("std");
const c = @import("c");
const md = @import("../core/markdown.zig");
const Store = @import("../core/store.zig").Store;
const Role = @import("../core/types.zig").Role;
const cargo_icone = @import("cargo_icone.zig");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const horario = @import("horario.zig");
const qa = @import("qa.zig");
const syntax = @import("syntax.zig");
const emoji_img = @import("emoji_img.zig");
const bidi = @import("bidi.zig");
const quebra = @import("quebra_linha.zig");
const codigo_cor = @import("../core/codigo_cor.zig");

/// Contexto do quadro (o app marca): é ele que dá acesso às imagens dos emojis,
/// em qualquer lugar onde tenha texto (mensagem, embed, bio).
pub var frame_ctx: ?*d.Ctx = null;
/// Emoji personalizado vira imagem? No modo economia e sem fotos é o texto
/// `:nome:`, sem rede (mudar isto invalida as medidas: `Settings.layoutKey`).
pub var emoji_images = true;

/// Configurações → Recursos → Amostras de cor (o app marca a cada quadro; mudar invalida as
/// medidas: `Settings.layoutKey`). Desligado, os trechos marcados pelo markdown saem como
/// texto comum, sem a amostra e sem procurar nada.
pub var color_swatches = true;

/// Mensagem só de emoji, como no Discord: imagem de 48 e glifo proporcional.
const jumbo_box: f32 = 48;
const jumbo_font: f32 = 40;
const jumbo_line: f32 = 52;

pub const Opts = struct {
    family: *d.Family,
    size: f32,
    line_h: f32,
    color: d.Rgba,
    /// Cor dos destaques quando o fundo é colorido (bolhas).
    on_accent: bool = false,
    reveal_spoilers: bool = false,
    underline_links: bool = true,
    /// Para seleção: início do conteúdo (os trechos são fatias dele).
    base: ?[*]const u8 = null,
    sel_from: u32 = 1,
    sel_to: u32 = 0,
    probe: ?*Probe = null,
    /// Com o contexto, os blocos de código ganham o botão "Copiar".
    ctx: ?*d.Ctx = null,
    /// Mensagem dona do texto (só para a marcação do QA).
    msg_id: u64 = 0,
    /// Lado do quadrado do emoji personalizado (o `layout` calcula).
    emoji_box: f32 = 0,
    /// Bloco de código com mais de uma linha: número desta linha e a largura
    /// da coluna dos números (o `layout` calcula).
    code_line: u32 = 0,
    code_gutter: f32 = 0,
    /// Fileira que continua a linha de cima do bloco (ela não coube): sem número, com a
    /// marca da quebra na coluna.
    code_cont: bool = false,
    /// Só na passada que mede para a ordem visual (ver `Plan`): onde anotar cada pedaço.
    plan: ?*Plan = null,
    /// Onde termina, a partir do começo do texto, um parágrafo da direita para a esquerda
    /// (alinhado à direita). Zero: na largura de quebra. O balão usa a largura dele.
    align_w: f32 = 0,
    /// Servidor do texto (0 = DM ou grupo): a menção a alguém mostra o apelido de lá.
    guild: u64 = 0,
    /// Texto de um cartão (embed): todo link dele pergunta antes de sair para o navegador
    /// (ui/link_confirm.zig), não só o mascarado.
    from_card: bool = false,
};

/// Tamanho de um trecho em relação ao texto normal (títulos e `-#`).
fn scaleOf(sp: *const md.Span) f32 {
    if (sp.flags.sub) return 0.84;
    return switch (sp.flags.head) {
        1 => 1.6,
        2 => 1.35,
        3 => 1.2,
        else => 1,
    };
}

/// Altura da linha que começa neste trecho.
fn lineHeight(o: Opts, sp: *const md.Span) f32 {
    if (sp.flags.sub) return o.line_h * 0.92;
    return if (sp.flags.head != 0) o.line_h * scaleOf(sp) * 1.1 else o.line_h;
}

/// Recuo da linha: citação (a barra) e itens de lista.
fn indentOf(o: Opts, sp: *const md.Span) f32 {
    var n: f32 = 0;
    if (sp.flags.quote) n += o.size * 1.0;
    if (sp.flags.list) n += o.size * 1.3;
    if (sp.flags.nested) n += o.size * 1.3;
    return n;
}

/// Pergunta "qual byte do texto está sob este ponto?".
pub const Probe = struct {
    x: f32,
    y: f32,
    out: ?u32 = null,
    /// O mouse está em cima de um trecho de texto (a palavra e o espaço depois dela, ou a
    /// linha inteira de um bloco de código), e não no vazio depois do fim da linha ou antes do
    /// começo dela: o duplo clique ali seleciona a palavra (ui/comp_messages.zig).
    on_text: bool = false,
};

pub const Measure = struct {
    h: f32,
    w: f32,
    last_x: f32,
    /// Só na passada que desenha: algum parágrafo da direita para a esquerda foi alinhado à
    /// direita, e o texto ocupa na tela de `lo` a `hi` (a partir de x0), não de 0 a `w`.
    aligned: bool = false,
    lo: f32 = 0,
    hi: f32 = 0,
    /// A primeira linha foi para a direita (a barra de ações não fica por cima do começo).
    first_right: bool = false,
    /// A última linha foi para a direita: onde ela começa (o "(editado)" vem antes dela).
    last_right: bool = false,
    last_lo: f32 = 0,

    /// O pedaço da linha que o texto ocupa na tela, a partir de x0.
    pub fn extent(m: Measure) struct { x: f32, w: f32 } {
        return if (m.aligned) .{ .x = m.lo, .w = m.hi - m.lo } else .{ .x = 0, .w = m.w };
    }
};

const Word = struct {
    text: []const u8,
    span: *const md.Span,
    space_after: bool,
    /// Quebras de linha (\n) antes desta palavra.
    breaks: u8 = 0,
};

/// Itera palavras dentro dos trechos, contando as quebras de linha entre elas.
const Words = struct {
    spans: []const md.Span,
    si: usize = 0,
    pos: usize = 0,
    breaks: u8 = 0,

    fn take(it: *Words, w: Word) Word {
        var out = w;
        out.breaks = it.breaks;
        it.breaks = 0;
        return out;
    }

    fn next(it: *Words) ?Word {
        while (it.si < it.spans.len) {
            const sp = &it.spans[it.si];
            const s = sp.text;
            if (sp.flags.block) {
                // Uma linha do bloco por vez, sempre numa linha nova.
                if (it.pos >= s.len) {
                    it.si += 1;
                    it.pos = 0;
                    it.breaks = 1;
                    continue;
                }
                if (it.breaks == 0) it.breaks = 1;
                const start = it.pos;
                const nl = std.mem.indexOfScalarPos(u8, s, start, '\n') orelse s.len;
                it.pos = nl + 1;
                return it.take(.{ .text = s[start..nl], .span = sp, .space_after = false });
            }
            // `Código` com quebras de linha dentro: uma linha por vez, cada uma na sua fileira. Inteiro,
            // o texto descia por cima das mensagens de baixo e só uma linha contava na altura.
            if (sp.flags.code) {
                const l = quebra.linhaDeCodigo(s, it.pos) orelse {
                    it.breaks +|= quebra.quebrasEm(s[@min(it.pos, s.len)..]);
                    it.si += 1;
                    it.pos = 0;
                    continue;
                };
                it.breaks +|= l.quebras;
                it.pos = l.fim;
                const space = l.fim >= s.len and it.si + 1 < it.spans.len and it.spans[it.si + 1].text.len > 0 and it.spans[it.si + 1].text[0] == ' ';
                return it.take(.{ .text = s[l.ini..l.fim], .span = sp, .space_after = space });
            }
            // Inteiro (o endereço não quebra); link com texto quebra como texto.
            if (isMarker(sp) or (sp.flags.link and sp.url.len == 0) or sp.mention != .none or sp.emoji != 0 or colorWord(sp)) {
                if (it.pos > 0) {
                    it.si += 1;
                    it.pos = 0;
                    continue;
                }
                it.pos = s.len;
                const space = it.si + 1 < it.spans.len and it.spans[it.si + 1].text.len > 0 and it.spans[it.si + 1].text[0] == ' ';
                return it.take(.{ .text = s, .span = sp, .space_after = space });
            }
            while (it.pos < s.len and (s[it.pos] == ' ' or s[it.pos] == '\n')) {
                if (s[it.pos] == '\n') it.breaks +|= 1;
                it.pos += 1;
            }
            if (it.pos >= s.len) {
                it.si += 1;
                it.pos = 0;
                continue;
            }
            const start = it.pos;
            while (it.pos < s.len and s[it.pos] != ' ' and s[it.pos] != '\n') it.pos += 1;
            const space = (it.pos < s.len and s[it.pos] == ' ') or (it.pos >= s.len and it.si + 1 < it.spans.len and it.spans[it.si + 1].text.len > 0 and it.spans[it.si + 1].text[0] == ' ');
            return it.take(.{ .text = s[start..it.pos], .span = sp, .space_after = space });
        }
        return null;
    }
};

/// O marcador de um item de lista: o "•" (de `-` ou `*`) ou o número (`1.`).
fn isMarker(sp: *const md.Span) bool {
    return sp.flags.bullet or sp.flags.number;
}

/// Um trecho que não se quebra nem muda de ordem por dentro: menção, emoji personalizado,
/// código, link solto, marcador de lista, linha de bloco de código e código de cor.
fn isAtomic(sp: *const md.Span) bool {
    return isMarker(sp) or sp.flags.code or sp.flags.block or (sp.flags.link and sp.url.len == 0) or sp.mention != .none or sp.emoji != 0 or colorWord(sp);
}

// --- Amostras de cor (core/codigo_cor.zig) ----------------------------------------------
// O markdown marcou os trechos com código de cor (`cores`): só esses são procurados de novo,
// aqui, e cada código ganha um quadradinho da cor antes dele. Com a amostra, a largura do
// trecho cresce `swatchW` por código, na passada que mede e na que desenha (as duas contam
// pelo mesmo `Swatches.of`).

/// O trecho tem amostras agora?
fn swatched(sp: *const md.Span) bool {
    return color_swatches and sp.cores;
}

/// Fora de código, o trecho marcado é o próprio código de cor: inteiro na linha, como uma
/// menção (`rgb(255, 85, 0)` não quebra nos espaços).
fn colorWord(sp: *const md.Span) bool {
    return swatched(sp) and !sp.flags.code;
}

/// O lado do quadrado, no tamanho do texto da linha.
fn swatchSide(size: f32) f32 {
    return @round(size * 0.8);
}

/// O lugar de uma amostra: o quadrado e o respiro até o código.
fn swatchW(size: f32) f32 {
    return swatchSide(size) + @round(size * 0.3);
}

/// As cores de `full`, o texto onde elas são procuradas: o trecho inteiro, ou a linha inteira
/// do bloco de código (uma fileira que quebrou é um pedaço dela).
const Swatches = struct {
    const max = 24;
    n: usize = 0,
    at: [max]u32 = undefined,
    len: [max]u32 = undefined,
    cor: [max]codigo_cor.Cor = undefined,
    full: []const u8 = "",

    fn of(full: []const u8) Swatches {
        var sw: Swatches = .{ .full = full };
        // Código da direita para a esquerda sai espelhado (ver `drawWord`): sem amostras.
        if (bidi.hasRtl(full)) return sw;
        var from: usize = 0;
        while (sw.n < max) {
            const a = codigo_cor.proximo(full, from) orelse break;
            sw.at[sw.n] = @intCast(a.at);
            sw.len[sw.n] = @intCast(a.len);
            sw.cor[sw.n] = a.cor;
            sw.n += 1;
            from = a.at + a.len;
        }
        return sw;
    }

    /// Onde `part` (um pedaço de `full`) começa em `full`; null se ele não é um pedaço dele.
    fn offsetOf(sw: *const Swatches, part: []const u8) ?usize {
        const p = @intFromPtr(part.ptr);
        const f = @intFromPtr(sw.full.ptr);
        if (p < f or p + part.len > f + sw.full.len) return null;
        return p - f;
    }

    /// Quantas amostras ficam em `part[0..upto]`: as cores que começam ali (`inclusive`: também
    /// a que começa bem em `upto`, cujo quadrado vem antes do caractere).
    fn countIn(sw: *const Swatches, part: []const u8, upto: usize, inclusive: bool) usize {
        const off = sw.offsetOf(part) orelse return 0;
        var n: usize = 0;
        for (sw.at[0..sw.n]) |at| {
            if (at < off) continue;
            if (at < off + upto or (inclusive and at == off + upto)) n += 1;
        }
        return n;
    }

    /// A largura que as amostras de `part` acrescentam.
    fn extra(sw: *const Swatches, part: []const u8, size: f32) f32 {
        return @as(f32, @floatFromInt(sw.countIn(part, part.len, false))) * swatchW(size);
    }

    /// Largura de `part[0..k]` com as amostras do caminho (`inclusive`: ver `countIn`).
    fn widthTo(sw: *const Swatches, font: *c.ImFont, size: f32, part: []const u8, k: usize, inclusive: bool) f32 {
        return d.width(font, size, part[0..k]) + @as(f32, @floatFromInt(sw.countIn(part, k, inclusive))) * swatchW(size);
    }

    /// Byte de `part` que fica na coordenada `px` (o `offsetAt` com as amostras no caminho).
    fn offsetAt(sw: *const Swatches, font: *c.ImFont, size: f32, part: []const u8, px: f32) u32 {
        var i: usize = 0;
        while (i < part.len) {
            const n = std.unicode.utf8ByteSequenceLength(part[i]) catch 1;
            const mid = sw.widthTo(font, size, part, i, true) + d.width(font, size, part[i..@min(part.len, i + n)]) / 2;
            if (px < mid) return @intCast(i);
            i += n;
        }
        return @intCast(part.len);
    }

    /// Desenha `full[a..b]` a partir de `x`, com a amostra antes de cada cor que começa ali.
    /// Devolve onde o texto terminou.
    fn draw(sw: *const Swatches, dl: *c.ImDrawList, th: anytype, font: *c.ImFont, size: f32, x: f32, y: f32, ty: f32, col: d.Rgba, a: usize, b: usize, o: Opts, mouse: c.ImVec2) f32 {
        var tx = x;
        var from = a;
        for (0..sw.n) |k| {
            const at: usize = sw.at[k];
            if (at < a or at >= b) continue;
            if (at > from) {
                d.text(dl, font, size, tx, ty, col, sw.full[from..at]);
                tx += d.width(font, size, sw.full[from..at]);
            }
            drawSwatch(dl, th, tx, y, size, sw.cor[k], sw.full[at .. at + sw.len[k]], o, mouse);
            tx += swatchW(size);
            from = at;
        }
        if (b > from) {
            d.text(dl, font, size, tx, ty, col, sw.full[from..b]);
            tx += d.width(font, size, sw.full[from..b]);
        }
        return tx;
    }
};

/// O quadradinho da cor numa linha que começa em `y`, com a borda fina na cor do texto (aparece
/// em qualquer fundo, e separa da cor igual à do fundo) e o xadrez embaixo da que é
/// transparente. O mouse em cima mostra a cor; o clique copia o código (`code`).
fn drawSwatch(dl: *c.ImDrawList, th: anytype, x: f32, y: f32, size: f32, cor: codigo_cor.Cor, code: []const u8, o: Opts, mouse: c.ImVec2) void {
    const side = swatchSide(size);
    const r: d.Rect = .{ .x = x, .y = @round(y + (o.line_h - side) / 2), .w = side, .h = side };
    // A mensagem esmaecida (pendente, apagada) esmaece a amostra junto.
    const fade = o.color.a;
    const rad = @max(2, side * 0.22);
    const f = struct {
        fn ch(v: u8) f32 {
            return @as(f32, @floatFromInt(v)) / 255;
        }
    }.ch;
    if (cor.a < 255) {
        const half = side / 2;
        d.rect(dl, r, d.Rgba.white.alpha(fade), rad);
        const gray: d.Rgba = .{ .r = 0.62, .g = 0.62, .b = 0.62, .a = fade };
        d.rectFlags(dl, .{ .x = r.x, .y = r.y, .w = half, .h = half }, gray, rad, c.ImDrawFlags_RoundCornersTopLeft);
        d.rectFlags(dl, .{ .x = r.x + half, .y = r.y + half, .w = side - half, .h = side - half }, gray, rad, c.ImDrawFlags_RoundCornersBottomRight);
    }
    d.rect(dl, r, .{ .r = f(cor.r), .g = f(cor.g), .b = f(cor.b), .a = f(cor.a) * fade }, rad);
    const ink = if (o.on_accent) o.color else th.c(.text).alpha(fade);
    d.border(dl, r, ink.alpha(0.45), rad, 1);
    qa.mark(r, "color-swatch:{d}:{s}", .{ o.msg_id, code });
    const ctx = o.ctx orelse frame_ctx orelse return;
    if (!d.sobMouse(r.inset(-2, -2), mouse) or ctx.st.popup != .none) return;
    var tb: [72]u8 = undefined;
    d.tip(ctx, r, codigo_cor.descricao(&tb, cor), true);
    // A lista de mensagens não começa uma seleção neste clique.
    ctx.hot = true;
    c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    if (c.ImGui_IsMouseClicked(0)) {
        const copy = ctx.st.gpa.dupe(u8, code) catch return;
        ctx.act(.{ .copy = copy });
    }
}

/// A família monoespaçada do tema (a tela põe a cada quadro): código sai nela, com as colunas
/// alinhadas.
pub var mono: ?*d.Family = null;

fn fontFor(o: Opts, sp: *const md.Span) *c.ImFont {
    const f = sp.flags;
    if (f.code or f.block) if (mono) |m| return m.get(.regular);
    if (f.code) return o.family.get(.medium);
    if (sp.mention != .none) return o.family.get(.semibold);
    if (f.bold or f.head != 0) return o.family.get(.bold);
    if (f.italic) return o.family.get(.italic);
    return o.family.get(.regular);
}

/// O cargo de uma menção, se ele tem ícone (imagem ou emoji).
fn roleIcon(store: *const Store, sp: *const md.Span) ?Role {
    if (sp.mention != .role) return null;
    const r = store.roles.get(sp.mention.role) orelse return null;
    return if (r.icon != null or r.emoji != null) r else null;
}

pub fn label(store: *const Store, guild: u64, sp: *const md.Span, buf: []u8) []const u8 {
    if (sp.flags.bullet) return "•";
    if (sp.emoji != 0) return std.fmt.bufPrint(buf, ":{s}:", .{sp.emojiName()}) catch sp.text;
    return switch (sp.mention) {
        .none => sp.text,
        .user => |id| std.fmt.bufPrint(buf, "@{s}", .{store.nameIn(guild, id) orelse i18n.tr("desconhecido", "unknown-user")}) catch sp.text,
        .channel => |id| std.fmt.bufPrint(buf, "#{s}", .{if (store.channel(id)) |ch| ch.info.name else i18n.tr("canal", "unknown")}) catch sp.text,
        .role => |id| std.fmt.bufPrint(buf, "@{s}", .{if (store.roles.get(id)) |r| r.name else i18n.tr("cargo", "unknown-role")}) catch sp.text,
        .stamp => |v| stampText(buf, v),
        .command => std.fmt.bufPrint(buf, "/{s}", .{md.commandName(sp)}) catch sp.text,
        .nav => |v| navLabel(v),
    };
}

/// O nome do lugar do servidor de um `<id:…>`, como o Discord mostra.
pub fn navLabel(v: md.Nav) []const u8 {
    return switch (v) {
        .customize => i18n.tr("Canais e cargos", "Channels & Roles"),
        .browse => i18n.tr("Explorar canais", "Browse Channels"),
        .guide => i18n.tr("Guia do servidor", "Server Guide"),
        .linked_roles => i18n.tr("Cargos vinculados", "Linked Roles"),
    };
}

/// `<t:…>` no fuso de quem lê, nos estilos do Discord (o texto de cada idioma em
/// horario.zig).
pub fn stampText(buf: []u8, value: u64) []const u8 {
    const st = md.stampOf(value);
    if (st.style == 'R') return relativeText(buf, st.unix);
    var dt: c.SDL_DateTime = undefined;
    // Depois de 2262 o SDL_Time não cabe: "?", e o relativo (R) continua valendo.
    const ns = horario.sdlTime(st.unix) orelse return "?";
    if (!c.SDL_TimeToDateTime(ns, &dt, true)) return "?";
    // Sem sinal: com largura, o formato poria um "+" na frente de um número com sinal.
    return horario.absolute(buf, st.style, .{
        .year = @intCast(dt.year),
        .month = @intCast(dt.month),
        .day = @intCast(dt.day),
        .hour = @intCast(dt.hour),
        .minute = @intCast(dt.minute),
        .second = @intCast(dt.second),
        .weekday = @intCast(std.math.clamp(dt.day_of_week, 0, 6)),
    }, horario.styleOf(i18n.current()));
}

/// "em 2 horas", "há 3 dias": refeito a cada desenho, sem nada guardado.
fn relativeText(buf: []u8, unix: i64) []const u8 {
    var ns: c.SDL_Time = 0;
    _ = c.SDL_GetCurrentTime(&ns);
    return horario.relative(buf, unix - @divTrunc(ns, 1_000_000_000));
}

/// Ordem visual de um texto com árabe ou hebraico (ver `rich_plan`).
const rich_plan = @import("rich_plan.zig");
const Plan = rich_plan.Plan;

var plan: Plan = .{};

/// Algum trecho de texto tem letra RTL? (Menção e emoji não contam: são neutros na linha.)
fn anyRtl(spans: []const md.Span) bool {
    for (spans) |*sp| if (!sp.flags.block and sp.mention == .none and sp.emoji == 0 and bidi.hasRtl(sp.text)) return true;
    return false;
}

/// O caractere com que um trecho inteiro entra no parágrafo (ver `rich_plan.Piece`): o emoji
/// é neutro; menção, código e link, da direção da primeira letra forte do que aparece.
fn standOf(sp: *const md.Span, shown: []const u8) bidi.Char {
    if (sp.emoji != 0 or isMarker(sp)) return 0xFFFC;
    return bidi.classOf(shown).stand();
}

fn planWidth(font: ?*const anyopaque, size: f32, s: []const u8) f32 {
    const f: *c.ImFont = @ptrCast(@alignCast(@constCast(font orelse return 0)));
    return d.width(f, size, s);
}

/// QA: onde foi desenhado cada trecho do texto que começa em `qa_watch` (o conteúdo de uma
/// mensagem ou a descrição de um embed), para o qa_rtl.zig conferir a ordem visual. `off` é o
/// byte do trecho no texto; o marcador de lista guarda onde o desenho dele ficou.
pub var qa_watch: ?[*]const u8 = null;
pub const QaRun = struct { off: u32, len: u32, x: f32, y: f32, w: f32, rtl: bool, marker: bool, shown: [16]u8 = undefined, shown_len: u8 = 0 };
pub var qa_runs: [256]QaRun = undefined;
pub var qa_runs_n: usize = 0;

/// O número da lista fica na margem terminando pouco antes do texto (ver `markerGlyph`), no
/// lugar do "•": o mais largo da mensagem que passaria da margem do nível dele (e, num
/// parágrafo RTL, da borda direita da coluna) diz quanto os itens numerados vão para dentro.
fn numberExtra(o: Opts, spans: []const md.Span) f32 {
    var extra: f32 = 0;
    for (spans) |*sp| {
        if (!sp.flags.number) continue;
        const font = fontFor(o, sp);
        const size = o.size * scaleOf(sp);
        extra = @max(extra, d.width(font, size, sp.text) - d.width(font, size, "•") - size);
    }
    return extra;
}

/// Largura de uma palavra. Uma enorme ("kkkk…"): se o começo já não cabe na
/// linha, não precisa medir o resto (ela vai em pedaços de qualquer jeito).
fn wordWidth(font: *c.ImFont, size: f32, s: []const u8, wrap: f32) f32 {
    if (s.len > 512) {
        const head = d.width(font, size, d.utf8Prefix(s, 512));
        if (head > wrap) return head;
    }
    return d.width(font, size, s);
}

/// Mede (dl = null) ou desenha o texto. Retorna altura e maior largura de linha (desenhando
/// árabe ou hebraico, também o lugar na tela: ver `Measure`).
pub fn layout(dl: ?*c.ImDrawList, store: *const Store, th_col: anytype, spans: []const md.Span, x0: f32, y0: f32, wrap: f32, o_in: Opts, mouse: c.ImVec2) Measure {
    var o = o_in;
    o.emoji_box = o.line_h;
    if (spans.len > 0 and spans[0].flags.jumbo and jumboShown(spans)) {
        o.size = jumbo_font;
        o.line_h = jumbo_line;
        o.emoji_box = jumbo_box;
    }
    const space_w = d.width(o.family.get(.regular), o.size, " ");
    var x: f32 = 0;
    var y: f32 = 0;
    var max_w: f32 = 0;
    var it: Words = .{ .spans = spans };
    var buf: [96]u8 = undefined;
    var line_start = true;
    // Altura e recuo da linha atual (título é mais alto, citação é recuada).
    var cur_h = o.line_h;
    var indent: f32 = 0;
    // Bloco de código: a linha atual e a coluna dos números.
    var code_line: u32 = 0;
    var gutter: f32 = 0;
    // Realce: o que ficou aberto na linha anterior do bloco (comentário…).
    var syn: syntax.State = .normal;
    // "Copiar" do bloco: desenhado depois da última linha, para ficar por cima. `h`: a altura
    // do bloco até aqui (as linhas compridas quebram em mais de uma fileira).
    var copy: ?struct { sp: *const md.Span, x: f32, y: f32, h: f32, at_top: bool } = null;
    // Árabe ou hebraico: primeiro só mede, para a ordem visual de cada linha (ver `Plan`).
    const planned: ?*const Plan = if (dl != null and o_in.plan == null and anyRtl(spans)) blk: {
        var po = o_in;
        po.plan = &plan;
        plan.reset();
        _ = layout(null, store, th_col, spans, x0, y0, wrap, po, mouse);
        plan.resolve(if (o_in.align_w > 0) o_in.align_w else wrap, planWidth);
        break :blk &plan;
    } else null;
    const watched = qa.on() and dl != null and o_in.base != null and qa_watch != null and o_in.base.? == qa_watch.?;
    if (watched) qa_runs_n = 0;
    // O pedaço anterior terminou com espaço (o que entra no parágrafo entre os dois).
    var prev_space = false;
    // Recuo a mais dos itens de lista numerada: o número largo ("100.", "1000.") não cabe na
    // margem de sempre, e os itens numerados (com as linhas que quebram) vão um pouco para
    // dentro, todos juntos, como no Discord (o texto de "10." e de "1000." começa no mesmo x).
    const number_extra = numberExtra(o, spans);
    var item_numbered = false;
    var piece: usize = 0;
    // Com o plano: a faixa da tela que o texto ocupa, se alguma linha foi para a direita (e
    // alguma não), e a primeira e a última linha.
    var vis_lo: f32 = std.math.floatMax(f32);
    var vis_hi: f32 = 0;
    var any_right = false;
    var any_left = false;
    var last_line: ?Plan.Line = null;
    var first_right = false;
    var qa_lines: QaLines = .{};
    while (it.next()) |word_in| {
        var word = word_in;
        // Palavra maior que a linha (link, "kkkkk…"): vai em pedaços.
        pieces: while (true) {
            const sp = word.span;
            if (copy) |cp| if (cp.sp != sp) {
                copyButton(o.ctx.?, dl.?, cp.sp, cp.x, cp.y, wrap, cp.h, cp.at_top, o, mouse);
                copy = null;
            };
            const font = fontFor(o, sp);
            const as_image = sp.emoji != 0 and emoji_images;
            const marker = isMarker(sp);
            const atomic = isAtomic(sp);
            var s = if (sp.flags.bullet or sp.mention != .none or sp.emoji != 0) label(store, o.guild, sp, &buf) else word.text;
            const scaled = o.size * scaleOf(sp);
            const size = if (sp.flags.code) scaled - 1.5 else scaled;
            const pad: f32 = if (sp.flags.code) 5 else if (sp.mention != .none) 3 else 0;
            // As amostras de cor do trecho (só nos que o markdown marcou), procuradas no texto
            // inteiro dele (no bloco de código, a linha inteira).
            const swl: ?Swatches = if (swatched(sp)) Swatches.of(word_in.text) else null;
            const swp: ?*const Swatches = if (swl) |*sw| sw else null;
            // Bloco de código: a primeira linha dele mede a coluna dos números, nas duas
            // passadas (a quebra das linhas compridas depende dela). A fileira que continua uma
            // linha que não coube não conta como linha nova.
            const block_top = sp.flags.block and word.text.ptr == sp.text.ptr;
            const block_cont = sp.flags.block and word.text.ptr != word_in.text.ptr;
            if (block_top) {
                syn = .normal;
                code_line = 0;
                // Uma linha só não precisa de número.
                const lines = std.mem.count(u8, sp.text, "\n") + 1;
                var nb: [12]u8 = undefined;
                gutter = if (lines > 1) d.width(font, size, std.fmt.bufPrint(&nb, "{d}", .{lines}) catch "") + 10 else 0;
            }
            if (sp.flags.block and !block_cont) code_line += 1;
            // Linha do bloco de código ocupa a largura toda (quebra em fileiras se o texto não
            // couber, ver abaixo). O número da lista numerada ocupa o lugar do "•": o texto dos
            // dois tipos de item começa junto.
            var w = if (sp.flags.block) wrap else if (as_image) o.emoji_box + 2 else if (sp.flags.number) d.width(font, size, "•") else wordWidth(font, size, s, wrap) + pad * 2;
            if (swp) |sw| if (!sp.flags.block) {
                w += sw.extra(word.text, size);
            };
            // Menção de cargo com ícone: o lugar dele entre o "@" e o nome.
            if (roleIcon(store, sp) != null) w += size + 3;
            if (word.breaks > 0 and !(x == 0 and y == 0 and line_start)) {
                // Uma linha nova por \n (linhas em branco contam, até 3).
                x = 0;
                y += cur_h + o.line_h * @as(f32, @floatFromInt(@min(word.breaks, 3) - 1));
                line_start = true;
                item_numbered = false;
            } else if (x > indent and x + w > wrap) {
                x = 0;
                y += cur_h;
                line_start = true;
            }
            if (line_start) {
                cur_h = lineHeight(o, sp);
                if (sp.flags.number) item_numbered = true;
                indent = indentOf(o, sp) + (if (sp.flags.list and item_numbered) number_extra else 0);
                x = indent;
            }
            var rest: []const u8 = "";
            if (sp.flags.block) {
                // Linha do bloco que não cabe: quebra no último espaço ou pontuação que cabe
                // (no meio da palavra, sem nenhum), e o resto vai na fileira de baixo, alinhado
                // depois da coluna dos números, como no Discord. O texto não muda: o "Copiar" e a
                // seleção copiam a linha inteira, sem quebra. Coluna estreita demais (menos que
                // uns caracteres): corta, como antes, em vez de uma fileira por letra.
                const room = quebra.codigoEspaco(w, pad, gutter);
                if (word.text.len > 0 and room >= size * 2) {
                    // As amostras da linha ocupam lugar na fileira (todas as que faltam: a conta
                    // fica do lado seguro).
                    const sw_extra: f32 = if (swp) |sw| sw.extra(word.text, size) else 0;
                    const fits = word.text.len <= 512 and d.width(font, size, word.text) + sw_extra <= room;
                    if (!fits) {
                        const q = quebra.onde(word.text, d.fitBytes(font, size, word.text, if (sw_extra > 0) @max(room - sw_extra, size) else room));
                        rest = word.text[q.prox..];
                        word.text = word.text[0..q.fim];
                        s = word.text;
                    }
                }
            } else if (w > wrap - indent and !marker and sp.mention == .none and sp.emoji == 0 and word.text.len > 1) {
                // No espaço (um `código` com espaços dentro) ou depois da pontuação (as barras
                // de um link) que cabe; sem nenhum, no meio. Nem um caractere cabe (coluna
                // estreitíssima): anda um assim mesmo.
                const sw_extra: f32 = if (swp) |sw| sw.extra(word.text, size) else 0;
                const q = quebra.onde(word.text, d.fitBytes(font, size, word.text, if (sw_extra > 0) @max(wrap - indent - pad * 2 - sw_extra, size) else wrap - indent - pad * 2));
                rest = word.text[q.prox..];
                word.text = word.text[0..q.fim];
                if (rest.len > 0) word.space_after = false;
                s = word.text;
                w = d.width(font, size, s) + pad * 2 + (if (swp) |sw| sw.extra(s, size) else 0);
            }
            if (o.plan) |p| p.add(.{
                .x = x,
                .y = y,
                .w = w,
                .text = if (atomic) "" else s,
                .stand = if (atomic) standOf(sp, s) else 0xFFFC,
                .font = font,
                .size = size,
                .para = word.breaks > 0,
                .line = line_start,
                .fixed = marker or sp.flags.block,
                .marker = marker,
                .space = prev_space,
                .quote = if (sp.flags.quote) o.size else 0,
            });
            // Onde o pedaço vai na tela: na ordem visual, se a linha tem texto RTL, em um ou
            // mais trechos (a palavra se quebra onde o nível do algoritmo muda).
            const vline: ?Plan.Line = if (planned) |p| p.lineOf(piece) else null;
            const n_runs = if (planned) |p| p.runCount(piece) else 0;
            if (planned != null) {
                if (vline != null and vline.?.right) any_right = true else any_left = true;
                if (piece == 0) first_right = vline != null and vline.?.right;
                last_line = vline;
            }
            for (0..@max(n_runs, 1)) |ri| {
                const r: Plan.Run = if (n_runs > 0) planned.?.run(piece, ri) else .{ .from = 0, .to = s.len, .w = w, .x = x, .rtl = false };
                const rs = if (atomic) s else r.slice(s);
                const dir: bidi.Dir = if (r.rtl) .rtl else if (vline != null) .ltr else .auto;
                const px = r.x;
                if (planned != null) {
                    vis_lo = @min(vis_lo, px);
                    vis_hi = @max(vis_hi, px + r.w);
                    if (qa.on() and o.msg_id != 0 and !marker) qa_lines.add(o.msg_id, x0 + px, y0 + y, r.w, cur_h);
                }
                if (watched and qa_runs_n < qa_runs.len) {
                    const at: u32 = @intCast(@intFromPtr(word.text.ptr) - @intFromPtr(o.base.?) + (if (atomic) 0 else r.from));
                    const g = if (marker) markerGlyph(sp, font, size, s, x0 + px, r.w, dir) else MarkerGlyph{ .x = x0 + px, .w = r.w };
                    var q: QaRun = .{ .off = at, .len = @intCast(if (atomic) word.text.len else rs.len), .x = g.x, .y = y0 + y, .w = g.w, .rtl = r.rtl, .marker = marker };
                    // O marcador como foi desenhado (o número da lista numerada, na direção dele).
                    if (marker) {
                        const v = bidi.visualRun(s, dir == .rtl) orelse s;
                        q.shown_len = @intCast(@min(v.len, q.shown.len));
                        @memcpy(q.shown[0..q.shown_len], v[0..q.shown_len]);
                    }
                    qa_runs[qa_runs_n] = q;
                    qa_runs_n += 1;
                }
                if (dl) |l| {
                    var ol = o;
                    ol.line_h = cur_h;
                    if (sp.flags.block and gutter > 0) {
                        ol.code_line = if (block_cont) 0 else code_line;
                        ol.code_gutter = gutter;
                        ol.code_cont = block_cont;
                    }
                    if (line_start and ri == 0 and sp.flags.quote) d.rect(l, .{ .x = x0, .y = y0 + y, .w = 3, .h = cur_h }, th_col.c(.faint).alpha(o.color.a), 1.5);
                    // O realce de cada fileira lê a linha inteira do bloco desde o começo (a cor
                    // de uma string ou de um comentário continua depois da quebra); o que fica
                    // aberto para a linha de baixo sai da última fileira.
                    var row_syn = syn;
                    drawWord(l, th_col, sp, font, size, rs, x0 + px, y0 + y, r.w, pad, ol, mouse, &row_syn, dir, word_in.text, swp);
                    if (rest.len == 0) syn = row_syn;
                    // A seleção vem por cima: o fundo do código não pode cobri-la.
                    const sel_pad = if (sp.flags.block) quebra.codigoX(pad, ol.code_gutter) else pad;
                    const last_run = ri + 1 >= n_runs;
                    // Código e linha de bloco não se quebram por nível: saem pela primeira letra
                    // forte deles, e a seleção acompanha.
                    const mirror = if (sp.flags.code or sp.flags.block) bidi.baseRtl(word.text) else r.rtl and !atomic;
                    if (o.base) |base| select(l, th_col, base, if (atomic) word.text else rs, word.space_after and last_run, sp, font, size, sel_pad, x0 + px, y0 + y, r.w, space_w, ol, line_start and ri == 0, vline != null and vline.?.last and last_run, vline, x0, mirror, swp);
                    if (block_top and o.ctx != null) copy = .{ .sp = sp, .x = x0 + px, .y = y0 + y, .h = cur_h, .at_top = y == 0 };
                    if (copy) |*cp| if (cp.sp == sp) {
                        cp.h = y0 + y + cur_h - cp.y;
                    };
                }
            }
            piece += 1;
            line_start = false;
            x += w;
            max_w = @max(max_w, x);
            if (rest.len > 0) {
                x = 0;
                y += cur_h;
                line_start = true;
                prev_space = false;
                word = word_in;
                word.text = rest;
                word.breaks = 0;
                continue :pieces;
            }
            prev_space = word.space_after;
            if (word.space_after) x += space_w;
            break;
        }
    }
    if (copy) |cp| copyButton(o.ctx.?, dl.?, cp.sp, cp.x, cp.y, wrap, cp.h, cp.at_top, o, mouse);
    var m: Measure = .{ .h = y + cur_h, .w = max_w, .last_x = x };
    if (any_right) {
        // Com uma linha que ficou à esquerda, o texto ainda começa no 0.
        m.aligned = true;
        m.lo = if (any_left) 0 else vis_lo;
        m.hi = vis_hi;
        m.first_right = first_right;
        if (last_line) |ll| if (ll.right) {
            m.last_right = true;
            m.last_lo = ll.lo;
        };
    }
    if (planned != null and qa.on() and o.msg_id != 0) qa_lines.flush(o.msg_id);
    return m;
}

/// QA: cada linha de um texto com o plano vira a marcação "text-line:<mensagem>:<n>", com o
/// lugar dela na tela (qa_rtl.zig confere o alinhamento).
const QaLines = struct {
    n: u32 = 0,
    open: bool = false,
    r: d.Rect = undefined,

    fn add(q: *QaLines, id: u64, x: f32, y: f32, w: f32, h: f32) void {
        if (q.open and q.r.y == y) {
            const right = @max(q.r.x + q.r.w, x + w);
            q.r.x = @min(q.r.x, x);
            q.r.w = right - q.r.x;
            q.r.h = @max(q.r.h, h);
            return;
        }
        q.flush(id);
        q.r = .{ .x = x, .y = y, .w = w, .h = h };
        q.open = true;
    }

    fn flush(q: *QaLines, id: u64) void {
        if (!q.open) return;
        qa.mark(q.r, "text-line:{d}:{d}", .{ id, q.n });
        q.n += 1;
        q.open = false;
    }
};

/// Só emoji, mas personalizado sem imagem vira texto: aí não fica grande.
fn jumboShown(spans: []const md.Span) bool {
    if (emoji_images) return true;
    for (spans) |sp| if (sp.emoji != 0) return false;
    return true;
}

/// Byte do texto dentro da palavra que fica na coordenada `px`.
pub fn offsetAt(font: *c.ImFont, size: f32, t: []const u8, px: f32) u32 {
    var i: usize = 0;
    while (i < t.len) {
        const n = std.unicode.utf8ByteSequenceLength(t[i]) catch 1;
        const mid = d.width(font, size, t[0..i]) + d.width(font, size, t[i..@min(t.len, i + n)]) / 2;
        if (px < mid) return @intCast(i);
        i += n;
    }
    return @intCast(t.len);
}

/// `offsetAt` com as amostras de cor do trecho no caminho, se ele tem.
fn offsetIn(swl: ?*const Swatches, font: *c.ImFont, size: f32, t: []const u8, px: f32) u32 {
    return if (swl) |sw| sw.offsetAt(font, size, t, px) else offsetAt(font, size, t, px);
}

/// Desenha o fundo da seleção e responde à sonda do mouse, para um trecho (`text`, uma fatia
/// do conteúdo que começa em `base`). `vline`: a linha está na ordem visual (ver `Plan`), e o x
/// dos trechos não cresce junto com o texto; `line_start`/`line_end`, o trecho começa ou
/// termina a linha no texto; `mirror`, ele sai de trás para frente (o começo fica à direita).
/// `x0`: onde o texto começa. `swl`: as amostras de cor do trecho (a largura delas entra no
/// caminho da seleção e da sonda).
fn select(dl: *c.ImDrawList, th: anytype, base: [*]const u8, text: []const u8, space_after: bool, sp: *const md.Span, font: *c.ImFont, size: f32, pad: f32, x: f32, y: f32, w: f32, space_w: f32, o: Opts, line_start: bool, line_end: bool, vline: ?Plan.Line, x0: f32, mirror: bool, swl: ?*const Swatches) void {
    const start: u32 = @intCast(@intFromPtr(text.ptr) - @intFromPtr(base));
    const end: u32 = start + @as(u32, @intCast(text.len));
    const atomic = isMarker(sp) or sp.mention != .none or sp.emoji != 0;
    if (o.sel_from < o.sel_to and start < o.sel_to and end > o.sel_from) {
        var hx0 = x;
        var hx1 = x + w;
        if (!atomic and mirror) {
            const right = x + w - pad;
            if (o.sel_from > start) hx1 = right - d.width(font, size, text[0 .. o.sel_from - start]);
            if (o.sel_to < end) hx0 = right - d.width(font, size, text[0 .. o.sel_to - start]);
        } else if (!atomic) {
            if (o.sel_from > start) hx0 = x + pad + (if (swl) |sw| sw.widthTo(font, size, text, o.sel_from - start, true) else d.width(font, size, text[0 .. o.sel_from - start]));
            if (o.sel_to < end) hx1 = x + pad + (if (swl) |sw| sw.widthTo(font, size, text, o.sel_to - start, false) else d.width(font, size, text[0 .. o.sel_to - start]));
        }
        const sel_col = th.c(.accent).alpha(0.32);
        if (space_after and o.sel_to > end) {
            // Linha na ordem visual: o espaço até a próxima palavra do texto pode estar de
            // qualquer lado.
            if (vline) |vl| {
                if (vl.gap_hi > vl.gap_lo) d.rect(dl, .{ .x = x0 + vl.gap_lo, .y = y, .w = vl.gap_hi - vl.gap_lo, .h = o.line_h }, sel_col, 0);
            } else hx1 += space_w;
        }
        d.rect(dl, .{ .x = hx0, .y = y, .w = hx1 - hx0, .h = o.line_h }, sel_col, 0);
    }
    if (o.probe) |pr| if (pr.y >= y and pr.y < y + o.line_h) {
        if (vline) |vl| {
            // Só vale o trecho sob o mouse (com meio espaço de cada lado).
            if (pr.x >= x - space_w / 2 and pr.x < x + w + space_w / 2) {
                pr.on_text = true;
                const tw = @max(0, w - pad * 2);
                const rel = std.math.clamp(pr.x - x - pad, 0, tw);
                pr.out = if (atomic) (if (pr.x < x + w / 2) start else end) else if (mirror) start + offsetAt(font, size, text, tw - rel) else start + offsetIn(swl, font, size, text, rel);
            } else {
                // Fora dos trechos: antes do começo da linha (à direita, se ela é RTL) vale o
                // começo; depois do fim, o fim.
                const left = pr.x < x0 + vl.lo;
                const right = pr.x >= x0 + vl.hi;
                if (line_start and (if (vl.rtl) right else left)) pr.out = start;
                if (line_end and (if (vl.rtl) left else right)) pr.out = end;
            }
        } else if (pr.x >= x) {
            if (pr.x < x + w + (if (space_after) space_w else 0)) pr.on_text = true;
            pr.out = if (pr.x >= x + w) end else if (atomic) (if (pr.x < x + w / 2) start else end) else start + offsetIn(swl, font, size, text, pr.x - x - pad);
        } else if (line_start) pr.out = start;
    };
}

/// Onde o desenho do marcador de lista fica, num pedaço em `x` de largura `w` (a do "•"). Da
/// esquerda para a direita, na margem antes do texto: o "•" recuado, o número terminando
/// pouco antes do texto. Num parágrafo RTL (`dir` .rtl) o pedaço já foi para a direita do
/// texto, e o desenho é o espelho disso.
const MarkerGlyph = struct { x: f32, w: f32 };

fn markerGlyph(sp: *const md.Span, font: *c.ImFont, size: f32, s: []const u8, x: f32, w: f32, dir: bidi.Dir) MarkerGlyph {
    const gw = if (sp.flags.number) d.widthRun(font, size, s, dir) else w;
    const mirrored = dir == .rtl;
    if (sp.flags.number) return .{ .x = if (mirrored) x + size * 0.3 else x + w - size * 0.3 - gw, .w = gw };
    return .{ .x = if (mirrored) x + size * 0.9 else x - size * 0.9, .w = gw };
}

/// `dir`: a direção do trecho, se o algoritmo do parágrafo já resolveu (ver `Plan`); `auto`
/// decide pela primeira letra forte, como num texto sem RTL. `full`: numa fileira de bloco de
/// código, a linha inteira de onde `s` é um pedaço (o realce lê tudo, desde o estado `syn` do
/// começo da linha). `swl`: as amostras de cor do trecho (procuradas em `full`).
fn drawWord(dl: *c.ImDrawList, th: anytype, sp: *const md.Span, font: *c.ImFont, size: f32, s: []const u8, x: f32, y: f32, w: f32, pad: f32, o: Opts, mouse: c.ImVec2, syn: *syntax.State, dir: bidi.Dir, full: []const u8, swl: ?*const Swatches) void {
    const lh = o.line_h;
    const ty = y + (lh - size * 1.2) / 2;
    const r: d.Rect = .{ .x = x, .y = y + 1, .w = w, .h = lh - 2 };
    if (sp.flags.spoiler and !o.reveal_spoilers and !r.contains(mouse.x, mouse.y)) {
        d.rect(dl, r.inset(-1, 0), th.c(.code_bg).mix(th.c(.text), 0.08), 4);
        return;
    }
    if (sp.emoji != 0 and emoji_images) return drawEmoji(dl, sp, x, y, o, mouse);
    if (sp.flags.block) {
        // Linha fora da área visível (bloco comprido, rolado): não desenha.
        // Acima dela o realce ainda anda (um comentário aberto continua na
        // linha de baixo); abaixo, nada.
        const clip_lo = c.ImDrawList_GetClipRectMin(dl);
        const clip_hi = c.ImDrawList_GetClipRectMax(dl);
        // A fileira dentro da linha (a linha inteira, se ela coube).
        const inside = @intFromPtr(s.ptr) >= @intFromPtr(full.ptr) and @intFromPtr(s.ptr) + s.len <= @intFromPtr(full.ptr) + full.len;
        const line = if (inside) full else s;
        const row_from = if (inside) @intFromPtr(s.ptr) - @intFromPtr(full.ptr) else 0;
        const row_to = row_from + s.len;
        if (y >= clip_hi.y) return;
        if (y + lh <= clip_lo.y) {
            if (sp.lang != .none) {
                var lx = syntax.Lexer.init(sp.lang, line, syn);
                while (lx.next()) |_| {}
            }
            return;
        }
        // Linhas encostadas formam a caixa do bloco.
        d.rect(dl, .{ .x = x, .y = y, .w = w, .h = lh }, if (o.on_accent) d.Rgba.black.alpha(0.18) else th.c(.code_bg), 0);
        c.ImDrawList_PushClipRect(dl, d.v(x, y), d.v(x + w - pad, y + lh), true);
        const plain = if (o.on_accent) o.color else th.c(.text).mix(th.c(.accent), 0.15);
        const code_x = x + quebra.codigoX(pad, o.code_gutter);
        const num_col = if (o.on_accent) o.color.alpha(o.color.a * 0.5) else th.c(.faint);
        if (o.code_line > 0) {
            var nb: [12]u8 = undefined;
            const num = std.fmt.bufPrint(&nb, "{d}", .{o.code_line}) catch "";
            d.text(dl, font, size, code_x - 10 - d.width(font, size, num), ty, num_col, num);
        } else if (o.code_cont and o.code_gutter > 0) {
            // A fileira continua a de cima: um "↳" discreto no lugar do número.
            const mk = num_col.alpha(num_col.a * 0.7);
            const right = code_x - 10;
            const left = right - size * 0.55;
            const mid = ty + size * 0.68;
            d.line(dl, left, ty + size * 0.28, left, mid, mk, 1);
            d.line(dl, left, mid, right, mid, mk, 1);
            d.line(dl, right - size * 0.2, mid - size * 0.2, right, mid, mk, 1);
            d.line(dl, right - size * 0.2, mid + size * 0.2, right, mid, mk, 1);
        }
        // As amostras só com a fileira dentro da linha onde elas foram procuradas.
        const sw_row: ?*const Swatches = if (inside) swl else null;
        if (sp.lang == .none) {
            if (sw_row) |sw| {
                _ = sw.draw(dl, th, font, size, code_x, y, ty, plain, row_from, row_to, o, mouse);
            } else d.text(dl, font, size, code_x, ty, plain, s);
        } else {
            // Um pedaço por token, cada um na cor do seu tipo, só o que cai nesta fileira (o
            // token cortado pela quebra sai em dois pedaços da mesma cor). Passou da borda ou
            // da fileira: só lê o resto da linha (o realce da próxima depende dele).
            var lx = syntax.Lexer.init(sp.lang, line, syn);
            var tx = code_x;
            while (lx.next()) |t| {
                const t_from = @intFromPtr(t.text.ptr) - @intFromPtr(line.ptr);
                const a = @max(t_from, row_from);
                const b = @min(t_from + t.text.len, row_to);
                if (b <= a or tx > x + w) continue;
                const ink = tokenColor(th, t.kind, plain, o.on_accent);
                if (sw_row) |sw| {
                    tx = sw.draw(dl, th, font, size, tx, y, ty, ink, a, b, o, mouse);
                    continue;
                }
                const part = line[a..b];
                d.text(dl, font, size, tx, ty, ink, part);
                tx += d.width(font, size, part);
            }
        }
        c.ImDrawList_PopClipRect(dl);
        return;
    }
    if (sp.flags.code) {
        d.rect(dl, r, if (o.on_accent) d.Rgba.black.alpha(0.18) else th.c(.code_bg), 5);
        const ink = if (o.on_accent) o.color else th.c(.text).mix(th.c(.accent), 0.25);
        if (swl) |sw| if (sw.offsetOf(s)) |off| {
            _ = sw.draw(dl, th, font, size, x + pad, y, ty, ink, off, off + s.len, o, mouse);
            return;
        };
        d.text(dl, font, size, x + pad, ty, ink, s);
        return;
    }
    if (sp.mention == .stamp) {
        d.rect(dl, r, if (o.on_accent) d.Rgba.white.alpha(0.18) else th.c(.code_bg), 4);
        d.text(dl, font, size, x + pad, ty, o.color, s);
        const v = sp.mention.stamp;
        qa.mark(r, "stamp:{d}", .{md.stampOf(v).unix});
        // "em 2 horas": a hora certa fica a um passar de mouse.
        if (o.ctx) |ctx| if (d.sobMouse(r, mouse)) {
            var tb: [96]u8 = undefined;
            d.tip(ctx, r, stampText(&tb, (v >> 8) << 8 | 'F'), true);
        };
        return;
    }
    if (sp.mention != .none) {
        d.rect(dl, r, if (o.on_accent) d.Rgba.white.alpha(0.22) else th.c(.mention).alpha(0.22), 4);
        const ink = if (o.on_accent) o.color else th.c(.mention).mix(th.c(.text), 0.45);
        // O ícone do cargo depois do "@" (ui/cargo_icone.zig), no lugar que o layout guardou.
        if (frame_ctx) |fc| if (roleIcon(fc.store, sp)) |ro| if (s.len > 1) {
            const at_w = d.width(font, size, "@");
            d.text(dl, font, size, x + pad, ty, ink, "@");
            _ = cargo_icone.desenhar(fc, dl, ro, x + pad + at_w - 3, y + lh / 2, size, ink.a);
            d.text(dl, font, size, x + pad + at_w + size + 3, ty, ink, s[1..]);
            if (o.ctx) |ctx| mentionClick(ctx, sp, r, mouse, o.guild);
            return;
        };
        d.text(dl, font, size, x + pad, ty, ink, s);
        if (sp.mention == .user and s.len > 1) qa.mark(r, "nome:mention:{d}:{s}", .{ sp.mention.user, d.utf8Prefix(s[1..], 20) });
        if (o.ctx) |ctx| mentionClick(ctx, sp, r, mouse, o.guild);
        return;
    }
    if (sp.flags.link) {
        const lc = if (o.on_accent) o.color else th.c(.link);
        d.textDir(dl, font, size, x, ty, lc, s, dir);
        qa.mark(r, "link:{s}", .{s[0..@min(s.len, 48)]});
        const over = d.sobMouse(r, mouse);
        if (o.underline_links or over) d.line(dl, x, ty + size * 1.12, x + w, ty + size * 1.12, lc.alpha(0.5), 1);
        // Clique abre no navegador (soltar sem arrastar, para não brigar com a seleção).
        if (over) {
            c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
            const drag = c.ImGui_GetMouseDragDelta(0, -1);
            if (c.ImGui_IsMouseReleased(0) and @abs(drag.x) + @abs(drag.y) < 4) {
                // Link do Discord abre aqui dentro; o resto, no navegador. O mascarado (o texto
                // mostra outra coisa) pergunta antes, com o endereço de verdade (ui/link_confirm.zig).
                // Sem contexto (sem como perguntar), só o link sem máscara abre.
                if (o.ctx) |ctx| @import("links.zig").openFrom(ctx, sp.target(), sp.text, o.from_card) else if (sp.url.len == 0) @import("attachments.zig").openUrl(sp.target());
            }
            // Link com texto: o endereço de verdade aparece antes do clique.
            if (sp.url.len > 0) if (o.ctx) |ctx| d.tip(ctx, r, sp.url, true);
        }
        return;
    }
    if (isMarker(sp)) {
        const g = markerGlyph(sp, font, size, s, x, w, dir);
        d.textDir(dl, font, size, g.x, ty, o.color, s, if (dir == .rtl) .rtl else .ltr);
        return;
    }
    var color = if (sp.flags.bold or sp.flags.head != 0) o.color.mix(th.c(.text), if (o.on_accent) 0 else 0.4) else o.color;
    if (sp.flags.sub) color = if (o.on_accent) color.alpha(color.a * 0.75) else th.c(.muted).alpha(o.color.a);
    // O código de cor: a amostra e o código depois dela.
    const drawn = if (swl) |sw| if (sw.offsetOf(s)) |off| blk: {
        _ = sw.draw(dl, th, font, size, x, y, ty, color, off, off + s.len, o, mouse);
        break :blk true;
    } else false else false;
    if (!drawn) d.textDir(dl, font, size, x, ty, color, s, dir);
    if (sp.flags.strike) d.line(dl, x, ty + size * 0.62, x + w, ty + size * 0.62, color, 1.2);
}

/// `@alguém` abre o cartão de perfil; `#canal` abre o canal. O botão direito
/// abre o menu de quem (ou do que) foi mencionado.
fn mentionClick(ctx: *d.Ctx, sp: *const md.Span, r: d.Rect, mouse: c.ImVec2, guild: u64) void {
    switch (sp.mention) {
        .user => |id| qa.mark(r, "mention:{d}", .{id}),
        .channel => |id| qa.mark(r, "mention-channel:{d}", .{id}),
        .command => |id| qa.mark(r, "mention-command:{d}", .{id}),
        .nav => |v| qa.mark(r, "mention-nav:{t}", .{v}),
        .role => |id| return roleClick(ctx, id, r, mouse),
        else => return,
    }
    if (!d.sobMouse(r, mouse) or ctx.st.popup != .none) return;
    // Lugar do servidor que o app não abre (o guia, os cargos vinculados): só a dica.
    if (sp.mention == .nav and !navOpens(ctx, sp.mention.nav, guild)) {
        d.tip(ctx, r, i18n.tr("Isto só abre no app oficial", "This only opens in the official app"), true);
        return;
    }
    // A lista de mensagens não começa uma seleção neste clique.
    ctx.hot = true;
    c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    const left = c.ImGui_IsMouseClicked(0);
    const right = c.ImGui_IsMouseClicked(1);
    if (!left and !right) return;
    switch (sp.mention) {
        .user => |id| if (ctx.store.user(id) != null) {
            ctx.popup(if (left) .{ .profile = .{ .user = id, .x = r.right() + 4, .y = r.y, .guild = guild } } else .{ .menu = .{ .kind = .user, .id = id, .x = mouse.x, .y = mouse.y } });
        } else if (left) ctx.st.showToast(ctx.now_ms, false, "não conheço essa pessoa ainda", "that user isn't known yet", .{}),
        .channel => |id| {
            if (ctx.store.channel(id) == null) {
                if (left) ctx.st.showToast(ctx.now_ms, false, "esse canal não está nesta conta", "that channel isn't on this account", .{});
            } else if (left) {
                ctx.act(.{ .select_channel = id });
            } else ctx.popup(.{ .menu = .{ .kind = .channel, .id = id, .x = mouse.x, .y = mouse.y } });
        },
        // O comando de um bot: abre o formulário dele na conversa aberta, como o Discord põe
        // o comando na caixa (ui/interact.zig).
        .command => |id| if (left) @import("interact.zig").openMention(ctx, ctx.st.activeChannel() orelse 0, id, md.commandName(sp)),
        .nav => |v| if (left) switch (v) {
            .customize => ctx.popup(.{ .onboarding = .{ .guild = guild } }),
            .browse => @import("explorar_canais.zig").abrir(ctx, guild),
            .guide, .linked_roles => {},
        },
        else => {},
    }
}

/// `@cargo`: com "Membros por cargo" ligado, o clique abre quem tem o cargo
/// (ui/membros_cargo.zig). Desligado, nada muda: a menção não reage ao mouse, e o clique
/// é da mensagem, como sempre. O botão direito continua sendo o menu da mensagem.
fn roleClick(ctx: *d.Ctx, id: u64, r: d.Rect, mouse: c.ImVec2) void {
    const mc = @import("membros_cargo.zig");
    const gid = mc.servidorDaMencao(ctx, id) orelse return;
    qa.mark(r, "mention-role:{d}", .{id});
    if (!d.sobMouse(r, mouse) or ctx.st.popup != .none) return;
    c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    if (!c.ImGui_IsMouseClicked(0)) return;
    // A lista de mensagens não começa uma seleção neste clique.
    ctx.hot = true;
    mc.abrir(ctx, gid, id);
}

/// O app abre este lugar do servidor? As boas-vindas só num servidor que tem; explorar
/// canais, onde dá.
fn navOpens(ctx: *d.Ctx, v: md.Nav, guild: u64) bool {
    if (guild == 0) return false;
    return switch (v) {
        .customize => if (ctx.store.guild(guild)) |g| g.onboarding else false,
        .browse => @import("explorar_canais.zig").disponivel(ctx, guild),
        .guide, .linked_roles => false,
    };
}

/// Emoji personalizado: a imagem num quadrado fixo (mede e desenha igual, com
/// ou sem a imagem carregada). Fora da área visível nem pede ao cache.
fn drawEmoji(dl: *c.ImDrawList, sp: *const md.Span, x: f32, y: f32, o: Opts, mouse: c.ImVec2) void {
    const ctx = frame_ctx orelse return;
    const box = o.emoji_box;
    const r: d.Rect = .{ .x = x + 1, .y = y + (o.line_h - box) / 2, .w = box, .h = box };
    const clip_lo = c.ImDrawList_GetClipRectMin(dl);
    const clip_hi = c.ImDrawList_GetClipRectMax(dl);
    if (r.y >= clip_hi.y or r.bottom() <= clip_lo.y) return;
    qa.mark(r, "emoji-inline:{d}", .{sp.emoji});
    const over = d.sobMouse(r, mouse);
    emoji_img.draw(ctx, dl, sp.emoji, sp.emoji_anim, r, o.color.a, over, true);
    if (over) {
        var nb: [72]u8 = undefined;
        d.tip(ctx, r, std.fmt.bufPrint(&nb, ":{s}:", .{sp.emojiName()}) catch "", true);
        // Um clique: de onde é o emoji, como no Discord (ui/extras.zig).
        if (c.ImGui_IsMouseClicked(0)) @import("extras.zig").abrirOrigem(ctx, sp.emoji, sp.emoji_anim, sp.emojiName(), r.right() + 6, r.y);
    }
}

/// Cores do realce, tiradas do tema (funcionam no claro e no escuro).
pub fn tokenColor(th: anytype, k: syntax.Kind, plain: d.Rgba, on_accent: bool) d.Rgba {
    // Em cima da cor de destaque (bolha própria) só o comentário muda.
    if (on_accent) return if (k == .comment) plain.alpha(plain.a * 0.6) else plain;
    const ink = th.c(.text);
    return switch (k) {
        .plain => plain,
        .keyword => th.c(.accent).mix(ink, 0.2),
        .type => th.c(.link).mix(ink, 0.25),
        .string => th.c(.online).mix(ink, 0.3),
        .number => th.c(.idle).mix(ink, 0.25),
        .comment => th.c(.faint),
        .add => th.c(.online),
        .del => th.c(.danger),
    };
}

/// "Copiar" no canto do bloco de código: aparece com o mouse em cima do
/// bloco e copia o código (sem as crases), as linhas como estão no texto, sem as
/// quebras da tela. Fica embaixo quando o bloco abre a mensagem, para não brigar
/// com a barra de ações. `h`: a altura do bloco na tela, com as fileiras das linhas
/// que quebraram.
fn copyButton(ctx: *d.Ctx, dl: *c.ImDrawList, sp: *const md.Span, x: f32, y: f32, wrap: f32, h: f32, at_top: bool, o: Opts, mouse: c.ImVec2) void {
    const block: d.Rect = .{ .x = x, .y = y, .w = wrap, .h = h };
    const lines = h / @max(o.line_h, 1);
    const font = o.family.get(.semibold);
    const caption = i18n.tr("Copiar", "Copy");
    const fs: f32 = 12;
    const bh = @min(o.line_h - 2, 20);
    const bw = d.width(font, fs, caption) + 16;
    const by = if (at_top and lines > 1.5) block.bottom() - bh - 2 else block.y + 1;
    const br: d.Rect = .{ .x = block.right() - bw - 4, .y = by, .w = bw, .h = bh };
    const off = if (o.base) |b| @intFromPtr(sp.text.ptr) -% @intFromPtr(b) else 0;
    qa.mark(br, "code-copy:{d}:{d}", .{ o.msg_id, off });
    if (!d.sobMouse(block, mouse) or ctx.st.popup != .none) return;
    const over = br.contains(mouse.x, mouse.y);
    const th = ctx.th;
    d.rect(dl, br, (if (over) th.c(.accent) else th.c(.elevated)).alpha(if (over) 1 else 0.92), 5);
    if (!over) d.border(dl, br, th.c(.border), 5, 1);
    d.text(dl, font, fs, br.x + 8, d.centerY(br, fs), if (over) th.c(.accent_text) else th.c(.muted), caption);
    // "Imagem", ao lado (ui/codigo_imagem.zig).
    const rot = i18n.tr("Imagem", "Image");
    const iw = d.width(font, fs, rot) + 16;
    if (ctx.st.settings.code_image and !ctx.pip and wrap > bw + iw + 24) {
        const ir: d.Rect = .{ .x = br.x - iw - 4, .y = by, .w = iw, .h = bh };
        qa.mark(ir, "code-image:{d}:{d}", .{ o.msg_id, off });
        const io = ir.contains(mouse.x, mouse.y);
        d.rect(dl, ir, (if (io) th.c(.accent) else th.c(.elevated)).alpha(if (io) 1 else 0.92), 5);
        if (!io) d.border(dl, ir, th.c(.border), 5, 1);
        d.text(dl, font, fs, ir.x + 8, d.centerY(ir, fs), if (io) th.c(.accent_text) else th.c(.muted), rot);
        if (io) {
            ctx.hot = true;
            c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
            if (c.ImGui_IsMouseClicked(0)) @import("codigo_imagem.zig").open(ctx, sp.text, sp.lang);
        }
    }
    if (!over) return;
    // A lista de mensagens não começa uma seleção neste clique.
    ctx.hot = true;
    c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    if (c.ImGui_IsMouseClicked(0)) {
        const copy = ctx.st.gpa.dupe(u8, sp.text) catch return;
        ctx.act(.{ .copy = copy });
    }
}
