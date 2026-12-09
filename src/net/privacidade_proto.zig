//! A privacidade que mora nas configurações da conta (o protobuf `PreloadedUserSettings`,
//! tipo 1, discord-protos), lida e escrita sem mexer no resto:
//!
//!   PreloadedUserSettings { ... VoiceAndVideoSettings voice_and_video = 5;
//!                           TextAndImagesSettings text_and_images = 6; ...
//!                           PrivacySettings privacy = 8; ... StatusSettings status = 11; }
//!   TextAndImagesSettings { ... DmSpamFilterV2 dm_spam_filter_v2 = 27;
//!                           ExplicitContentSettings explicit_content_settings = 29; }
//!   ExplicitContentSettings { explicit_content_guilds = 1; explicit_content_friend_dm = 2;
//!                             explicit_content_non_friend_dm = 3; }   (ExplicitContentRedaction)
//!   PrivacySettings { repeated fixed64 restricted_guild_ids = 3; bool default_guilds_restricted = 4;
//!                     UInt32Value friend_source_flags = 11;
//!                     BoolValue default_message_request_restricted = 17;
//!                     BoolValue default_guilds_restricted_v2 = 27; }
//!   StatusSettings  { ... BoolValue show_current_game = 3; }
//!   VoiceAndVideoSettings { ... BoolValue disable_stream_previews = 10; }
//!
//! Editar troca só o campo de dentro que mudou: o resto do campo de cima (inclusive o
//! que o app não conhece) sai byte a byte como entrou, e o PATCH leva só aquele campo de
//! cima (o Discord troca o campo de cima inteiro que vier e deixa os outros). Qualquer
//! parte que não dê para ler até o fim dá erro antes de montar a saída: melhor não
//! gravar do que estragar as configurações. Sem dependências além da lógica da conta
//! (testado no `zig build test`).
const std = @import("std");
const seguranca = @import("../core/seguranca.zig");
const status_proto = @import("status_proto.zig");
const Id = @import("../core/types.zig").Id;

pub const Error = error{ Truncated, Malformed, InvalidBase64, OutOfMemory };

pub const campo_voz_video = 5;
pub const campo_texto = 6;
pub const campo_privacidade = 8;
pub const campo_status = 11;

const sub_spam = 27;
const sub_explicito = 29;
const sub_restritos = 3;
const sub_dms_padrao = 4;
const sub_dms_padrao_v2 = 27;
const sub_amizade = 11;
const sub_pedidos = 17;
const sub_atividade = 3;
const sub_sem_previas = 10;

const Reader = struct {
    buf: []const u8,
    pos: usize = 0,

    fn done(r: *const Reader) bool {
        return r.pos >= r.buf.len;
    }

    fn varint(r: *Reader) Error!u64 {
        var v: u64 = 0;
        var i: u7 = 0;
        while (i < 10) : (i += 1) {
            if (r.pos >= r.buf.len) return error.Truncated;
            const ch = r.buf[r.pos];
            r.pos += 1;
            if (i == 9 and ch > 1) return error.Malformed;
            v |= @as(u64, ch & 0x7f) << @intCast(7 * i);
            if (ch & 0x80 == 0) return v;
        }
        return error.Malformed;
    }

    fn take(r: *Reader, n: usize) Error![]const u8 {
        if (n > r.buf.len - r.pos) return error.Truncated;
        const s = r.buf[r.pos..][0..n];
        r.pos += n;
        return s;
    }
};

/// Um campo inteiro: onde começa (na chave), onde acaba e o conteúdo.
const Campo = struct { field: u64, wire: u3, start: usize, end: usize, data: []const u8 = "", int: u64 = 0 };

