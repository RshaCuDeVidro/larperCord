//! Um tema carregado de um arquivo KDL: paleta, tokens de cor, fontes,
//! estilos nomeados e a árvore de layout. Ver `themes/README.md`.
const std = @import("std");
const kdl = @import("kdl.zig");
const color = @import("color.zig");
pub const fx = @import("fx.zig");
pub const schema = @import("schema.zig");
pub const heranca = @import("heranca.zig");
/// De onde vêm os temas de `extends` (bases.zig tem os de sempre).
pub const Bases = heranca.Bases;
pub const parts = @import("parts.zig");
pub const Rgba = color.Rgba;

pub const Token = enum {
    bg,
    rail,
    sidebar,
    surface,
    elevated,
    overlay,
    text,
    muted,
    faint,
    accent,
    accent_text,
    border,
    hover,
    selected,
    online,
    idle,
    dnd,
    danger,
    mention,
    link,
    code_bg,
    bubble_self,
    bubble_self_text,
    bubble_other,
    shadow,
};

pub const Style = struct {
    bg: ?Rgba = null,
    radius: f32 = 0,
    border: ?Rgba = null,
    border_width: f32 = 1,
    /// Tamanho da sombra (0 = sem sombra).
    shadow: f32 = 0,
    /// Cor da borda quando o mouse está em cima (efeito de "foco").
    glow: ?Rgba = null,
    /// Reflexo de vidro no topo (degradê claro + linha de luz).
    sheen: bool = false,
    /// Primitivas novas (gradiente, grão, borda por lado…); null = estilo simples.
    box: ?*const fx.Box = null,
};

pub const Mode = enum { dark, light };

/// Opção que o tema oferece nas Configurações (liga/desliga).
pub const Option = struct {
    name: []const u8,
    label: []const u8,
    description: []const u8 = "",
    /// Versões em inglês (`label-en=`, `description-en=`); vazias = usa as de cima.
    label_en: []const u8 = "",
    description_en: []const u8 = "",
    default: bool = true,
};

pub const LoadOptions = struct {
    wal: ?*const [16]Rgba = null,
    mode: Mode = .dark,
    /// Valores escolhidos pelo usuário para as opções do tema.
    overrides: ?*const std.StringHashMapUnmanaged(bool) = null,
    /// Recebe os avisos da checagem do esquema com linha e coluna (--theme-check, LSP).
    report: ?*schema.Report = null,
    /// De onde vêm as bases de `extends` (sem isto, `extends` é erro).
    bases: ?Bases = null,
    /// Quem é este tema (o caminho, ou "builtin:nome"): `extends` com o próprio nome
    /// leva ao tema de baixo com esse nome (o embutido), não a ele mesmo.
    self: []const u8 = "",
};

/// Cor sobrescrita num pedaço do layout (`c-text="#fff"` num nó).
pub const Override = struct { tok: Token, color: Rgba };

/// `metrics motion-style=`: `ease` assenta sem passar do ponto, `spring` passa um tico e
/// volta, `none` desliga as animações (ui/anim.zig `Style`).
pub const MotionStyle = enum { ease, spring, none };

