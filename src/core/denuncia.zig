//! Denunciar uma mensagem ao Discord pelo fluxo de menus dele (os "in-app reports"):
//! GET /reporting/menu/message devolve uma árvore de telas (`nodes`), cada uma com um
//! título, textos, caixas de marcar, escolhas que levam a outra tela e um botão (seguir,
//! enviar, pronto, cancelar). Quem denuncia anda pela árvore e, na tela de enviar, o
//! POST /reporting/message leva o caminho percorrido (`breadcrumbs`, os IDs das telas),
//! o que foi marcado (`elements`) e a mensagem. Depois, a tela de sucesso (ou a de falha)
//! do próprio menu.
//!
//! Aqui: ler o menu, andar por ele e montar o corpo do envio, sem rede (para testar). A
//! janela é ui/denuncia.zig; os pedidos, net/discord.zig.
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;
const Value = std.json.Value;

/// O que a interface pede à rede (`body` alocado com o c_allocator; quem executa libera).
pub const Cmd = union(enum) {
    /// Busca o menu de denúncia de mensagens.
    menu: u32,
    /// Manda a denúncia pronta.
    enviar: struct { req: u32, body: []const u8 },
};

pub const Status = enum { ok, failed };

/// A resposta (corpos com o c_allocator; quem recebe libera com `freeEvent`).
pub const Event = union(enum) {
    menu: struct { req: u32, status: Status, body: []const u8 = "" },
    /// `motivo`: o porquê do Discord quando recusa (vazio = sem conexão ou sem detalhe).
    enviado: struct { req: u32, status: Status, http: u16 = 0, motivo: []const u8 = "" },
};

pub fn freeCmd(gpa: std.mem.Allocator, cmd: Cmd) void {
    switch (cmd) {
        .enviar => |e| gpa.free(e.body),
        .menu => {},
    }
}

pub fn freeEvent(gpa: std.mem.Allocator, e: Event) void {
    switch (e) {
        .menu => |m| if (m.body.len > 0) gpa.free(m.body),
        .enviado => |x| if (x.motivo.len > 0) gpa.free(x.motivo),
    }
}

/// O comando que não vai sair: a janela que espera fica sabendo.
pub fn dropped(cmd: Cmd) Event {
    return switch (cmd) {
        .menu => |r| .{ .menu = .{ .req = r, .status = .failed } },
        .enviar => |e| .{ .enviado = .{ .req = e.req, .status = .failed } },
    };
}

// --- O menu --------------------------------------------------------------------------------

pub const Opcao = struct { value: []const u8, label: []const u8, desc: []const u8 = "" };

pub const Kind = enum {
    checkbox,
    dropdown,
    free_text,
    text,
    external_link,
    breadcrumbs,
    message_preview,
    success,
    fail,
    /// O resto (bloquear, silenciar, prévias de outras coisas, ofertas): a janela não
    /// mostra, porque não faria nada.
    outro,
};

pub const Elemento = struct {
    name: []const u8,
    kind: Kind,
    submit: bool = false,
    /// checkbox e dropdown.
    opcoes: []const Opcao = &.{},
    /// dropdown e free_text: o título; text: o cabeçalho; external_link: o texto do link.
    title: []const u8 = "",
    /// text: o corpo; external_link: a descrição; free_text: o subtítulo.
    body: []const u8 = "",
    /// external_link.
    url: []const u8 = "",
    /// free_text.
    placeholder: []const u8 = "",
    limite: u32 = 0,
    linhas: u8 = 0,
};

pub const Botao = enum { next, submit, done, cancel };

pub const Filho = struct { name: []const u8, target: u32 };

pub const Tela = struct {
    id: u32,
    key: []const u8 = "",
    header: []const u8 = "",
    subheader: []const u8 = "",
    info: []const u8 = "",
    report_type: []const u8 = "",
    filhos: []const Filho = &.{},
    elementos: []const Elemento = &.{},
    botao: ?Botao = null,
    botao_alvo: u32 = 0,
    exige_marcar: bool = false,
    envia_sozinha: bool = false,
};

pub const Menu = struct {
    name: []const u8,
    version: []const u8,
    variant: []const u8,
    language: []const u8,
    root: u32,
    success: u32,
    fail: u32,
    telas: []const Tela,

    pub fn tela(m: *const Menu, id: u32) ?*const Tela {
        for (m.telas) |*t| if (t.id == id) return t;
        return null;
    }
};