fn proximo(r: *Reader) Error!Campo {
    const start = r.pos;
    const k = try r.varint();
    const field = k >> 3;
    if (field == 0) return error.Malformed;
    var c: Campo = .{ .field = field, .wire = @truncate(k), .start = start, .end = 0 };
    switch (c.wire) {
        0 => c.int = try r.varint(),
        1 => c.data = try r.take(8),
        2 => {
            const n = try r.varint();
            if (n > r.buf.len - r.pos) return error.Truncated;
            c.data = try r.take(@intCast(n));
        },
        5 => c.data = try r.take(4),
        else => return error.Malformed,
    }
    c.end = r.pos;
    return c;
}

/// Lê a mensagem inteira (confere que dá para ler até o fim).
fn conferir(msg: []const u8) Error!void {
    var r: Reader = .{ .buf = msg };
    while (!r.done()) _ = try proximo(&r);
}

/// O conteúdo de um campo de cima (repetido, o protobuf junta: os conteúdos colados).
fn topo(ar: std.mem.Allocator, bytes: []const u8, field: u64) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var r: Reader = .{ .buf = bytes };
    while (!r.done()) {
        const c = try proximo(&r);
        if (c.field != field) continue;
        if (c.wire != 2) return error.Malformed;
        try out.appendSlice(ar, c.data);
    }
    return out.toOwnedSlice(ar);
}

/// O último valor varint de `sub` (null = não veio).
fn ultimoInt(msg: []const u8, sub: u64) Error!?u64 {
    var out: ?u64 = null;
    var r: Reader = .{ .buf = msg };
    while (!r.done()) {
        const c = try proximo(&r);
        if (c.field != sub) continue;
        if (c.wire != 0) return error.Malformed;
        out = c.int;
    }
    return out;
}

/// O conteúdo de uma mensagem de dentro (repetida, junta; null = não veio).
fn mensagem(ar: std.mem.Allocator, msg: []const u8, sub: u64) Error!?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var achou = false;
    var r: Reader = .{ .buf = msg };
    while (!r.done()) {
        const c = try proximo(&r);
        if (c.field != sub) continue;
        if (c.wire != 2) return error.Malformed;
        achou = true;
        try out.appendSlice(ar, c.data);
    }
    if (!achou) return null;
    return try out.toOwnedSlice(ar);
}

/// BoolValue/UInt32Value { 1: v } (sem o campo 1: o valor padrão, 0).
fn embrulhado(ar: std.mem.Allocator, msg: []const u8, sub: u64) Error!?u64 {
    const m = try mensagem(ar, msg, sub) orelse return null;
    return (try ultimoInt(m, 1)) orelse 0;
}

/// Os servidores de `restricted_guild_ids` (empacotados ou não).
fn idsDe(ar: std.mem.Allocator, msg: []const u8, sub: u64) Error![]u64 {
    var out: std.ArrayList(u64) = .empty;
    var r: Reader = .{ .buf = msg };
    while (!r.done()) {
        const c = try proximo(&r);
        if (c.field != sub) continue;
        switch (c.wire) {
            1 => try out.append(ar, std.mem.readInt(u64, c.data[0..8], .little)),
            2 => {
                if (c.data.len % 8 != 0) return error.Malformed;
                var i: usize = 0;
                while (i < c.data.len) : (i += 8) try out.append(ar, std.mem.readInt(u64, c.data[i..][0..8], .little));
            },
            else => return error.Malformed,
        }
    }
    return out.toOwnedSlice(ar);
}

fn enumDe(comptime E: type, v: ?u64) E {
    const x = v orelse return @enumFromInt(0);
    return if (x <= 3) @enumFromInt(@as(u8, @intCast(x))) else @enumFromInt(0);
}