pub const Theme = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "sem nome",
    description: []const u8 = "",
    description_en: []const u8 = "",
    author: []const u8 = "",
    /// Tipo de miniatura nas configurações (classic, glass, terminal, bubbles, zen).
    preview: []const u8 = "classic",
    colors: std.EnumArray(Token, Rgba),
    roles: [8]Rgba,
    font_ui: [:0]const u8 = "Inter",
    font_mono: [:0]const u8 = "JetBrains Mono",
    font_size: f32 = 16,
    radius: f32 = 6,
    /// O movimento da interface (`metrics motion-style= motion-speed=`): a curva do que
    /// anda e a velocidade de tudo. `none` desliga as animações, como "Reduzir movimento".
    motion_style: MotionStyle = .spring,
    motion_speed: f32 = 1,
    /// Fundo da janela tem transparência (o compositor pode aplicar blur).
    transparent: bool = false,
    styles: std.StringHashMapUnmanaged(Style) = .empty,
    layout: ?*const kdl.Node = null,
    /// O layout tem o painel com o botão de configurações? Sem ele, o cabeçalho põe um.
    has_user_panel: bool = true,
    /// O layout tem lista de membros (o cabeçalho mostra o botão de esconder).
    has_member_list: bool = true,
    /// Sobrescritas efetivas de cada nó (já incluindo as dos pais).
    node_colors: std.AutoHashMapUnmanaged(*const kdl.Node, []const Override) = .empty,
    /// Primitivas novas dos nós que usam alguma (`fx.zig`). Vazio na maioria.
    node_fx: std.AutoHashMapUnmanaged(*const kdl.Node, *const fx.NodeFx) = .empty,
    /// Partes de dentro dos componentes com estados (`parts.zig`). null = sem `parts`.
    parts: ?*const parts.Table = null,
    mode: Mode = .dark,
    options: []const Option = &.{},
    option_values: std.StringHashMapUnmanaged(bool) = .empty,
    /// O que o esquema não conhece (componente, propriedade, valor fora da faixa): o
    /// tema carrega assim mesmo, e o app mostra o primeiro aviso (schema.zig).
    warnings: []const schema.Issue = &.{},
    /// Variáveis de `vars` (com as da base), para completar `$` no editor.
    var_names: []const []const u8 = &.{},

    /// Valor de uma opção do tema (`$nome` nas propriedades, `when="nome"`).
    pub fn option(t: *const Theme, name: []const u8) ?bool {
        return t.option_values.get(name);
    }

    pub fn deinit(t: *Theme) void {
        t.arena.deinit();
    }

    pub fn c(t: *const Theme, tok: Token) Rgba {
        return t.colors.get(tok);
    }

    pub fn style(t: *const Theme, name: ?[]const u8) ?Style {
        const n = name orelse return null;
        return t.styles.get(n);
    }

    pub fn role(t: *const Theme, i: u8) Rgba {
        return t.roles[i % t.roles.len];
    }

    /// Valores atuais dos tokens, na ordem que as expressões guardadas usam.
    pub fn tokenValues(t: *const Theme) []const Rgba {
        return &t.colors.values;
    }

    pub fn nodeFx(t: *const Theme, n: *const kdl.Node) ?*const fx.NodeFx {
        if (t.node_fx.count() == 0) return null;
        return t.node_fx.get(n);
    }

    /// A cor de um token como o primeiro `componente` do layout a vê, com os `c-…` dele e
    /// dos pais (sem o componente ou sem sobrescrita, a do tema). A miniatura das
    /// Configurações pinta a barra lateral da cor da lista de canais: no escritorio claro,
    /// a berinjela é só da coluna dela.
    pub fn colorAt(t: *const Theme, componente: []const u8, tok: Token) Rgba {
        var out = t.c(tok);
        if (t.node_colors.count() == 0) return out;
        const n = findNode(t.layout orelse return out, componente) orelse return out;
        for (t.node_colors.get(n) orelse return out) |o| if (o.tok == tok) {
            out = o.color;
        };
        return out;
    }
};

fn findNode(n: *const kdl.Node, name: []const u8) ?*const kdl.Node {
    if (std.mem.eql(u8, n.name, name)) return n;
    for (n.children) |*ch| if (findNode(ch, name)) |f| return f;
    return null;
}

/// Texto secundário legível em qualquer tema, inclusive os de outras pessoas: o traço fino das
/// letras pequenas já perde contraste, e abaixo disto ele some no fundo. Sobe em direção à cor
/// do texto só o quanto precisa, então a hierarquia texto > muted > faint continua.
fn hasNode(n: *const kdl.Node, name: []const u8) bool {
    if (std.mem.eql(u8, n.name, name)) return true;
    for (n.children) |*ch| if (hasNode(ch, name)) return true;
    return false;
}

fn legibleText(t: *Theme) void {
    const wanted = [_]struct { tok: Token, min: f32 }{ .{ .tok = .muted, .min = 5.5 }, .{ .tok = .faint, .min = 4.5 } };
    const backs = [_]Token{ .bg, .surface, .sidebar, .elevated };
    const text = t.colors.get(.text);
    for (wanted) |w| {
        const base = t.colors.get(w.tok);
        var k: f32 = 0;
        while (k <= 1) : (k += 0.05) {
            const col = base.mix(text, k);
            for (backs) |b| {
                if (col.contrast(t.colors.get(b)) < w.min) break;
            } else {
                t.colors.set(w.tok, col);
                break;
            }
        } else t.colors.set(w.tok, text);
    }
}

pub const fallback_palette = [16]u32{
    0x15161b, 0xe06c75, 0x98c379, 0xe5c07b, 0x7aa2f7, 0xc678dd, 0x56b6c2, 0xd7dae0,
    0x5c6370, 0xe06c75, 0x98c379, 0xe5c07b, 0x7aa2f7, 0xc678dd, 0x56b6c2, 0xf0f2f5,
};

pub const LoadError = error{ SyntaxError, OutOfMemory, InvalidTheme };