pub const ParseError = error{ Malformed, OutOfMemory };

fn get(v: Value, key: []const u8) ?Value {
    if (v != .object) return null;
    return v.object.get(key);
}

fn str(v: ?Value) []const u8 {
    const x = v orelse return "";
    return switch (x) {
        .string => |s| s,
        else => "",
    };
}

fn int(v: ?Value) ?i64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| i,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

fn boolOf(v: ?Value) bool {
    const x = v orelse return false;
    return x == .bool and x.bool;
}

fn nodeId(v: ?Value) ?u32 {
    const i = int(v) orelse return null;
    if (i < 0 or i > std.math.maxInt(u32)) return null;
    return @intCast(i);
}

fn kindOf(s: []const u8) Kind {
    return std.meta.stringToEnum(Kind, s) orelse .outro;
}

fn elemento(a: std.mem.Allocator, v: Value) ParseError!Elemento {
    var e: Elemento = .{ .name = str(get(v, "name")), .kind = kindOf(str(get(v, "type"))), .submit = boolOf(get(v, "should_submit_data")) };
    const data = get(v, "data");
    switch (e.kind) {
        // [[nome, rótulo, descrição?], …]
        .checkbox => if (data) |dv| if (dv == .array) {
            var list: std.ArrayList(Opcao) = .empty;
            for (dv.array.items) |item| {
                if (item != .array or item.array.items.len < 2) continue;
                const it = item.array.items;
                try list.append(a, .{ .value = str(it[0]), .label = str(it[1]), .desc = if (it.len > 2) str(it[2]) else "" });
            }
            e.opcoes = try list.toOwnedSlice(a);
        },
        .dropdown => if (data) |dv| {
            e.title = str(get(dv, "title"));
            var list: std.ArrayList(Opcao) = .empty;
            if (get(dv, "options")) |ov| if (ov == .array) for (ov.array.items) |o| {
                try list.append(a, .{ .value = str(get(o, "value")), .label = str(get(o, "label")) });
            };
            e.opcoes = try list.toOwnedSlice(a);
        },
        .free_text => if (data) |dv| {
            e.title = str(get(dv, "title"));
            e.body = str(get(dv, "subtitle"));
            e.placeholder = str(get(dv, "placeholder"));
            e.limite = @intCast(std.math.clamp(int(get(dv, "character_limit")) orelse 500, 1, 4000));
            e.linhas = @intCast(std.math.clamp(int(get(dv, "rows")) orelse 3, 1, 12));
        },
        .text => if (data) |dv| {
            e.title = str(get(dv, "header"));
            e.body = str(get(dv, "body"));
        },
        .external_link => if (data) |dv| {
            e.url = str(get(dv, "url"));
            e.title = str(get(dv, "link_text"));
            e.body = str(get(dv, "link_description"));
            // Só https: o resto não abre.
            if (!std.mem.startsWith(u8, e.url, "https://")) e.kind = .outro;
        },
        else => {},
    }
    return e;
}