/// A privacidade das configurações inteiras (`bytes`, já decodificadas). `restritos` vem
/// alocado com `gpa`.
pub fn ler(gpa: std.mem.Allocator, bytes: []const u8) Error!seguranca.Privacidade {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const ar = arena.allocator();
    try conferir(bytes);
    var p: seguranca.Privacidade = .{ .lida = true };

    const texto = try topo(ar, bytes, campo_texto);
    try conferir(texto);
    p.spam = enumDe(seguranca.Spam, try ultimoInt(texto, sub_spam));
    if (try mensagem(ar, texto, sub_explicito)) |ex| {
        p.explicito_servidores = enumDe(seguranca.Explicito, try ultimoInt(ex, 1));
        p.explicito_amigos = enumDe(seguranca.Explicito, try ultimoInt(ex, 2));
        p.explicito_outros = enumDe(seguranca.Explicito, try ultimoInt(ex, 3));
    }

    const priv = try topo(ar, bytes, campo_privacidade);
    try conferir(priv);
    // O v2 (BoolValue) vale quando veio; senão, o bool antigo.
    const restrito = if (try embrulhado(ar, priv, sub_dms_padrao_v2)) |v| v != 0 else ((try ultimoInt(priv, sub_dms_padrao)) orelse 0) != 0;
    p.dms_servidores = !restrito;
    if (try embrulhado(ar, priv, sub_amizade)) |f| p.amizade = @truncate(f);
    if (try embrulhado(ar, priv, sub_pedidos)) |v| p.pedidos = v == 0;
    const ids = try idsDe(ar, priv, sub_restritos);
    p.restritos = try gpa.dupe(Id, ids);
    errdefer gpa.free(p.restritos);

    const st = try topo(ar, bytes, campo_status);
    try conferir(st);
    if (try embrulhado(ar, st, sub_atividade)) |v| p.atividade = v != 0;

    const vv = try topo(ar, bytes, campo_voz_video);
    try conferir(vv);
    if (try embrulhado(ar, vv, sub_sem_previas)) |v| p.previas_tela = v == 0;
    return p;
}

/// A conta pediu para não mandar a miniatura das transmissões? (Configurações inteiras
/// que não dá para ler contam como não: o padrão do Discord é mandar.)
pub fn previasDesligadas(bytes: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    conferir(bytes) catch return false;
    const vv = topo(ar, bytes, campo_voz_video) catch return false;
    conferir(vv) catch return false;
    const v = (embrulhado(ar, vv, sub_sem_previas) catch return false) orelse return false;
    return v != 0;
}

const Writer = struct {
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator,

    fn varint(w: Writer, v: u64) Error!void {
        var x = v;
        while (x >= 0x80) : (x >>= 7) try w.out.append(w.gpa, @as(u8, @truncate(x)) | 0x80);
        try w.out.append(w.gpa, @truncate(x));
    }
    fn key(w: Writer, field: u64, wire: u3) Error!void {
        try w.varint(field << 3 | wire);
    }
    fn bytes(w: Writer, field: u64, data: []const u8) Error!void {
        try w.key(field, 2);
        try w.varint(data.len);
        try w.out.appendSlice(w.gpa, data);
    }
    fn int(w: Writer, field: u64, v: u64) Error!void {
        try w.key(field, 0);
        try w.varint(v);
    }
};

/// Um campo de dentro novo: só o varint (0 = some, como o proto3 grava).
fn novoInt(ar: std.mem.Allocator, sub: u64, v: u64) Error!?[]const u8 {
    if (v == 0) return null;
    var out: std.ArrayList(u8) = .empty;
    try (Writer{ .out = &out, .gpa = ar }).int(sub, v);
    return try out.toOwnedSlice(ar);
}

/// BoolValue/UInt32Value com o valor (o falso/zero vai como a mensagem vazia: presente).
fn novoEmbrulhado(ar: std.mem.Allocator, sub: u64, v: u64) Error![]const u8 {
    var inner: std.ArrayList(u8) = .empty;
    if (v != 0) try (Writer{ .out = &inner, .gpa = ar }).int(1, v);
    var out: std.ArrayList(u8) = .empty;
    try (Writer{ .out = &out, .gpa = ar }).bytes(sub, inner.items);
    return try out.toOwnedSlice(ar);
}

