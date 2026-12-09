//! Pedidos pequenos de um clique sobre mensagens e pessoas: tirar os cartões de links
//! de uma mensagem e um arquivo de uma mensagem nossa. Aqui ficam os tipos, a lógica
//! pura e os corpos JSON que vão para a API (testados no `zig build test`); a rede é
//! net/extras_net.zig, a demonstração app_extras.zig e as telas ficam em ui/.
//!
//! Nada aqui roda sozinho: cada comando sai de um clique da pessoa, uma vez.
const std = @import("std");
const types = @import("types.zig");
const links = @import("links.zig");
const presente = @import("presente.zig");
const Id = types.Id;

/// SUPPRESS_EMBEDS: a mensagem fica sem os cartões dos links (e sem as imagens deles).
pub const flag_sem_cartoes: u32 = 1 << 2;

/// O que a interface pede à rede (listas no c_allocator; quem executa libera com `freeCmd`).
pub const Cmd = union(enum) {
    /// "Remover embeds": PATCH da mensagem com as flags de agora mais SUPPRESS_EMBEDS. A
    /// nossa, ou a dos outros com "Gerenciar mensagens" (o Discord só deixa mudar as flags).
    sem_cartoes: struct { channel: Id, id: Id, flags: u32 },
    /// Tirar um arquivo da nossa mensagem: PATCH com `attachments` = os que ficam (o
    /// Discord apaga quem não está na lista).
    tirar_arquivo: struct { channel: Id, id: Id, ficam: []const Id },
    /// O cartão de um link de presente: GET /entitlements/gift-codes/{código}.
    presente: links.InviteCode,
    /// Resgatar o presente (só do clique no botão do cartão): POST .../redeem.
    resgatar: struct { code: links.InviteCode, channel: Id },
};

pub fn freeCmd(gpa: std.mem.Allocator, cmd: Cmd) void {
    switch (cmd) {
        .tirar_arquivo => |x| if (x.ficam.len > 0) gpa.free(x.ficam),
        .sem_cartoes, .presente, .resgatar => {},
    }
}

/// O que volta da rede (textos no c_allocator; quem recebe libera com `freeEvent`).
pub const Event = union(enum) {
    /// O presente de um código (`info` só com `estado` .ok).
    presente: struct { code: links.InviteCode, estado: enum { ok, invalido, falhou }, info: presente.Presente = .{} },
    resgate: struct { code: links.InviteCode, r: presente.Resgate },
};

pub fn freeEvent(gpa: std.mem.Allocator, e: Event) void {
    switch (e) {
        .presente => |p| p.info.deinit(gpa),
        .resgate => {},
    }
}

/// O comando que não vai sair: quem espera a resposta fica sabendo.
pub fn dropped(cmd: Cmd) ?Event {
    return switch (cmd) {
        .presente => |code| .{ .presente = .{ .code = code, .estado = .falhou } },
        .resgatar => |x| .{ .resgate = .{ .code = x.code, .r = .sem_conexao } },
        else => null,
    };
}

// --- Mensagem: cartões e arquivos -----------------------------------------------------------

/// O corpo do PATCH que tira os cartões: as flags que a mensagem já tem vão junto (o
/// Discord troca o campo inteiro).
pub fn corpoSemCartoes(buf: []u8, flags: u32) []const u8 {
    return std.fmt.bufPrint(buf, "{{\"flags\":{d}}}", .{flags | flag_sem_cartoes}) catch "";
}

/// O corpo do PATCH que tira um arquivo: só os IDs dos que ficam (`{"id":"…"}`), como
/// o Discord aceita. Alocado com `gpa`.
pub fn corpoFicam(gpa: std.mem.Allocator, ficam: []const Id) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"attachments\":[");
    for (ficam, 0..) |id, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "{{\"id\":\"{d}\"}}", .{id});
    }
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

/// "Remover embeds" aparece? Nossa mensagem, ou de outro com "Gerenciar mensagens"; com
/// cartão ou imagem de link para tirar; e ainda sem a flag.
pub fn podeTirarCartoes(nossa: bool, gerencia: bool, tem_cartoes: bool, flags: u32) bool {
    return (nossa or gerencia) and tem_cartoes and flags & flag_sem_cartoes == 0;
}

/// A mensagem tem algo que a flag tira: um cartão de link ou a imagem de um link.
pub fn temCartoes(m: *const types.Message) bool {
    if (m.embeds.len > 0) return true;
    for (m.attachments) |a| if (a.embed) return true;
    return false;
}

/// Os arquivos de verdade (anexados, com ID; nem figurinha nem imagem de link).
pub fn arquivos(m: *const types.Message) usize {
    var n: usize = 0;
    for (m.attachments) |a| if (!a.embed and a.id != 0) {
        n += 1;
    };
    return n;
}