/// Lê o menu (as fatias apontam para o JSON e para `a`: use um arena).
pub fn parse(a: std.mem.Allocator, body: []const u8) ParseError!Menu {
    const root = std.json.parseFromSliceLeaky(Value, a, body, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Malformed,
    };
    if (root != .object) return error.Malformed;
    const nodes = get(root, "nodes") orelse return error.Malformed;
    if (nodes != .object) return error.Malformed;
    var telas: std.ArrayList(Tela) = .empty;
    var it = nodes.object.iterator();
    while (it.next()) |kv| {
        const v = kv.value_ptr.*;
        if (v != .object) continue;
        const id = nodeId(get(v, "id")) orelse (std.fmt.parseInt(u32, kv.key_ptr.*, 10) catch continue);
        var t: Tela = .{
            .id = id,
            .key = str(get(v, "key")),
            .header = str(get(v, "header")),
            .subheader = str(get(v, "subheader")),
            .info = str(get(v, "info")),
            .report_type = str(get(v, "report_type")),
            .exige_marcar = boolOf(get(v, "is_multi_select_required")),
            .envia_sozinha = boolOf(get(v, "is_auto_submit")),
        };
        // Filhos: [[nome, id do destino], …].
        var filhos: std.ArrayList(Filho) = .empty;
        if (get(v, "children")) |cv| if (cv == .array) for (cv.array.items) |ch| {
            if (ch != .array or ch.array.items.len < 2) continue;
            const target = nodeId(ch.array.items[1]) orelse continue;
            try filhos.append(a, .{ .name = str(ch.array.items[0]), .target = target });
        };
        t.filhos = try filhos.toOwnedSlice(a);
        var els: std.ArrayList(Elemento) = .empty;
        if (get(v, "elements")) |ev| if (ev == .array) for (ev.array.items) |e| {
            if (e != .object) continue;
            try els.append(a, try elemento(a, e));
        };
        t.elementos = try els.toOwnedSlice(a);
        if (get(v, "button")) |bv| if (bv == .object) {
            t.botao = std.meta.stringToEnum(Botao, str(get(bv, "type")));
            t.botao_alvo = nodeId(get(bv, "target")) orelse 0;
        };
        try telas.append(a, t);
    }
    const menu: Menu = .{
        .name = str(get(root, "name")),
        .version = str(get(root, "version")),
        .variant = str(get(root, "variant")),
        .language = if (str(get(root, "language")).len > 0) str(get(root, "language")) else "en",
        .root = nodeId(get(root, "root_node_id")) orelse return error.Malformed,
        .success = nodeId(get(root, "success_node_id")) orelse 0,
        .fail = nodeId(get(root, "fail_node_id")) orelse 0,
        .telas = try telas.toOwnedSlice(a),
    };
    if (menu.tela(menu.root) == null) return error.Malformed;
    return menu;
}

// --- O caminho ------------------------------------------------------------------------------

pub const max_passos = 16;
pub const max_marcas = 24;

/// Por onde a pessoa passou e o que marcou. Os valores das marcas apontam para o menu
/// (o texto livre fica num buffer próprio).
pub const Fluxo = struct {
    passos: [max_passos]u32 = undefined,
    n_passos: usize = 0,
    marcas: [max_marcas]struct { el: []const u8, value: []const u8 } = undefined,
    n_marcas: usize = 0,
    texto_el: []const u8 = "",
    texto: [4000]u8 = undefined,
    texto_len: usize = 0,

    pub fn inicio(menu: *const Menu) Fluxo {
        var f: Fluxo = .{};
        f.passos[0] = menu.root;
        f.n_passos = 1;
        return f;
    }

    pub fn atual(f: *const Fluxo) u32 {
        return f.passos[f.n_passos - 1];
    }

    /// Vai para a tela `id` (false: não existe ou o caminho ficou longo demais).
    pub fn ir(f: *Fluxo, menu: *const Menu, id: u32) bool {
        if (menu.tela(id) == null or f.n_passos == max_passos) return false;
        f.passos[f.n_passos] = id;
        f.n_passos += 1;
        return true;
    }

    /// Volta uma tela, esquecendo o que foi marcado na que sai.
    pub fn voltar(f: *Fluxo, menu: *const Menu) bool {
        if (f.n_passos <= 1) return false;
        const sai = menu.tela(f.atual());
        f.n_passos -= 1;
        if (sai) |t| for (t.elementos) |*e| f.limpar(e.name);
        return true;
    }

    fn limpar(f: *Fluxo, el: []const u8) void {
        var i: usize = 0;
        while (i < f.n_marcas) {
            if (std.mem.eql(u8, f.marcas[i].el, el)) {
                f.marcas[i] = f.marcas[f.n_marcas - 1];
                f.n_marcas -= 1;
            } else i += 1;
        }
        if (std.mem.eql(u8, f.texto_el, el)) f.texto_len = 0;
    }

    pub fn marcado(f: *const Fluxo, el: []const u8, value: []const u8) bool {
        for (f.marcas[0..f.n_marcas]) |m| if (std.mem.eql(u8, m.el, el) and std.mem.eql(u8, m.value, value)) return true;
        return false;
    }

    /// Caixa de marcar: liga ou desliga.
    pub fn alternar(f: *Fluxo, el: []const u8, value: []const u8) void {
        for (f.marcas[0..f.n_marcas], 0..) |m, i| if (std.mem.eql(u8, m.el, el) and std.mem.eql(u8, m.value, value)) {
            f.marcas[i] = f.marcas[f.n_marcas - 1];
            f.n_marcas -= 1;
            return;
        };
        if (f.n_marcas == max_marcas) return;
        f.marcas[f.n_marcas] = .{ .el = el, .value = value };
        f.n_marcas += 1;
    }

    /// Lista de escolha: uma só.
    pub fn escolher(f: *Fluxo, el: []const u8, value: []const u8) void {
        f.limpar(el);
        f.alternar(el, value);
    }

    pub fn setTexto(f: *Fluxo, el: []const u8, s: []const u8, limite: u32) void {
        f.texto_el = el;
        var n = @min(s.len, f.texto.len, limite);
        while (n > 0 and n < s.len and (s[n] & 0xC0) == 0x80) n -= 1;
        @memcpy(f.texto[0..n], s[0..n]);
        f.texto_len = n;
    }

    pub fn textoS(f: *const Fluxo) []const u8 {
        return f.texto[0..f.texto_len];
    }

    /// Dá para seguir nesta tela: se ela pede pelo menos uma caixa marcada, tem uma.
    pub fn podeSeguir(f: *const Fluxo, t: *const Tela) bool {
        if (!t.exige_marcar) return true;
        for (t.elementos) |*e| {
            if (e.kind != .checkbox) continue;
            for (f.marcas[0..f.n_marcas]) |m| if (std.mem.eql(u8, m.el, e.name)) return true;
        }
        return false;
    }
};