/// `msg` sem nenhum `sub`, com `novo` (chave e valor já codificados) no lugar do primeiro
/// (ou no fim). null tira. O resto sai byte a byte como entrou.
fn trocar(ar: std.mem.Allocator, msg: []const u8, sub: u64, novo: ?[]const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var posto = false;
    var r: Reader = .{ .buf = msg };
    while (!r.done()) {
        const c = try proximo(&r);
        if (c.field != sub) {
            try out.appendSlice(ar, msg[c.start..c.end]);
            continue;
        }
        if (!posto) if (novo) |n| try out.appendSlice(ar, n);
        posto = true;
    }
    if (!posto) if (novo) |n| try out.appendSlice(ar, n);
    return out.toOwnedSlice(ar);
}

/// O campo de cima que muda e o conteúdo novo dele.
pub const Editado = struct { campo: u64, conteudo: []const u8 };

/// Aplica `m` nas configurações inteiras (`bytes`). O conteúdo vem da arena `ar`.
pub fn editar(ar: std.mem.Allocator, bytes: []const u8, m: seguranca.Mudanca) Error!Editado {
    try conferir(bytes);
    switch (m) {
        .spam, .explicito_amigos, .explicito_outros, .explicito_servidores => {
            const texto = try topo(ar, bytes, campo_texto);
            try conferir(texto);
            const novo = switch (m) {
                .spam => |s| try trocar(ar, texto, sub_spam, try novoInt(ar, sub_spam, @intFromEnum(s))),
                else => blk: {
                    const ex = (try mensagem(ar, texto, sub_explicito)) orelse "";
                    try conferir(ex);
                    const qual: u64, const val: u8 = switch (m) {
                        .explicito_servidores => |e| .{ 1, @intFromEnum(e) },
                        .explicito_amigos => |e| .{ 2, @intFromEnum(e) },
                        .explicito_outros => |e| .{ 3, @intFromEnum(e) },
                        else => unreachable,
                    };
                    const ex2 = try trocar(ar, ex, qual, try novoInt(ar, qual, val));
                    var enc: std.ArrayList(u8) = .empty;
                    try (Writer{ .out = &enc, .gpa = ar }).bytes(sub_explicito, ex2);
                    break :blk try trocar(ar, texto, sub_explicito, enc.items);
                },
            };
            return .{ .campo = campo_texto, .conteudo = novo };
        },
        .previas_tela => |on| {
            const vv = try topo(ar, bytes, campo_voz_video);
            try conferir(vv);
            return .{ .campo = campo_voz_video, .conteudo = try trocar(ar, vv, sub_sem_previas, try novoEmbrulhado(ar, sub_sem_previas, @intFromBool(!on))) };
        },
        .atividade => |on| {
            const st = try topo(ar, bytes, campo_status);
            try conferir(st);
            return .{ .campo = campo_status, .conteudo = try trocar(ar, st, sub_atividade, try novoEmbrulhado(ar, sub_atividade, @intFromBool(on))) };
        },
        .dms_servidores, .servidor_dms, .pedidos, .amizade => {
            const priv = try topo(ar, bytes, campo_privacidade);
            try conferir(priv);
            const novo = switch (m) {
                .dms_servidores => |permitir| blk: {
                    // Os dois jeitos que o Discord guarda, iguais.
                    const restrito: u64 = @intFromBool(!permitir);
                    const a = try trocar(ar, priv, sub_dms_padrao, try novoInt(ar, sub_dms_padrao, restrito));
                    break :blk try trocar(ar, a, sub_dms_padrao_v2, try novoEmbrulhado(ar, sub_dms_padrao_v2, restrito));
                },
                .servidor_dms => |sd| blk: {
                    const ids = try idsDe(ar, priv, sub_restritos);
                    var lista: std.ArrayList(u64) = .empty;
                    for (ids) |g| if (g != sd.guild and std.mem.indexOfScalar(u64, lista.items, g) == null) try lista.append(ar, g);
                    if (!sd.permitir) try lista.append(ar, sd.guild);
                    var enc: ?[]const u8 = null;
                    if (lista.items.len > 0) {
                        var data: std.ArrayList(u8) = .empty;
                        for (lista.items) |g| {
                            var b: [8]u8 = undefined;
                            std.mem.writeInt(u64, &b, g, .little);
                            try data.appendSlice(ar, &b);
                        }
                        var e: std.ArrayList(u8) = .empty;
                        try (Writer{ .out = &e, .gpa = ar }).bytes(sub_restritos, data.items);
                        enc = e.items;
                    }
                    break :blk try trocar(ar, priv, sub_restritos, enc);
                },
                .pedidos => |on| try trocar(ar, priv, sub_pedidos, try novoEmbrulhado(ar, sub_pedidos, @intFromBool(!on))),
                .amizade => |f| try trocar(ar, priv, sub_amizade, try novoEmbrulhado(ar, sub_amizade, f & seguranca.amizade_todos)),
                else => unreachable,
            };
            return .{ .campo = campo_privacidade, .conteudo = novo };
        },
    }
}