pub const Diagnostic = struct {
    line: u32 = 0,
    column: u32 = 0,
    message: []const u8 = "",
    /// Arquivo do erro quando ele está na base de `extends` (vazio = o próprio tema).
    file: []const u8 = "",
    /// Onde ficam `message` e `file` montados na hora (não copie o Diagnostic depois do erro).
    msg_buf: [240]u8 = undefined,
    file_buf: [200]u8 = undefined,
    /// Os arquivos da corrente enquanto o tema carrega: `fail` acha de onde veio o nó.
    files: []const heranca.File = &.{},

    fn set(d: *Diagnostic, file: []const u8, line: u32, col: u32, msg: []const u8) void {
        d.line = line;
        d.column = col;
        const m = @min(msg.len, d.msg_buf.len);
        @memcpy(d.msg_buf[0..m], msg[0..m]);
        d.message = d.msg_buf[0..m];
        const f = @min(file.len, d.file_buf.len);
        @memcpy(d.file_buf[0..f], file[0..f]);
        d.file = d.file_buf[0..f];
    }
};

/// Carrega um tema. `wal` é a paleta do pywal (se houver); o tema decide se
/// usa (`palette "wal"`) ou define a própria.
pub fn load(gpa: std.mem.Allocator, src: []const u8, wal: ?*const [16]Rgba, diag: ?*Diagnostic) LoadError!Theme {
    return loadWith(gpa, src, .{ .wal = wal }, diag);
}

/// Nó vale para o modo atual? (`colors mode=light { … }` só no claro.)
fn forMode(n: *const kdl.Node, mode: Mode) bool {
    const m = n.str("mode") orelse return true;
    return std.mem.eql(u8, m, @tagName(mode));
}

/// Nó de topo vale agora? Respeita `mode=` e `when=`/`unless=` (opções).
fn applies(t: *const Theme, n: *const kdl.Node, mode: Mode) bool {
    if (!forMode(n, mode)) return false;
    if (n.str("when")) |o| if (!(t.option(o) orelse false)) return false;
    if (n.str("unless")) |o| if (t.option(o) orelse false) return false;
    return true;
}

/// Propriedade booleana que pode apontar para uma opção: `sheen="$brilho"`.
fn flagOrOption(t: *const Theme, n: *const kdl.Node, key: []const u8) ?bool {
    const v = n.prop(key) orelse return null;
    if (v.asString()) |s| if (s.len > 1 and s[0] == '$') {
        if (s[1] == '!') return if (t.option(s[2..])) |o| !o else null;
        return t.option(s[1..]);
    };
    return v.asBool();
}