/// O que vai na denúncia além do caminho: a mensagem e onde ela está.
pub const Alvo = struct { channel: Id, message: Id, guild: Id = 0 };

fn writeStr(w: *std.Io.Writer, s: []const u8) !void {
    try std.json.Stringify.value(s, .{}, w);
}

/// O corpo do POST /reporting/{name}: a versão e a variante do menu, o idioma, o caminho
/// (todas as telas, da primeira até a de agora), o que foi marcado nos elementos que o
/// menu manda enviar, e a mensagem.
pub fn corpo(gpa: std.mem.Allocator, menu: *const Menu, f: *const Fluxo, alvo: Alvo) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("{\"version\":");
    try writeStr(w, menu.version);
    try w.writeAll(",\"variant\":");
    try writeStr(w, menu.variant);
    try w.writeAll(",\"language\":");
    try writeStr(w, menu.language);
    try w.writeAll(",\"breadcrumbs\":[");
    for (f.passos[0..f.n_passos], 0..) |p, i| try w.print("{s}{d}", .{ if (i > 0) "," else "", p });
    try w.writeAll("],\"elements\":{");
    // Os elementos das telas do caminho que o menu manda enviar, cada um uma vez.
    var first = true;
    var seen: [max_passos * 8][]const u8 = undefined;
    var n_seen: usize = 0;
    for (f.passos[0..f.n_passos]) |p| {
        const t = menu.tela(p) orelse continue;
        for (t.elementos) |*e| {
            if (!e.submit or e.name.len == 0) continue;
            var dup = false;
            for (seen[0..n_seen]) |s| {
                if (std.mem.eql(u8, s, e.name)) dup = true;
            }
            if (dup or n_seen == seen.len) continue;
            seen[n_seen] = e.name;
            n_seen += 1;
            var values: [max_marcas][]const u8 = undefined;
            var nv: usize = 0;
            if (e.kind == .free_text) {
                if (std.mem.eql(u8, f.texto_el, e.name) and f.texto_len > 0) {
                    values[0] = f.textoS();
                    nv = 1;
                }
            } else for (f.marcas[0..f.n_marcas]) |m| if (std.mem.eql(u8, m.el, e.name)) {
                values[nv] = m.value;
                nv += 1;
            };
            if (nv == 0) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try writeStr(w, e.name);
            try w.writeAll(":[");
            for (values[0..nv], 0..) |v, i| {
                if (i > 0) try w.writeByte(',');
                try writeStr(w, v);
            }
            try w.writeByte(']');
        }
    }
    try w.print("}},\"channel_id\":\"{d}\",\"message_id\":\"{d}\"", .{ alvo.channel, alvo.message });
    if (alvo.guild != 0) try w.print(",\"guild_id\":\"{d}\"", .{alvo.guild});
    try w.writeAll(",\"name\":");
    try writeStr(w, if (menu.name.len > 0) menu.name else "message");
    try w.writeByte('}');
    return out.toOwnedSlice();
}