/// "Remover anexo" aparece? Só na nossa mensagem, e a mensagem não pode ficar vazia (sem
/// texto e sem outro arquivo, o Discord recusa: aí é apagar a mensagem).
pub fn podeTirarArquivo(nossa: bool, n_arquivos: usize, texto_len: usize) bool {
    return nossa and n_arquivos > 0 and (n_arquivos > 1 or texto_len > 0);
}

/// Os IDs dos arquivos que ficam sem `tirar` (no c_allocator do chamador). null = o
/// arquivo nem está na mensagem.
pub fn ficamSem(gpa: std.mem.Allocator, m: *const types.Message, tirar: Id) !?[]Id {
    var list: std.ArrayList(Id) = .empty;
    errdefer list.deinit(gpa);
    var achou = false;
    for (m.attachments) |a| {
        if (a.embed or a.id == 0) continue;
        if (a.id == tirar) {
            achou = true;
            continue;
        }
        try list.append(gpa, a.id);
    }
    if (!achou) {
        list.deinit(gpa);
        return null;
    }
    return try list.toOwnedSlice(gpa);
}

const tst = std.testing;

test "remover embeds: as flags de antes vão junto com a SUPPRESS_EMBEDS" {
    var buf: [48]u8 = undefined;
    try tst.expectEqualStrings("{\"flags\":4}", corpoSemCartoes(&buf, 0));
    // Publicada no canal de anúncios (1) e só quem usou vê (64): continuam.
    try tst.expectEqualStrings("{\"flags\":69}", corpoSemCartoes(&buf, 1 | 64));
    // Já sem cartões: o mesmo número.
    try tst.expectEqualStrings("{\"flags\":4}", corpoSemCartoes(&buf, 4));
}

test "remover embeds: quem pode e quando aparece" {
    try tst.expect(podeTirarCartoes(true, false, true, 0));
    try tst.expect(podeTirarCartoes(false, true, true, 0));
    // Dos outros sem gerenciar mensagens, sem cartão ou já tirados: não.
    try tst.expect(!podeTirarCartoes(false, false, true, 0));
    try tst.expect(!podeTirarCartoes(true, true, false, 0));
    try tst.expect(!podeTirarCartoes(true, false, true, flag_sem_cartoes | 1));
    var m: types.Message = .{ .id = 1, .channel = 2, .author = 3, .timestamp = 0, .content = "" };
    try tst.expect(!temCartoes(&m));
    const so_link = [_]types.Attachment{.{ .url = "u", .filename = "f", .embed = true }};
    m.attachments = &so_link;
    try tst.expect(temCartoes(&m));
}

test "remover anexo: o corpo leva só os que ficam" {
    const a = tst.allocator;
    const atts = [_]types.Attachment{
        .{ .url = "u1", .filename = "a.png", .id = 11 },
        .{ .url = "u2", .filename = "b.png", .id = 22 },
        // A imagem de um link e uma figurinha (sem ID) não são arquivos da mensagem.
        .{ .url = "u3", .filename = "c.gif", .embed = true },
        .{ .url = "u4", .filename = "fig" },
        .{ .url = "u5", .filename = "d.txt", .id = 33 },
    };
    const m: types.Message = .{ .id = 1, .channel = 2, .author = 3, .timestamp = 0, .content = "", .attachments = &atts };
    try tst.expectEqual(@as(usize, 3), arquivos(&m));
    const ficam = (try ficamSem(a, &m, 22)).?;
    defer a.free(ficam);
    try tst.expectEqualSlices(Id, &.{ 11, 33 }, ficam);
    const body = try corpoFicam(a, ficam);
    defer a.free(body);
    try tst.expectEqualStrings("{\"attachments\":[{\"id\":\"11\"},{\"id\":\"33\"}]}", body);
    // Um ID que não é da mensagem: nada sai.
    try tst.expect((try ficamSem(a, &m, 99)) == null);
    // O último arquivo de uma mensagem com texto: a lista vazia.
    const vazio = try corpoFicam(a, &.{});
    defer a.free(vazio);
    try tst.expectEqualStrings("{\"attachments\":[]}", vazio);
}

test "remover anexo: a mensagem não pode ficar vazia" {
    try tst.expect(podeTirarArquivo(true, 2, 0));
    try tst.expect(podeTirarArquivo(true, 1, 5));
    // O único arquivo, sem texto: é apagar a mensagem.
    try tst.expect(!podeTirarArquivo(true, 1, 0));
    // Dos outros, nunca (nem gerenciando mensagens).
    try tst.expect(!podeTirarArquivo(false, 2, 5));
    try tst.expect(!podeTirarArquivo(true, 0, 5));
}