pub fn loadWith(gpa: std.mem.Allocator, src: []const u8, lo: LoadOptions, diag: ?*Diagnostic) LoadError!Theme {
    const wal = lo.wal;
    var t: Theme = .{
        .mode = lo.mode,
        .arena = std.heap.ArenaAllocator.init(gpa),
        .colors = undefined,
        .roles = undefined,
    };
    errdefer t.arena.deinit();
    const a = t.arena.allocator();

    // Os nós do KDL apontam para o texto: guarda uma cópia junto do tema.
    const owned_src = try a.dupe(u8, src);
    var kd: kdl.Diagnostic = .{};
    const own = kdl.parse(a, owned_src, &kd) catch |err| {
        if (diag) |d| d.* = .{ .line = kd.line, .column = kd.column, .message = kd.message };
        return err;
    };
    // `extends`, `vars` e a checagem do esquema (heranca.zig, schema.zig): daqui em diante
    // os nós já vêm com a base e as variáveis trocadas.
    var problem: heranca.Problem = .{};
    const prep = heranca.prepare(a, own, .{ .bases = lo.bases, .self = lo.self, .light = lo.mode == .light, .report = lo.report }, &problem) catch |err| {
        if (err == error.InvalidTheme) if (diag) |d| d.set(problem.file, problem.line, problem.col, problem.message);
        return err;
    };
    const nodes = prep.nodes;
    t.warnings = prep.warnings;
    t.var_names = prep.var_names;
    if (diag) |d| d.files = prep.files;
    defer if (diag) |d| {
        d.files = &.{};
    };

    // Paleta: do pywal, do próprio tema ou a padrão.
    var pal: [16]Rgba = undefined;
    for (fallback_palette, 0..) |v, i| pal[i] = Rgba.hex(v);
    // Opções do tema (vêm antes porque estilos podem depender delas).
    var opts: std.ArrayList(Option) = .empty;
    for (nodes) |*n| {
        if (!std.mem.eql(u8, n.name, "options")) continue;
        for (n.children) |*ch| {
            const oname = (ch.arg(0) orelse return fail(diag, ch, "opção sem nome")).asString() orelse return fail(diag, ch, "nome da opção deve ser string");
            const o: Option = .{
                .name = oname,
                .label = ch.str("label") orelse oname,
                .description = ch.str("description") orelse "",
                .label_en = ch.str("label-en") orelse "",
                .description_en = ch.str("description-en") orelse "",
                .default = ch.flag("default") orelse true,
            };
            // Com `extends`, a opção do tema troca a da base com o mesmo nome, no lugar dela.
            for (opts.items) |*old| {
                if (std.mem.eql(u8, old.name, oname)) {
                    old.* = o;
                    break;
                }
            } else try opts.append(a, o);
            const value = if (lo.overrides) |ov| ov.get(oname) orelse o.default else o.default;
            try t.option_values.put(a, oname, value);
        }
    }
    t.options = try opts.toOwnedSlice(a);
    // O modo também vale como condição: `when=modo-claro`, `motion="$modo-escuro"`.
    try t.option_values.put(a, "modo-claro", lo.mode == .light);
    try t.option_values.put(a, "modo-escuro", lo.mode == .dark);

    for (nodes) |*n| {
        if (!std.mem.eql(u8, n.name, "palette") or !applies(&t, n, lo.mode)) continue;
        if (n.arg(0)) |v| if (v.asString()) |s| if (std.mem.eql(u8, s, "wal")) {
            if (wal) |w| pal = w.*;
            continue;
        };
        for (n.args, 0..) |v, i| {
            if (i >= 16) break;
            const s = v.asString() orelse continue;
            pal[i] = color.parseHex(std.mem.trimStart(u8, s, "#")) catch return fail(diag, n, "cor inválida na paleta");
        }
    }

    t.colors = defaults(&pal, lo.mode);
    t.roles = .{ pal[4], pal[1], pal[3], pal[5], pal[6], pal[12], pal[9], pal[13] };
    // No claro, cores de cargo mais escuras para ler bem sobre o branco.
    if (lo.mode == .light) for (&t.roles) |*r| {
        if (r.luma() > 0.45) r.* = r.mix(Rgba.black, 0.35);
    };

    const Look = struct {
        fn f(ctx: *const anyopaque, name: []const u8) ?Rgba {
            const th: *const Theme = @ptrCast(@alignCast(ctx));
            const tok = tokenFromName(name) orelse return null;
            return th.colors.get(tok);
        }
    };
    const resolver: color.Resolver = .{ .palette = &pal, .ctx = &t, .lookup = Look.f };
    var fcx: fx.Cx = .{ .a = a, .palette = &pal, .tokens = tokenIndex };
    // O último nó de cada estilo: com `extends`, o do tema junta as propriedades às da base.
    var style_nodes: std.StringHashMapUnmanaged(*const kdl.Node) = .empty;
    var part_rules: parts.Builder = .{};

    for (nodes) |*n| {
        if (!applies(&t, n, lo.mode)) continue;
        if (std.mem.eql(u8, n.name, "theme")) {
            if (n.arg(0)) |v| if (v.asString()) |s| {
                t.name = s;
            };
            t.description = n.str("description") orelse t.description;
            t.description_en = n.str("description-en") orelse t.description_en;
            t.author = n.str("author") orelse t.author;
            t.preview = n.str("preview") orelse t.preview;
        } else if (std.mem.eql(u8, n.name, "colors")) {
            for (n.children) |*ch| {
                const tok = tokenFromName(ch.name) orelse return fail(diag, ch, "token de cor desconhecido");
                const expr = (ch.arg(0) orelse return fail(diag, ch, "faltou a cor")).asString() orelse return fail(diag, ch, "a cor deve ser uma string");
                t.colors.set(tok, color.eval(expr, resolver) catch return fail(diag, ch, "expressão de cor inválida"));
            }
        } else if (std.mem.eql(u8, n.name, "roles")) {
            for (n.args, 0..) |v, i| {
                if (i >= t.roles.len) break;
                const s = v.asString() orelse continue;
                t.roles[i] = color.eval(s, resolver) catch return fail(diag, n, "cor de cargo inválida");
            }
        } else if (std.mem.eql(u8, n.name, "fonts")) {
            if (n.str("ui")) |s| t.font_ui = try a.dupeSentinel(u8, s, 0);
            if (n.str("mono")) |s| t.font_mono = try a.dupeSentinel(u8, s, 0);
            if (n.num("size")) |v| t.font_size = @floatCast(std.math.clamp(v, 6, 72));
        } else if (std.mem.eql(u8, n.name, "metrics")) {
            if (n.num("radius")) |v| t.radius = @floatCast(std.math.clamp(v, 0, 64));
            if (n.str("motion-style")) |v| t.motion_style = std.meta.stringToEnum(MotionStyle, v) orelse t.motion_style;
            if (n.num("motion-speed")) |v| t.motion_speed = @floatCast(std.math.clamp(v, 0.5, 2));
        } else if (std.mem.eql(u8, n.name, "window")) {
            if (n.flag("transparent")) |v| t.transparent = v;
        } else if (std.mem.eql(u8, n.name, "styles")) {
            for (n.children) |*child| {
                const sname = (child.arg(0) orelse return fail(diag, child, "estilo sem nome")).asString() orelse return fail(diag, child, "nome do estilo deve ser string");
                const ch = try withBaseStyle(a, &style_nodes, sname, child);
                var st: Style = .{};
                if (ch.str("bg")) |e| st.bg = color.eval(e, resolver) catch return fail(diag, ch, "bg inválido");
                if (ch.str("border")) |e| st.border = color.eval(e, resolver) catch return fail(diag, ch, "border inválido");
                if (ch.str("glow")) |e| st.glow = color.eval(e, resolver) catch return fail(diag, ch, "glow inválido");
                if (ch.num("radius")) |v| st.radius = @floatCast(v);
                if (ch.num("border-width")) |v| st.border_width = @floatCast(v);
                if (ch.num("shadow")) |v| st.shadow = @floatCast(v);
                st.sheen = flagOrOption(&t, ch, "sheen") orelse false;
                st.box = fx.parseBox(&fcx, ch, true) catch |err| return fxFail(err, fcx, diag);
                try t.styles.put(a, sname, st);
            }
        } else if (std.mem.eql(u8, n.name, "layout")) {
            t.layout = n;
        } else if (std.mem.eql(u8, n.name, "parts")) {
            part_rules.add(&fcx, n) catch |err| return fxFail(err, fcx, diag);
        }
    }
    t.parts = try part_rules.finish(a);
    legibleText(&t);
    t.has_user_panel = if (t.layout) |root| hasNode(root, "user-panel") else true;
    t.has_member_list = if (t.layout) |root| hasNode(root, "member-list") else true;
    if (t.layout == null) return fail(diag, null, "o tema precisa de um nó `layout`");
    try collectOverrides(&t, a, t.layout.?, &.{}, resolver, lo.mode, diag);
    collectFx(&t, a, t.layout.?, &fcx) catch |err| return fxFail(err, fcx, diag);
    t.transparent = t.transparent or t.colors.get(.bg).a < 0.999;
    return t;
}