/// `{"settings":"<só o campo de cima editado>","required_data_version":N}`. Com a versão
/// das configurações lidas, o Discord recusa (`out_of_date`) se outro aparelho gravou no
/// meio, em vez de desfazer a mudança dele.
pub fn patchBody(ar: std.mem.Allocator, bytes: []const u8, e: Editado) Error![]u8 {
    var only: std.ArrayList(u8) = .empty;
    try (Writer{ .out = &only, .gpa = ar }).bytes(e.campo, e.conteudo);
    const enc = std.base64.standard.Encoder;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(ar, "{\"settings\":\"");
    const at = out.items.len;
    try out.resize(ar, at + enc.calcSize(only.items.len));
    _ = enc.encode(out.items[at..], only.items);
    try out.append(ar, '"');
    const version = status_proto.dataVersion(bytes) catch null;
    if (version) |v| try out.print(ar, ",\"required_data_version\":{d}", .{v});
    try out.append(ar, '}');
    return out.toOwnedSlice(ar);
}

/// As configurações com o campo de cima trocado pelo editado (o que o Discord guarda
/// depois do PATCH): para os testes e a demonstração.
pub fn aplicado(ar: std.mem.Allocator, bytes: []const u8, e: Editado) Error![]const u8 {
    var only: std.ArrayList(u8) = .empty;
    try (Writer{ .out = &only, .gpa = ar }).bytes(e.campo, e.conteudo);
    var out: std.ArrayList(u8) = .empty;
    var posto = false;
    var r: Reader = .{ .buf = bytes };
    while (!r.done()) {
        const c = try proximo(&r);
        if (c.field != e.campo) {
            try out.appendSlice(ar, bytes[c.start..c.end]);
            continue;
        }
        if (!posto) try out.appendSlice(ar, only.items);
        posto = true;
    }
    if (!posto) try out.appendSlice(ar, only.items);
    return out.toOwnedSlice(ar);
}

// --- Testes ---------------------------------------------------------------------------

const tst = std.testing;