// --- Testes --------------------------------------------------------------------------------

const tt = std.testing;

const exemplo =
    \\{"name":"message","variant":"4","version":"1.0","postback_url":"/api/reporting/message","language":"pt-BR",
    \\ "root_node_id":3,"success_node_id":50,"fail_node_id":51,
    \\ "nodes":{
    \\  "3":{"id":3,"key":"MESSAGE","header":"O que está acontecendo?","subheader":null,"info":null,"button":null,
    \\       "elements":[{"name":"message_preview","type":"message_preview","data":null,"should_submit_data":false}],
    \\       "report_type":null,"children":[["Spam",10],["Assédio",11],["Quebrado",999]],"is_multi_select_required":false,"is_auto_submit":false},
    \\  "10":{"id":10,"key":"SPAM","header":"Spam","button":{"type":"submit","target":null},
    \\       "elements":[{"name":"breadcrumbs","type":"breadcrumbs","data":null,"should_submit_data":false}],
    \\       "report_type":"spam","children":[],"is_multi_select_required":false,"is_auto_submit":false},
    \\  "11":{"id":11,"key":"HARASS","header":"Que tipo?","button":{"type":"next","target":12},
    \\       "elements":[{"name":"harass_kind","type":"checkbox","data":[["insult","Insultos",null],["threat","Ameaça","de verdade"]],"should_submit_data":true},
    \\                   {"name":"block_users","type":"block_users","data":null,"should_submit_data":false}],
    \\       "children":[],"is_multi_select_required":true,"is_auto_submit":false},
    \\  "12":{"id":12,"key":"DETAILS","header":"Conte mais","button":{"type":"submit","target":null},
    \\       "elements":[{"name":"details","type":"free_text","data":{"title":"Detalhes","rows":4,"character_limit":10,"placeholder":"…"},"should_submit_data":true},
    \\                   {"name":"site","type":"external_link","data":{"url":"https://discord.com/safety","link_text":"Central","is_localized":true},"should_submit_data":false},
    \\                   {"name":"bad","type":"external_link","data":{"url":"javascript:alert(1)","link_text":"x"},"should_submit_data":false}],
    \\       "children":[],"is_multi_select_required":false,"is_auto_submit":false},
    \\  "50":{"id":50,"key":"SUCCESS","header":"Obrigado","button":{"type":"done","target":null},"elements":[{"name":"success","type":"success","data":null,"should_submit_data":false}],"children":[]},
    \\  "51":{"id":51,"key":"FAIL","header":"Deu errado","button":{"type":"done","target":null},"elements":[],"children":[]}
    \\ }}
;

test "denúncia: lê o menu, as telas, os filhos e os elementos" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(), exemplo);
    try tt.expectEqualStrings("message", m.name);
    try tt.expectEqual(@as(u32, 3), m.root);
    try tt.expectEqual(@as(u32, 50), m.success);
    const raiz = m.tela(3).?;
    try tt.expectEqual(@as(usize, 3), raiz.filhos.len);
    try tt.expectEqualStrings("Assédio", raiz.filhos[1].name);
    try tt.expectEqual(@as(u32, 11), raiz.filhos[1].target);
    try tt.expectEqual(Kind.message_preview, raiz.elementos[0].kind);
    try tt.expectEqual(@as(?Botao, null), raiz.botao);
    const h = m.tela(11).?;
    try tt.expectEqual(Botao.next, h.botao.?);
    try tt.expectEqual(@as(u32, 12), h.botao_alvo);
    try tt.expect(h.exige_marcar);
    try tt.expectEqual(@as(usize, 2), h.elementos[0].opcoes.len);
    try tt.expectEqualStrings("de verdade", h.elementos[0].opcoes[1].desc);
    try tt.expectEqual(Kind.outro, h.elementos[1].kind);
    const det = m.tela(12).?;
    try tt.expectEqual(@as(u32, 10), det.elementos[0].limite);
    try tt.expectEqual(Kind.external_link, det.elementos[1].kind);
    // Link que não é https não vira botão.
    try tt.expectEqual(Kind.outro, det.elementos[2].kind);
    // Sem nós, sem raiz, ou a raiz que não existe: não dá para usar.
    try tt.expectError(error.Malformed, parse(arena.allocator(), "{}"));
    try tt.expectError(error.Malformed, parse(arena.allocator(), "{\"nodes\":{},\"root_node_id\":1}"));
    try tt.expectError(error.Malformed, parse(arena.allocator(), "[1,2]"));
    try tt.expectError(error.Malformed, parse(arena.allocator(), "{\"nodes\":"));
}