/// Percorre o layout juntando `c-<token>=cor`, que valem para o nó e seus filhos.
/// `cl-…` vale só no modo claro e `cd-…` só no escuro.
fn collectOverrides(t: *Theme, a: std.mem.Allocator, n: *const kdl.Node, inherited: []const Override, r: color.Resolver, mode: Mode, diag: ?*Diagnostic) LoadError!void {
    var list: std.ArrayList(Override) = .empty;
    try list.appendSlice(a, inherited);
    for (n.props) |p| {
        const name = if (std.mem.startsWith(u8, p.key, "c-"))
            p.key[2..]
        else if (std.mem.startsWith(u8, p.key, "cl-") and mode == .light)
            p.key[3..]
        else if (std.mem.startsWith(u8, p.key, "cd-") and mode == .dark)
            p.key[3..]
        else
            continue;
        const tok = tokenFromName(name) orelse return fail(diag, n, "token de cor desconhecido em c-…");
        const expr = p.value.asString() orelse return fail(diag, n, "a cor deve ser uma string");
        const col = color.eval(expr, r) catch return fail(diag, n, "expressão de cor inválida");
        try list.append(a, .{ .tok = tok, .color = col });
    }
    const effective = try list.toOwnedSlice(a);
    if (effective.len > 0) try t.node_colors.put(a, n, effective);
    for (n.children) |*ch| try collectOverrides(t, a, ch, effective, r, mode, diag);
}

/// Primitivas novas de cada nó do layout (`gradient=`, `label … tracking=`, …).
fn collectFx(t: *Theme, a: std.mem.Allocator, n: *const kdl.Node, cx: *fx.Cx) fx.Error!void {
    for (n.children) |*ch| {
        const bg_is_token = if (ch.str("bg")) |s| tokenFromName(s) != null else true;
        if (try fx.parseNode(cx, ch, bg_is_token)) |x| try t.node_fx.put(a, ch, x);
        // Os `span` são parte do `label`, não nós do layout.
        if (!std.mem.eql(u8, ch.name, "label")) try collectFx(t, a, ch, cx);
    }
}

fn fxFail(err: fx.Error, cx: fx.Cx, diag: ?*Diagnostic) LoadError {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    const p = cx.problem orelse return error.InvalidTheme;
    return fail(diag, p.node, p.message);
}

fn tokenIndex(name: []const u8) ?u8 {
    const tok = tokenFromName(name) orelse return null;
    return @intCast(@intFromEnum(tok));
}

fn fail(diag: ?*Diagnostic, n: ?*const kdl.Node, msg: []const u8) LoadError {
    if (diag) |d| {
        // O nó pode ser da base de `extends`: o erro aponta o arquivo dela.
        const file = if (n) |x| (if (x.file > 0 and x.file < d.files.len) d.files[x.file].label else "") else "";
        d.set(file, if (n) |x| x.line else 0, if (n) |x| x.col else 0, msg);
    }
    return error.InvalidTheme;
}