/// Configurações de exemplo: a versão, um campo de cima que o app não conhece, a
/// privacidade com campos desconhecidos dentro, o texto e o status.
fn exemplo(ar: std.mem.Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const w: Writer = .{ .out = &out, .gpa = ar };
    // versions { data_version = 42 }
    try w.bytes(1, &.{ 0x18, 42 });
    // Um campo de cima desconhecido (o 99, com bytes quaisquer).
    try w.bytes(99, "xyz");
    // privacy: restricted [7, 8] empacotados, default_guilds_restricted = true, campo 7
    // desconhecido (bool), friend_source_flags { 1: 6 }.
    var priv: std.ArrayList(u8) = .empty;
    const pw: Writer = .{ .out = &priv, .gpa = ar };
    var ids: [16]u8 = undefined;
    std.mem.writeInt(u64, ids[0..8], 7, .little);
    std.mem.writeInt(u64, ids[8..16], 8, .little);
    try pw.bytes(3, &ids);
    try pw.int(4, 1);
    try pw.int(7, 1);
    try pw.bytes(11, &.{ 0x08, 6 });
    try w.bytes(8, priv.items);
    // text_and_images: um campo conhecido de outra coisa (2) e o spam (27 = 2).
    var tx: std.ArrayList(u8) = .empty;
    const tw: Writer = .{ .out = &tx, .gpa = ar };
    try tw.bytes(2, &.{ 0x08, 1 });
    try tw.int(27, 2);
    try w.bytes(6, tx.items);
    // status: status "idle" (1) e show_current_game = false (BoolValue vazio).
    var st: std.ArrayList(u8) = .empty;
    const sw: Writer = .{ .out = &st, .gpa = ar };
    try sw.bytes(1, &.{ 0x0a, 4, 'i', 'd', 'l', 'e' });
    try sw.bytes(3, "");
    try w.bytes(11, st.items);
    // voice_and_video: afk_timeout { 1: 300 } (outra coisa) e disable_stream_previews { 1: 1 }.
    var vv: std.ArrayList(u8) = .empty;
    const vw: Writer = .{ .out = &vv, .gpa = ar };
    try vw.bytes(6, &.{ 0x08, 0xac, 0x02 });
    try vw.bytes(10, &.{ 0x08, 1 });
    try w.bytes(5, vv.items);
    return out.toOwnedSlice(ar);
}