test "denúncia: o caminho, o voltar e o que se marca" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(), exemplo);
    var f = Fluxo.inicio(&m);
    try tt.expectEqual(@as(u32, 3), f.atual());
    // Um filho que aponta para uma tela que não existe não leva a lugar nenhum.
    try tt.expect(!f.ir(&m, 999));
    try tt.expect(f.ir(&m, 11));
    const h = m.tela(11).?;
    try tt.expect(!f.podeSeguir(h));
    f.alternar("harass_kind", "threat");
    try tt.expect(f.podeSeguir(h));
    f.alternar("harass_kind", "threat");
    try tt.expect(!f.podeSeguir(h));
    f.alternar("harass_kind", "insult");
    try tt.expect(f.marcado("harass_kind", "insult"));
    // Voltar esquece o que foi marcado na tela que saiu.
    try tt.expect(f.voltar(&m));
    try tt.expect(!f.marcado("harass_kind", "insult"));
    try tt.expect(!f.voltar(&m));
    // Texto livre respeita o limite, sem partir um caractere.
    f.setTexto("details", "ééééééé", 9);
    try tt.expectEqualStrings("éééé", f.textoS());
    f.escolher("lista", "a");
    f.escolher("lista", "b");
    try tt.expect(f.marcado("lista", "b") and !f.marcado("lista", "a"));
}

test "denúncia: o corpo do envio leva o caminho, as marcas e a mensagem" {
    const gpa = tt.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const m = try parse(arena.allocator(), exemplo);
    var f = Fluxo.inicio(&m);
    _ = f.ir(&m, 11);
    f.alternar("harass_kind", "insult");
    f.alternar("harass_kind", "threat");
    _ = f.ir(&m, 12);
    f.setTexto("details", "ele \"disse\"", 50);
    const body = try corpo(gpa, &m, &f, .{ .channel = 20, .message = 30, .guild = 40 });
    defer gpa.free(body);
    const v = try std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{});
    try tt.expectEqualStrings("1.0", v.object.get("version").?.string);
    try tt.expectEqualStrings("4", v.object.get("variant").?.string);
    try tt.expectEqualStrings("pt-BR", v.object.get("language").?.string);
    try tt.expectEqualStrings("message", v.object.get("name").?.string);
    const bc = v.object.get("breadcrumbs").?.array.items;
    try tt.expectEqual(@as(usize, 3), bc.len);
    try tt.expectEqual(@as(i64, 3), bc[0].integer);
    try tt.expectEqual(@as(i64, 12), bc[2].integer);
    const els = v.object.get("elements").?.object;
    try tt.expectEqual(@as(usize, 2), els.count());
    try tt.expectEqual(@as(usize, 2), els.get("harass_kind").?.array.items.len);
    try tt.expectEqualStrings("ele \"disse\"", els.get("details").?.array.items[0].string);
    try tt.expectEqualStrings("30", v.object.get("message_id").?.string);
    try tt.expectEqualStrings("20", v.object.get("channel_id").?.string);
    try tt.expectEqualStrings("40", v.object.get("guild_id").?.string);
    // Numa DM, sem servidor; sem nada marcado, elementos vazios.
    var g = Fluxo.inicio(&m);
    _ = g.ir(&m, 10);
    const dm = try corpo(gpa, &m, &g, .{ .channel = 1, .message = 2 });
    defer gpa.free(dm);
    try tt.expect(std.mem.indexOf(u8, dm, "guild_id") == null);
    try tt.expect(std.mem.indexOf(u8, dm, "\"elements\":{}") != null);
    try tt.expect(std.mem.indexOf(u8, dm, "\"breadcrumbs\":[3,10]") != null);
}