/// O estilo `name` deste nó, com as propriedades do estilo de mesmo nome da base de
/// `extends` antes das dele (as dele vencem). No mesmo arquivo, o último troca o anterior
/// inteiro, como sempre.
fn withBaseStyle(a: std.mem.Allocator, seen: *std.StringHashMapUnmanaged(*const kdl.Node), name: []const u8, n: *const kdl.Node) LoadError!*const kdl.Node {
    const prev = seen.get(name);
    var out = n;
    if (prev) |p| if (p.file != n.file) {
        const joined = try a.create(kdl.Node);
        joined.* = n.*;
        joined.props = try std.mem.concat(a, kdl.Prop, &.{ p.props, n.props });
        out = joined;
    };
    try seen.put(a, name, out);
    return out;
}

pub fn tokenFromName(name: []const u8) ?Token {
    var buf: [32]u8 = undefined;
    if (name.len > buf.len) return null;
    for (name, 0..) |ch, i| buf[i] = if (ch == '-') '_' else ch;
    return std.meta.stringToEnum(Token, buf[0..name.len]);
}

/// Tokens derivados da paleta; o tema sobrescreve o que quiser.
fn defaults(pal: *const [16]Rgba, mode: Mode) std.EnumArray(Token, Rgba) {
    if (mode == .light) return lightDefaults(pal);
    const bg = pal[0];
    const fg = pal[15];
    const black = Rgba.black;
    var e = std.EnumArray(Token, Rgba).initUndefined();
    e.set(.bg, bg.mix(fg, 0.035));
    e.set(.rail, bg.mix(black, 0.38));
    e.set(.sidebar, bg.mix(black, 0.18));
    e.set(.surface, bg.mix(fg, 0.035));
    e.set(.elevated, bg.mix(fg, 0.085));
    e.set(.overlay, bg.mix(black, 0.55));
    e.set(.text, fg);
    e.set(.muted, fg.mix(bg, 0.42));
    e.set(.faint, fg.mix(bg, 0.62));
    e.set(.accent, pal[4]);
    e.set(.accent_text, if (pal[4].luma() > 0.6) black else Rgba.white);
    e.set(.border, fg.alpha(0.08));
    e.set(.hover, fg.alpha(0.05));
    e.set(.selected, fg.alpha(0.10));
    e.set(.online, Rgba.hex(0x45b36b));
    e.set(.idle, Rgba.hex(0xe5a83b));
    e.set(.dnd, Rgba.hex(0xe5484d));
    e.set(.danger, Rgba.hex(0xe5484d));
    e.set(.mention, pal[4]);
    e.set(.link, pal[4].mix(fg, 0.25));
    e.set(.code_bg, bg.mix(black, 0.45));
    e.set(.bubble_self, pal[4]);
    e.set(.bubble_self_text, if (pal[4].luma() > 0.6) black else Rgba.white);
    e.set(.bubble_other, bg.mix(fg, 0.1));
    e.set(.shadow, black.alpha(0.35));
    return e;
}

/// Modo claro derivado da mesma paleta: papel quase branco com um toque da
/// cor de fundo, tinta escura e destaque escurecido para ter contraste.
fn lightDefaults(pal: *const [16]Rgba) std.EnumArray(Token, Rgba) {
    const white = Rgba.white;
    const black = Rgba.black;
    const tint = pal[0];
    const bg = white.mix(tint, 0.035);
    const ink = tint.mix(black, 0.55).mix(pal[15], 0.05);
    const accent = if (pal[4].luma() > 0.5) pal[4].mix(black, 0.3) else pal[4];
    var e = std.EnumArray(Token, Rgba).initUndefined();
    e.set(.bg, bg);
    e.set(.rail, white.mix(tint, 0.12));
    e.set(.sidebar, white.mix(tint, 0.07));
    e.set(.surface, bg);
    e.set(.elevated, white.mix(tint, 0.09));
    e.set(.overlay, white);
    e.set(.text, ink);
    e.set(.muted, ink.mix(bg, 0.4));
    e.set(.faint, ink.mix(bg, 0.6));
    e.set(.accent, accent);
    e.set(.accent_text, if (accent.luma() > 0.6) black else white);
    e.set(.border, ink.alpha(0.1));
    e.set(.hover, ink.alpha(0.05));
    e.set(.selected, accent.alpha(0.13));
    e.set(.online, Rgba.hex(0x23a55a));
    e.set(.idle, Rgba.hex(0xd08a12));
    e.set(.dnd, Rgba.hex(0xd83a42));
    e.set(.danger, Rgba.hex(0xd83a42));
    e.set(.mention, accent);
    e.set(.link, accent.mix(black, 0.1));
    e.set(.code_bg, bg.mix(ink, 0.07));
    e.set(.bubble_self, accent);
    e.set(.bubble_self_text, if (accent.luma() > 0.6) black else white);
    e.set(.bubble_other, white.mix(tint, 0.1));
    e.set(.shadow, black.alpha(0.12));
    return e;
}