test "privacidade: lê o que veio da conta" {
    var arena = std.heap.ArenaAllocator.init(tst.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const bytes = try exemplo(ar);
    const p = try ler(tst.allocator, bytes);
    defer tst.allocator.free(p.restritos);
    try tst.expect(p.lida);
    try tst.expectEqualSlices(Id, &.{ 7, 8 }, p.restritos);
    try tst.expect(!p.dms_servidores);
    try tst.expect(!p.dmsDe(7) and p.dmsDe(9));
    try tst.expectEqual(@as(u32, 6), p.amizade);
    try tst.expectEqual(seguranca.Spam.de_desconhecidos, p.spam);
    try tst.expect(!p.atividade);
    try tst.expect(!p.previas_tela);
    try tst.expect(previasDesligadas(bytes));
    // O que não veio fica no padrão do Discord.
    try tst.expect(p.pedidos);
    try tst.expectEqual(seguranca.Explicito.padrao, p.explicito_amigos);
    // Configurações vazias: tudo no padrão.
    const v = try ler(tst.allocator, "");
    try tst.expect(v.dms_servidores and v.atividade and v.previas_tela and v.amizade == seguranca.amizade_todos and v.restritos.len == 0);
    try tst.expect(!previasDesligadas(""));
    try tst.expect(!previasDesligadas(&.{ 0x2a, 0x05, 0x52 }));
}

test "privacidade: cada mudança vai e volta, e o resto sai como entrou" {
    var arena = std.heap.ArenaAllocator.init(tst.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const bytes = try exemplo(ar);
    const cases = [_]seguranca.Mudanca{
        .{ .spam = .todos },
        .{ .spam = .padrao },
        .{ .explicito_amigos = .borrar },
        .{ .explicito_outros = .bloquear },
        .{ .explicito_servidores = .mostrar },
        .{ .dms_servidores = true },
        .{ .servidor_dms = .{ .guild = 7, .permitir = true } },
        .{ .servidor_dms = .{ .guild = 50, .permitir = false } },
        .{ .pedidos = false },
        .{ .amizade = seguranca.amizade_todos },
        .{ .atividade = true },
        .{ .previas_tela = true },
        .{ .previas_tela = false },
    };
    for (cases) |m| {
        const e = try editar(ar, bytes, m);
        const depois = try aplicado(ar, bytes, e);
        const p = try ler(tst.allocator, depois);
        defer tst.allocator.free(p.restritos);
        switch (m) {
            .spam => |s| try tst.expectEqual(s, p.spam),
            .explicito_amigos => |x| try tst.expectEqual(x, p.explicito_amigos),
            .explicito_outros => |x| try tst.expectEqual(x, p.explicito_outros),
            .explicito_servidores => |x| try tst.expectEqual(x, p.explicito_servidores),
            .dms_servidores => |on| try tst.expectEqual(on, p.dms_servidores),
            .servidor_dms => |sd| try tst.expectEqual(sd.permitir, p.dmsDe(sd.guild)),
            .pedidos => |on| try tst.expectEqual(on, p.pedidos),
            .amizade => |f| try tst.expectEqual(f, p.amizade),
            .atividade => |on| try tst.expectEqual(on, p.atividade),
            .previas_tela => |on| {
                try tst.expectEqual(on, p.previas_tela);
                try tst.expectEqual(!on, previasDesligadas(depois));
                // O afk_timeout, ao lado, continua lá.
                try tst.expect(std.mem.indexOf(u8, e.conteudo, &.{ 0x32, 3, 0x08, 0xac, 0x02 }) != null);
            },
        }
        // Os outros campos de cima, iguais byte a byte (a versão e o desconhecido 99).
        try tst.expect(std.mem.startsWith(u8, depois, bytes[0..9]));
        try tst.expect(std.mem.indexOf(u8, depois, "xyz") != null);
        // O campo de dentro desconhecido da privacidade continua lá.
        if (e.campo == campo_privacidade) try tst.expect(std.mem.indexOf(u8, e.conteudo, &.{ 0x38, 1 }) != null);
    }
    // Abrir as DMs de um servidor não mexe nos outros da lista.
    const e = try editar(ar, bytes, .{ .servidor_dms = .{ .guild = 7, .permitir = true } });
    const p = try ler(tst.allocator, try aplicado(ar, bytes, e));
    defer tst.allocator.free(p.restritos);
    try tst.expectEqualSlices(Id, &.{8}, p.restritos);
}

test "privacidade: o corpo do PATCH leva só o campo de cima e a versão" {
    var arena = std.heap.ArenaAllocator.init(tst.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const bytes = try exemplo(ar);
    const e = try editar(ar, bytes, .{ .pedidos = false });
    const body = try patchBody(ar, bytes, e);
    try tst.expect(std.mem.endsWith(u8, body, ",\"required_data_version\":42}"));
    const v = try std.json.parseFromSliceLeaky(std.json.Value, ar, body, .{});
    const b64 = v.object.get("settings").?.string;
    const dec = try status_proto.decodeBase64(ar, b64);
    // Só o campo 8, e nele a mudança.
    var r: Reader = .{ .buf = dec };
    const c = try proximo(&r);
    try tst.expect(r.done() and c.field == campo_privacidade);
    const p = try ler(tst.allocator, dec);
    defer tst.allocator.free(p.restritos);
    try tst.expect(!p.pedidos);
}

test "privacidade: configurações estragadas nunca são escritas" {
    var arena = std.heap.ArenaAllocator.init(tst.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const bytes = try exemplo(ar);
    // Cortada no meio.
    try tst.expectError(error.Truncated, editar(ar, bytes[0 .. bytes.len - 3], .{ .atividade = true }));
    // O campo 8 como varint (tipo errado).
    try tst.expectError(error.Malformed, editar(ar, &.{ 0x40, 1 }, .{ .pedidos = true }));
    // A lista com um tamanho que não é múltiplo de 8.
    try tst.expectError(error.Malformed, ler(tst.allocator, &.{ 0x42, 3, 0x1a, 1, 0 }));
}