test "modo claro, opções e cores por modo" {
    const src =
        \\options { option "brilho" label="Brilho" default=#false }
        \\colors { accent "#ff0000" }
        \\colors mode=light { accent "#00ff00" }
        \\styles { style "card" sheen="$brilho" }
        \\layout { column cl-text="#0000ff" { messages } }
    ;
    var dark = try loadWith(std.testing.allocator, src, .{ .mode = .dark }, null);
    defer dark.deinit();
    try std.testing.expectEqual(@as(f32, 1), dark.c(.accent).r);
    try std.testing.expect(!dark.style("card").?.sheen);
    try std.testing.expect(dark.node_colors.count() == 0);

    var ov: std.StringHashMapUnmanaged(bool) = .empty;
    defer ov.deinit(std.testing.allocator);
    try ov.put(std.testing.allocator, "brilho", true);
    var light = try loadWith(std.testing.allocator, src, .{ .mode = .light, .overrides = &ov }, null);
    defer light.deinit();
    try std.testing.expectEqual(@as(f32, 1), light.c(.accent).g);
    try std.testing.expect(light.style("card").?.sheen);
    try std.testing.expect(light.option("brilho").?);
    try std.testing.expect(light.c(.bg).luma() > 0.9);
}

test "carrega tema com tokens, estilos e layout" {
    const src =
        \\theme "teste" description="só um teste"
        \\palette "#000000" "#ff0000"
        \\colors {
        \\    accent "wal:1"
        \\    surface "mix(@accent, black, 0.5)"
        \\}
        \\fonts ui="JetBrains Mono" size=14
        \\styles { style "card" bg="@surface" radius=12 glow="@accent" }
        \\layout { row { messages } }
    ;
    var t = try load(std.testing.allocator, src, null, null);
    defer t.deinit();
    try std.testing.expectEqualStrings("teste", t.name);
    try std.testing.expectEqual(@as(f32, 1), t.c(.accent).r);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), t.c(.surface).r, 0.01);
    try std.testing.expectEqual(@as(f32, 12), t.style("card").?.radius);
    try std.testing.expectEqualStrings("JetBrains Mono", t.font_ui);
    try std.testing.expect(t.layout != null);
}

test "erro de tema aponta a linha" {
    var d: Diagnostic = .{};
    try std.testing.expectError(error.InvalidTheme, load(std.testing.allocator, "colors {\n  nao-existe \"#fff\"\n}\nlayout { messages }", null, &d));
    try std.testing.expectEqual(@as(u32, 2), d.line);
}

test "o que o esquema não conhece vira aviso, e o tema carrega assim mesmo" {
    var r: schema.Report = .{ .gpa = std.testing.allocator };
    defer r.deinit();
    var t = try loadWith(std.testing.allocator, "layout {\n  row {\n    messages tamanho=3\n    coisa\n  }\n}", .{ .report = &r }, null);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 2), t.warnings.len);
    try std.testing.expectEqual(@as(u32, 3), t.warnings[0].line);
    try std.testing.expectEqual(@as(u32, 14), t.warnings[0].col);
    try std.testing.expectEqual(schema.Severity.warning, t.warnings[0].severity);
    try std.testing.expectEqual(@as(u32, 4), t.warnings[1].line);
    try std.testing.expectEqual(@as(u32, 5), t.warnings[1].col);
    try std.testing.expectEqual(@as(usize, 2), r.items.items.len);
}

test "a cor que um componente vê: as sobrescritas do layout, a última vencendo" {
    var t = try load(std.testing.allocator,
        \\colors { sidebar "#ffffff" }
        \\layout { row { column c-sidebar="#000000" { channel-list c-sidebar="#3f0e40" }; messages } }
    , null, null);
    defer t.deinit();
    const lista = t.colorAt("channel-list", .sidebar);
    try std.testing.expectApproxEqAbs(@as(f32, 0x3f) / 255, lista.r, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0x0e) / 255, lista.g, 0.01);
    try std.testing.expectEqual(t.c(.sidebar), t.colorAt("messages", .sidebar));
    try std.testing.expectEqual(t.c(.sidebar), t.colorAt("member-list", .sidebar));
    try std.testing.expectEqual(t.c(.text), t.colorAt("channel-list", .text));
}

test "cores sobrescritas valem para os filhos" {
    var t = try load(std.testing.allocator,
        \\layout { column c-text="#ff0000" { messages; row c-muted="#00ff00" { composer } } }
    , null, null);
    defer t.deinit();
    const col = &t.layout.?.children[0];
    const msgs = &col.children[0];
    const comp = &col.children[1].children[0];
    try std.testing.expectEqual(@as(usize, 1), t.node_colors.get(msgs).?.len);
    try std.testing.expectEqual(@as(usize, 2), t.node_colors.get(comp).?.len);
}

test "primitivas novas: estilo, nó e erro com a linha" {
    var t = try load(std.testing.allocator,
        \\styles {
        \\    style "simples" bg="@surface" radius=4
        \\    style "rico" bg="@surface" gradient="@surface @elevated" grain="alpha(@text, 0.05)" hover-bg="@hover"
        \\}
        \\layout {
        \\    stack {
        \\        starfield color=faint color2="alpha(@accent, 0.5)"
        \\        column grain="alpha(@text, 0.04)" {
        \\            label text="a" tracking=3
        \\            label text="b"
        \\            row height=1 bg="alpha(@accent, 0.4)"
        \\            row height=2 bg=sidebar
        \\        }
        \\    }
        \\}
    , null, null);
    defer t.deinit();
    try std.testing.expect(t.style("simples").?.box == null);
    try std.testing.expect(t.style("rico").?.box.?.gradient != null);
    const stack = &t.layout.?.children[0];
    try std.testing.expect(t.nodeFx(&stack.children[0]).?.color("color2") != null);
    const col = &stack.children[1];
    try std.testing.expect(t.nodeFx(col).?.box.?.grain != null);
    try std.testing.expect(t.nodeFx(&col.children[0]).?.text != null);
    try std.testing.expect(t.nodeFx(&col.children[1]) == null);
    try std.testing.expect(t.nodeFx(&col.children[2]).?.bg != null);
    try std.testing.expect(t.nodeFx(&col.children[3]) == null);
    // A expressão acompanha os tokens do momento (cor escolhida, `c-…`).
    const e = t.style("rico").?.box.?.gradient.?.stops[0];
    t.colors.set(.surface, Rgba.hex(0x102030));
    try std.testing.expectApproxEqAbs(@as(f32, 0x20) / 255.0, e.eval(t.tokenValues()).g, 0.001);

    var d: Diagnostic = .{};
    try std.testing.expectError(error.InvalidTheme, load(std.testing.allocator, "layout {\n  row {\n    label tracking=2 color=\"@nada\"\n  }\n}", null, &d));
    try std.testing.expectEqual(@as(u32, 3), d.line);
}

test "modo vale como condição" {
    var t = try loadWith(std.testing.allocator, "layout { messages }", .{ .mode = .light }, null);
    defer t.deinit();
    try std.testing.expect(t.option("modo-claro").?);
    try std.testing.expect(!t.option("modo-escuro").?);
    try std.testing.expectEqual(@as(usize, 0), t.options.len);
}

test "movimento do tema: estilo, velocidade, faixa e opção" {
    // Sem dizer nada: a mola, na velocidade normal.
    var plain = try load(std.testing.allocator, "layout { messages }", null, null);
    defer plain.deinit();
    try std.testing.expectEqual(MotionStyle.spring, plain.motion_style);
    try std.testing.expectEqual(@as(f32, 1), plain.motion_speed);

    var t = try load(std.testing.allocator, "metrics radius=4 motion-style=ease motion-speed=1.5\nlayout { messages }", null, null);
    defer t.deinit();
    try std.testing.expectEqual(MotionStyle.ease, t.motion_style);
    try std.testing.expectEqual(@as(f32, 1.5), t.motion_speed);
    try std.testing.expectEqual(@as(f32, 4), t.radius);

    // Fora da faixa: limitado. Valor que não existe: fica o padrão, e o esquema avisa.
    var r: schema.Report = .{ .gpa = std.testing.allocator };
    defer r.deinit();
    var odd = try loadWith(std.testing.allocator, "metrics motion-style=quica motion-speed=9\nlayout { messages }", .{ .report = &r }, null);
    defer odd.deinit();
    try std.testing.expectEqual(MotionStyle.spring, odd.motion_style);
    try std.testing.expectEqual(@as(f32, 2), odd.motion_speed);
    try std.testing.expect(odd.warnings.len >= 1);

    // Um tema desliga o movimento com uma opção dele (`when=`).
    var calm = try load(std.testing.allocator,
        \\options { option "calmo" label="Calmo" default=#true }
        \\metrics motion-style=none when=calmo
        \\layout { messages }
    , null, null);
    defer calm.deinit();
    try std.testing.expectEqual(MotionStyle.none, calm.motion_style);
}
