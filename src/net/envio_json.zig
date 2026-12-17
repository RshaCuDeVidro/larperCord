//! O que vai e volta do Discord no envio e nas listas sob demanda: o corpo de
//! uma mensagem (flags, allowed_mentions, anexos com spoiler e texto
//! alternativo), o voto numa enquete, os caminhos das fixadas, de quem reagiu e
//! de quem votou, e a leitura da enquete. Sem rede, para dar para testar.
const std = @import("std");
const types = @import("../core/types.zig");
const envio = @import("../core/envio.zig");
const polls = @import("../core/polls.zig");
const i18n = @import("../ui/i18n.zig");
const j = @import("jsonx.zig");
const Id = types.Id;
const Value = std.json.Value;

const alloc = std.heap.c_allocator;

/// Pessoas por página (quem reagiu, quem votou): o padrão do Discord.
pub const people_page = 25;
/// Fixadas por página: o máximo que o Discord aceita.
pub const pins_page = 50;

pub const MessageParams = struct {
    content: []const u8,
    nonce: u64,
    reply_to: Id = 0,
    opts: envio.SendOpts = .{},
    /// Nome de cada arquivo (sem a pasta), na ordem de `files[n]`.
    names: []const []const u8 = &.{},
    /// Spoiler e texto alternativo de cada arquivo (pode ter menos que `names`).
    files: []const envio.FileOpt = &.{},
    /// O `upload_filename` de cada arquivo que já subiu para o armazenamento do Discord
    /// (o mesmo número de `names`): a mensagem só aponta para eles, sem o multipart.
    uploaded: []const []const u8 = &.{},
};

/// Nome com que o arquivo vai: spoiler é `SPOILER_` na frente, como o cliente oficial.
pub fn uploadName(buf: []u8, name: []const u8, spoiler: bool) []const u8 {
    if (!spoiler or std.mem.startsWith(u8, name, "SPOILER_")) return name;
    return std.fmt.bufPrint(buf, "SPOILER_{s}", .{name}) catch name;
}

/// O tipo da parte de um arquivo no multipart, quando o curl não acerta sozinho:
/// o navegador manda `audio/ogg` num .ogg (o áudio gravado na caixa, ou qualquer
/// um da bandeja), e o curl mandaria application/octet-stream. null = o do curl.
pub fn partType(name: []const u8) ?[:0]const u8 {
    if (std.ascii.endsWithIgnoreCase(name, ".ogg") or std.ascii.endsWithIgnoreCase(name, ".opus")) return "audio/ogg";
    return null;
}

/// Corpo de POST /channels/{id}/messages (ou o `payload_json`, com arquivos).
/// Respondendo, `allowed_mentions` mantém as menções normais e decide só se
/// quem escreveu a mensagem respondida é avisado; "não mencionar ninguém" é
/// `parse` vazio.
pub fn messageBody(b: *std.ArrayList(u8), a: std.mem.Allocator, p: MessageParams) !void {
    try b.appendSlice(a, "{\"content\":");
    try j.writeString(b, a, p.content);
    try b.print(a, ",\"nonce\":\"{d}\",\"tts\":{s}", .{ p.nonce, if (p.opts.tts) "true" else "false" });
    const fl = envio.flags(p.opts);
    if (fl != 0) try b.print(a, ",\"flags\":{d}", .{fl});
    if (p.reply_to != 0) try b.print(a, ",\"message_reference\":{{\"message_id\":\"{d}\"{s}}}", .{ p.reply_to, if (p.opts.reply_soft) ",\"fail_if_not_exists\":false" else "" });
    if (p.opts.no_pings) {
        try b.appendSlice(a, ",\"allowed_mentions\":{\"parse\":[],\"replied_user\":false}");
    } else if (p.reply_to != 0) {
        try b.print(a, ",\"allowed_mentions\":{{\"parse\":[\"users\",\"roles\",\"everyone\"],\"replied_user\":{s}}}", .{if (p.opts.ping_reply) "true" else "false"});
    }
    if (p.names.len > 0) {
        // Os arquivos que já subiram (o caminho de sempre): `id` como texto e o
        // `uploaded_filename` de cada um, como o cliente oficial. Sem eles, o multipart
        // antigo: payload_json + files[n], `id` = n.
        const cloud = p.uploaded.len == p.names.len;
        try b.appendSlice(a, ",\"attachments\":[");
        for (p.names, 0..) |name, i| {
            const f: envio.FileOpt = if (i < p.files.len) p.files[i] else .{};
            if (i > 0) try b.append(a, ',');
            var nb: [300]u8 = undefined;
            if (cloud) try b.print(a, "{{\"id\":\"{d}\",\"filename\":", .{i}) else try b.print(a, "{{\"id\":{d},\"filename\":", .{i});
            try j.writeString(b, a, uploadName(&nb, name, f.spoiler));
            if (cloud) {
                try b.appendSlice(a, ",\"uploaded_filename\":");
                try j.writeString(b, a, p.uploaded[i]);
            }
            if (f.spoiler) try b.appendSlice(a, ",\"is_spoiler\":true");
            if (f.alt.len > 0) {
                try b.appendSlice(a, ",\"description\":");
                try j.writeString(b, a, envio.clampAlt(f.alt));
            }
            try b.append(a, '}');
        }
        try b.append(a, ']');
    }
    try b.append(a, '}');
}

/// Corpo de POST /channels/{id}/messages com uma enquete, como o cliente oficial: sem
/// texto, a pergunta e as opções só com texto, o prazo em horas e o layout padrão (1).
pub fn pollBody(b: *std.ArrayList(u8), a: std.mem.Allocator, dr: *const polls.Draft, nonce: u64) !void {
    try b.print(a, "{{\"content\":\"\",\"nonce\":\"{d}\",\"tts\":false,\"flags\":0,\"poll\":{{\"question\":{{\"text\":", .{nonce});
    try j.writeString(b, a, dr.question);
    try b.appendSlice(a, "},\"answers\":[");
    for (dr.slice(), 0..) |t, i| {
        if (i > 0) try b.append(a, ',');
        try b.appendSlice(a, "{\"poll_media\":{\"text\":");
        try j.writeString(b, a, t);
        // O emoji da resposta: Unicode pelo próprio caractere, personalizado pelo ID.
        const e = &dr.emojis[i];
        if (e.len > 0) {
            if (e.custom != 0) {
                try b.print(a, ",\"emoji\":{{\"id\":\"{d}\",\"name\":", .{e.custom});
                try j.writeString(b, a, e.text());
                try b.append(a, '}');
            } else {
                try b.appendSlice(a, ",\"emoji\":{\"name\":");
                try j.writeString(b, a, e.text());
                try b.append(a, '}');
            }
        }
        try b.appendSlice(a, "}}");
    }
    try b.print(a, "],\"allow_multiselect\":{s},\"duration\":{d},\"layout_type\":1}}}}", .{ if (dr.multi) "true" else "false", dr.hours });
}

/// POST /channels/{c}/polls/{m}/expire: acaba a enquete agora (só a de quem criou).
pub fn pollExpirePath(buf: []u8, ch: Id, msg: Id) []const u8 {
    return std.fmt.bufPrint(buf, "/channels/{d}/polls/{d}/expire", .{ ch, msg }) catch "";
}

/// POST /channels/{c}/messages/{m}/crosspost: publica a mensagem de um canal de
/// anúncios nos canais que o seguem.
pub fn crosspostPath(buf: []u8, ch: Id, msg: Id) []const u8 {
    return std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/crosspost", .{ ch, msg }) catch "";
}

/// POST /channels/{c}/followers: segue o canal de anúncios `c`, mandando para `target`.
pub fn followPath(buf: []u8, ch: Id) []const u8 {
    return std.fmt.bufPrint(buf, "/channels/{d}/followers", .{ch}) catch "";
}

pub fn followBody(buf: []u8, target: Id) []const u8 {
    return std.fmt.bufPrint(buf, "{{\"webhook_channel_id\":\"{d}\"}}", .{target}) catch "";
}

/// As flags de uma mensagem (MESSAGE_UPDATE, a resposta do crosspost); null = não vieram.
pub fn flagsOf(m: Value) ?u32 {
    const f = j.int(j.get(m, "flags")) orelse return null;
    return @intCast(std.math.clamp(f, 0, std.math.maxInt(u32)));
}

// --- Mensagem de voz ----------------------------------------------------------------
//
// Como o cliente oficial: (1) POST /channels/{c}/attachments pede um lugar para o
// arquivo, (2) o Ogg sobe com um PUT direto no endereço que voltou (o armazenamento do
// Discord no Google Cloud, sem o token) e (3) a mensagem sai sem texto, com a flag de
// mensagem de voz (1 << 13) e o anexo apontando para o arquivo que subiu, com a
// duração e a forma de onda.

/// O nome que o cliente oficial dá ao arquivo de uma mensagem de voz.
pub const voice_filename = "voice-message.ogg";
/// IS_VOICE_MESSAGE.
pub const voice_flag: u32 = 1 << 13;
/// Onde o endereço de upload pode apontar (e só por HTTPS).
pub const upload_host = "discord-attachments-uploads-prd.storage.googleapis.com";

/// Corpo do passo 1: um arquivo, o 0.
pub fn voiceSlotBody(buf: []u8, size: u64) []const u8 {
    return std.fmt.bufPrint(buf, "{{\"files\":[{{\"filename\":\"" ++ voice_filename ++ "\",\"file_size\":{d},\"id\":\"0\",\"is_clip\":false,\"original_content_type\":\"audio/ogg\"}}]}}", .{size}) catch "";
}

/// O que volta do passo 1 (fatias do JSON lido).
pub const UploadSlot = struct { url: []const u8, name: []const u8 };

pub fn uploadSlot(root: Value) ?UploadSlot {
    const list = j.array(j.get(root, "attachments"));
    if (list.len != 1) return null;
    return slotOf(list[0]);
}

fn slotOf(v: Value) ?UploadSlot {
    const url = j.str(j.get(v, "upload_url")) orelse return null;
    const name = j.str(j.get(v, "upload_filename")) orelse return null;
    if (name.len == 0 or name.len > 1024) return null;
    for (name) |ch| if (ch < 0x20 or ch == 0x7f) return null;
    return .{ .url = url, .name = name };
}

// --- Arquivos de uma mensagem ---------------------------------------------------------
//
// Todo arquivo sobe como o da mensagem de voz (o cliente oficial faz assim): um pedido só
// com os lugares de todos (`files`, até 10, com o `id` de cada um), um PUT por arquivo,
// com o andamento contado (core/subida.zig), e a mensagem com o `uploaded_filename` de
// cada um (`messageBody` com `uploaded`). Um envio cancelado, ou que falhou depois de algum
// arquivo subir, apaga o que subiu: DELETE /attachments/{upload_filename}.

pub const SlotFile = struct { name: []const u8, size: u64, spoiler: bool = false };

/// O tipo do arquivo pela extensão, como o navegador põe em `original_content_type` (sem
/// tipo conhecido, o campo fica de fora, como no cliente oficial).
pub fn contentType(name: []const u8) ?[]const u8 {
    const ext = std.fs.path.extension(name);
    const table = [_]struct { []const u8, []const u8 }{
        .{ ".png", "image/png" },     .{ ".jpg", "image/jpeg" },       .{ ".jpeg", "image/jpeg" },
        .{ ".gif", "image/gif" },     .{ ".webp", "image/webp" },      .{ ".avif", "image/avif" },
        .{ ".mp4", "video/mp4" },     .{ ".webm", "video/webm" },      .{ ".mov", "video/quicktime" },
        .{ ".mp3", "audio/mpeg" },    .{ ".ogg", "audio/ogg" },        .{ ".opus", "audio/ogg" },
        .{ ".wav", "audio/wav" },     .{ ".flac", "audio/flac" },      .{ ".m4a", "audio/mp4" },
        .{ ".txt", "text/plain" },    .{ ".pdf", "application/pdf" },  .{ ".zip", "application/zip" },
        .{ ".json", "application/json" },
    };
    for (table) |t| if (std.ascii.eqlIgnoreCase(ext, t[0])) return t[1];
    return null;
}

/// Corpo de POST /channels/{c}/attachments: o lugar de cada arquivo, com o `id` (a ordem
/// dos arquivos na mensagem), o nome com que vai (com o SPOILER_) e o tamanho.
pub fn slotsBody(b: *std.ArrayList(u8), a: std.mem.Allocator, files: []const SlotFile) !void {
    try b.appendSlice(a, "{\"files\":[");
    for (files, 0..) |f, i| {
        if (i > 0) try b.append(a, ',');
        var nb: [300]u8 = undefined;
        const name = uploadName(&nb, f.name, f.spoiler);
        try b.appendSlice(a, "{\"filename\":");
        try j.writeString(b, a, name);
        try b.print(a, ",\"file_size\":{d},\"id\":\"{d}\",\"is_clip\":false", .{ f.size, i });
        if (contentType(name)) |t| try b.print(a, ",\"original_content_type\":\"{s}\"", .{t});
        try b.append(a, '}');
    }
    try b.appendSlice(a, "]}");
}

/// Os lugares que voltaram, na ordem dos arquivos: cada um pelo `id` dele (sem `id`, pela
/// posição). Falta um, sobra um ou um vem torto: false (nada sobe).
pub fn uploadSlots(root: Value, out: []UploadSlot) bool {
    const list = j.array(j.get(root, "attachments"));
    if (list.len != out.len or out.len == 0) return false;
    var seen: [32]bool = @splat(false);
    if (out.len > seen.len) return false;
    for (list, 0..) |v, pos| {
        const slot = slotOf(v) orelse return false;
        const idx: usize = if (j.get(v, "id")) |iv| switch (iv) {
            .string => |s| std.fmt.parseInt(usize, s, 10) catch return false,
            .integer => |n| if (n >= 0) @intCast(n) else return false,
            .null => pos,
            else => return false,
        } else pos;
        if (idx >= out.len or seen[idx]) return false;
        seen[idx] = true;
        out[idx] = slot;
    }
    return true;
}

/// DELETE /attachments/{upload_filename}: o arquivo que subiu e não vai ser usado. Cada
/// pedaço do nome vai codificado (a barra entre eles fica).
pub fn deleteUploadPath(buf: []u8, upload_filename: []const u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.writeAll("/attachments/") catch return null;
    var first = true;
    var it = std.mem.splitScalar(u8, upload_filename, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return null;
        if (!first) w.writeByte('/') catch return null;
        first = false;
        for (part) |ch| {
            const safe = std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~';
            if (safe) w.writeByte(ch) catch return null else w.print("%{X:0>2}", .{ch}) catch return null;
        }
    }
    if (first) return null;
    return w.buffered();
}

/// O nome que a demonstração dá ao arquivo `i` que "subiu" (o de verdade vem do Discord).
pub fn demoUploaded(buf: []u8, i: usize, name: []const u8, spoiler: bool) []const u8 {
    var nb: [300]u8 = undefined;
    return std.fmt.bufPrint(buf, "demo-upload/{d}/{s}", .{ i, uploadName(&nb, name, spoiler) }) catch "demo-upload";
}

/// O endereço de upload é mesmo o armazenamento do Discord: HTTPS, o host certo, sem
/// usuário nem porta. `local`: o Discord de mentira do QA, em 127.0.0.1.
pub fn uploadUrlOk(url: []const u8, local: bool) bool {
    if (url.len == 0 or url.len > 4096) return false;
    for (url) |ch| if (ch <= 0x20 or ch == 0x7f or ch == '#') return false;
    if (local and std.mem.startsWith(u8, url, "http://127.0.0.1:")) return true;
    const pre = "https://" ++ upload_host;
    if (!std.mem.startsWith(u8, url, pre)) return false;
    const rest = url[pre.len..];
    return rest.len > 0 and rest[0] == '/';
}

pub const VoiceParams = struct {
    nonce: u64,
    /// `upload_filename` do passo 1.
    uploaded: []const u8,
    ms: u32,
    /// Bytes de 0 a 255 (até 256), viram base64.
    wave: []const u8,
    reply_to: Id = 0,
    opts: envio.SendOpts = .{},
};

/// Corpo do passo 3. Silenciosa continua valendo (é das flags aceitas junto); sem
/// prévia de link não faz sentido sem texto. Respondendo, as menções como num texto.
pub fn voiceBody(b: *std.ArrayList(u8), a: std.mem.Allocator, p: VoiceParams) !void {
    var fl: u32 = voice_flag;
    if (p.opts.silent) fl |= envio.flag_suppress_notifications;
    try b.print(a, "{{\"content\":\"\",\"nonce\":\"{d}\",\"tts\":false,\"flags\":{d}", .{ p.nonce, fl });
    if (p.reply_to != 0) try b.print(a, ",\"message_reference\":{{\"message_id\":\"{d}\"}}", .{p.reply_to});
    if (p.opts.no_pings) {
        try b.appendSlice(a, ",\"allowed_mentions\":{\"parse\":[],\"replied_user\":false}");
    } else if (p.reply_to != 0) {
        try b.print(a, ",\"allowed_mentions\":{{\"parse\":[\"users\",\"roles\",\"everyone\"],\"replied_user\":{s}}}", .{if (p.opts.ping_reply) "true" else "false"});
    }
    try b.appendSlice(a, ",\"attachments\":[{\"id\":\"0\",\"filename\":\"" ++ voice_filename ++ "\",\"uploaded_filename\":");
    try j.writeString(b, a, p.uploaded);
    // A duração com duas casas, em segundos.
    try b.print(a, ",\"duration_secs\":{d}.{d:0>2},\"waveform\":\"", .{ p.ms / 1000, (p.ms % 1000) / 10 });
    const wave = p.wave[0..@min(p.wave.len, 256)];
    var enc: [std.base64.standard.Encoder.calcSize(256)]u8 = undefined;
    try b.appendSlice(a, std.base64.standard.Encoder.encode(&enc, wave));
    try b.appendSlice(a, "\"}]}");
}

/// Corpo de PUT /channels/{c}/polls/{m}/answers/@me (lista vazia tira o voto).
pub fn pollVoteBody(buf: []u8, answers: []const u32) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.writeAll("{\"answer_ids\":[") catch return "";
    for (answers, 0..) |id, i| w.print("{s}{d}", .{ if (i > 0) "," else "", id }) catch return "";
    w.writeAll("]}") catch return "";
    return w.buffered();
}

/// GET /channels/{id}/messages/pins (o caminho atual; o /pins antigo está
/// marcado como obsoleto). `before`: o `pinned_at` da última que veio.
pub fn pinsPath(buf: []u8, ch: Id, before: []const u8) []const u8 {
    if (before.len == 0) return std.fmt.bufPrint(buf, "/channels/{d}/messages/pins?limit={d}", .{ ch, pins_page }) catch "";
    var enc: [160]u8 = undefined;
    return std.fmt.bufPrint(buf, "/channels/{d}/messages/pins?limit={d}&before={s}", .{ ch, pins_page, j.urlEncode(&enc, before) }) catch "";
}

/// GET /channels/{c}/messages/{m}/reactions/{emoji}: quem reagiu (type 0) ou
/// deu super reação (type 1), uma página depois de `after`.
pub fn reactorsPath(buf: []u8, ch: Id, msg: Id, emoji: *const types.Reaction, burst: bool, after: Id) []const u8 {
    var enc: [128]u8 = undefined;
    const key = j.reactionKey(&enc, emoji.text(), emoji.custom);
    const t: u8 = if (burst) 1 else 0;
    if (after == 0) return std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}?limit={d}&type={d}", .{ ch, msg, key, people_page, t }) catch "";
    return std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}?limit={d}&type={d}&after={d}", .{ ch, msg, key, people_page, t, after }) catch "";
}

/// GET /channels/{c}/polls/{m}/answers/{answer}: quem votou nessa opção.
pub fn votersPath(buf: []u8, ch: Id, msg: Id, answer: u32, after: Id) []const u8 {
    if (after == 0) return std.fmt.bufPrint(buf, "/channels/{d}/polls/{d}/answers/{d}?limit={d}", .{ ch, msg, answer, people_page }) catch "";
    return std.fmt.bufPrint(buf, "/channels/{d}/polls/{d}/answers/{d}?limit={d}&after={d}", .{ ch, msg, answer, people_page, after }) catch "";
}

/// As pessoas de uma página: quem votou vem em `{"users": […]}`, quem reagiu
/// numa lista solta.
pub fn peopleItems(root: Value, voters: bool) []const Value {
    return if (voters) j.array(j.get(root, "users")) else j.array(root);
}

pub const PinsPage = struct { items: []const Value, more: bool, cursor: envio.PinCursor };

/// A resposta das fixadas: `{"items": [{"pinned_at", "message"}], "has_more"}`.
/// (A forma antiga, uma lista de mensagens, ainda é lida: sem mais páginas.)
pub fn pinsPageOf(root: Value) PinsPage {
    if (root == .array) return .{ .items = j.array(root), .more = false, .cursor = .{} };
    const items = j.array(j.get(root, "items"));
    const more = if (j.get(root, "has_more")) |m| m == .bool and m.bool else false;
    const last = if (items.len > 0) j.str(j.get(items[items.len - 1], "pinned_at")) orelse "" else "";
    // Sem onde continuar, não dá para pedir a próxima.
    return .{ .items = items, .more = more and last.len > 0, .cursor = envio.PinCursor.init(last) };
}

/// Super reações de uma reação do histórico (`count_details.burst`).
pub fn burstCount(rv: Value) u16 {
    const cd = j.get(rv, "count_details") orelse return 0;
    return @intCast(std.math.clamp(j.int(j.get(cd, "burst")) orelse 0, 0, 65535));
}

/// A primeira cor de `burst_colors` ("#f0ca59"), como 0xRRGGBB; 0 = sem cor que preste.
/// Vem na reação do histórico e no MESSAGE_REACTION_ADD de uma super reação.
pub fn burstColor(v: Value) u32 {
    const list = j.array(j.get(v, "burst_colors"));
    if (list.len == 0) return 0;
    const s = j.str(list[0]) orelse return 0;
    const hex = if (s.len > 0 and s[0] == '#') s[1..] else s;
    if (hex.len != 6) return 0;
    return std.fmt.parseInt(u32, hex, 16) catch 0;
}

pub const ReactRequest = struct { method: [:0]const u8, path: []const u8 };

/// Pôr ou tirar a nossa reação. A super (`burst` > 0) é outro tipo de reação para o
/// Discord: PUT com `type=1` e DELETE com o tipo no caminho, como o cliente oficial.
pub fn reactRequest(buf: []u8, ch: Id, msg: Id, emoji: *const types.Reaction, add: bool) ReactRequest {
    var enc: [128]u8 = undefined;
    const key = j.reactionKey(&enc, emoji.text(), emoji.custom);
    const burst = emoji.burst > 0;
    if (add) return .{ .method = "PUT", .path = (if (burst)
        std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}/@me?location=Message&type=1", .{ ch, msg, key })
    else
        std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}/@me", .{ ch, msg, key })) catch "" };
    return .{ .method = "DELETE", .path = (if (burst)
        std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}/1/@me", .{ ch, msg, key })
    else
        std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}/@me", .{ ch, msg, key })) catch "" };
}

test "super reação: o pedido leva o tipo, e a normal continua igual" {
    var buf: [256]u8 = undefined;
    var r = types.Reaction.init("🔥");
    const put = reactRequest(&buf, 1, 2, &r, true);
    try std.testing.expectEqualStrings("PUT", put.method);
    try std.testing.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%94%A5/@me", put.path);
    try std.testing.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%94%A5/@me", reactRequest(&buf, 1, 2, &r, false).path);
    r.burst = 1;
    try std.testing.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%94%A5/@me?location=Message&type=1", reactRequest(&buf, 1, 2, &r, true).path);
    const del = reactRequest(&buf, 1, 2, &r, false);
    try std.testing.expectEqualStrings("DELETE", del.method);
    try std.testing.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%94%A5/1/@me", del.path);
    // Personalizado: nome:id, também na super.
    var cu = types.Reaction.initCustom("kek", 99, false);
    cu.burst = 1;
    try std.testing.expectEqualStrings("/channels/1/messages/2/reactions/kek:99/1/@me", reactRequest(&buf, 1, 2, &cu, false).path);
}

test "super reação: a cor vem da primeira de burst_colors" {
    const gpa = std.testing.allocator;
    const ok = try std.json.parseFromSlice(Value, gpa, "{\"burst_colors\":[\"#f0ca59\",\"#4c704f\"]}", .{});
    defer ok.deinit();
    try std.testing.expectEqual(@as(u32, 0xf0ca59), burstColor(ok.value));
    // Sem o # também vale; sem lista, vazia, torta ou de outro tipo: sem cor (o app usa a dele).
    for ([_][]const u8{ "{}", "{\"burst_colors\":[]}", "{\"burst_colors\":[\"4c704f\"]}", "{\"burst_colors\":[\"#zzz\"]}", "{\"burst_colors\":[3]}", "{\"burst_colors\":null}", "{\"burst_colors\":[\"#gggggg\"]}" }, [_]u32{ 0, 0, 0x4c704f, 0, 0, 0, 0 }) |src, want| {
        const p = try std.json.parseFromSlice(Value, gpa, src, .{});
        defer p.deinit();
        try std.testing.expectEqual(want, burstColor(p.value));
    }
}

fn emojiOf(e: Value) types.Reaction {
    const name = j.str(j.get(e, "name")) orelse return .{};
    if (j.isNull(j.get(e, "id"))) return types.Reaction.init(name);
    const animated = if (j.get(e, "animated")) |a| a == .bool and a.bool else false;
    return types.Reaction.initCustom(name, j.id(j.get(e, "id")) orelse 0, animated);
}

/// A enquete de uma mensagem (`poll`), com os textos e os votos. Quem recebe
/// fica com ela (polls.destroy).
pub fn parsePoll(pv: Value) !*polls.Poll {
    const p = try polls.create();
    errdefer polls.destroy(p);
    var texts: [polls.max_answers][]const u8 = undefined;
    for (j.array(j.get(pv, "answers"))) |av| {
        if (p.n == polls.max_answers) break;
        const a = &p.answers[p.n];
        a.id = @intCast(std.math.clamp(j.int(j.get(av, "answer_id")) orelse 0, 0, std.math.maxInt(u32)));
        const media = j.get(av, "poll_media");
        texts[p.n] = if (media) |m| j.str(j.get(m, "text")) orelse "" else "";
        if (media) |m| if (j.get(m, "emoji")) |e| {
            a.emoji = emojiOf(e);
        };
        p.n += 1;
    }
    p.expiry = if (j.str(j.get(pv, "expiry"))) |s| j.isoTime(s) else 0;
    p.multi = if (j.get(pv, "allow_multiselect")) |m| m == .bool and m.bool else false;
    if (j.get(pv, "results")) |r| if (r == .object) {
        p.known = true;
        p.finalized = if (j.get(r, "is_finalized")) |f| f == .bool and f.bool else false;
        for (j.array(j.get(r, "answer_counts"))) |cv| {
            const id: u32 = @intCast(std.math.clamp(j.int(j.get(cv, "id")) orelse 0, 0, std.math.maxInt(u32)));
            const a = p.find(id) orelse continue;
            a.count = @intCast(std.math.clamp(j.int(j.get(cv, "count")) orelse 0, 0, std.math.maxInt(u32)));
            a.me = if (j.get(cv, "me_voted")) |m| m == .bool and m.bool else false;
        }
    };
    const q = if (j.get(pv, "question")) |qv| j.str(j.get(qv, "text")) orelse "" else "";
    try p.setTexts(q, texts[0..p.n]);
    return p;
}

/// O cartão parado da enquete (o que aparece sem os dados dela: nas fixadas
/// do cache, numa encaminhada). Marcado com `poll` para a conversa trocar
/// pelo cartão de votar quando a enquete estiver no Store.
pub fn pollEmbed(p: *const polls.Poll) !types.Embed {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(alloc);
    for (p.slice()) |a| try text.print(alloc, "- {s} (**{d}**)\n", .{ a.text, a.count });
    var fb: [64]u8 = undefined;
    const title = try alloc.dupe(u8, p.question);
    errdefer alloc.free(title);
    const desc = try alloc.dupe(u8, std.mem.trimEnd(u8, text.items, "\n"));
    errdefer alloc.free(desc);
    const provider = try alloc.dupe(u8, i18n.tr("Enquete", "Poll"));
    errdefer alloc.free(provider);
    return .{
        .provider = provider,
        .title = title,
        .description = desc,
        .footer = try alloc.dupe(u8, i18n.plural(&fb, p.total(), "{d} voto", "{d} votos", "{d} vote", "{d} votes", .{p.total()})),
        .poll = true,
    };
}

// --- Testes ---------------------------------------------------------------------

fn body(p: MessageParams) ![]u8 {
    const a = std.testing.allocator;
    var b: std.ArrayList(u8) = .empty;
    errdefer b.deinit(a);
    try messageBody(&b, a, p);
    return b.toOwnedSlice(a);
}

fn expectBody(want: []const u8, p: MessageParams) !void {
    const got = try body(p);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(want, got);
    // Sempre JSON válido.
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, got, .{});
    parsed.deinit();
}

test "corpo: mensagem simples continua igual" {
    try expectBody("{\"content\":\"oi\",\"nonce\":\"5\",\"tts\":false}", .{ .content = "oi", .nonce = 5 });
}

test "corpo: o /tts vai com tts true" {
    try expectBody("{\"content\":\"oi\",\"nonce\":\"5\",\"tts\":true}", .{ .content = "oi", .nonce = 5, .opts = .{ .tts = true } });
}

test "corpo: resposta com e sem mencionar o autor" {
    try expectBody("{\"content\":\"oi\",\"nonce\":\"5\",\"tts\":false,\"message_reference\":{\"message_id\":\"9\"},\"allowed_mentions\":{\"parse\":[\"users\",\"roles\",\"everyone\"],\"replied_user\":true}}", .{ .content = "oi", .nonce = 5, .reply_to = 9 });
    try expectBody("{\"content\":\"oi\",\"nonce\":\"5\",\"tts\":false,\"message_reference\":{\"message_id\":\"9\"},\"allowed_mentions\":{\"parse\":[\"users\",\"roles\",\"everyone\"],\"replied_user\":false}}", .{ .content = "oi", .nonce = 5, .reply_to = 9, .opts = .{ .ping_reply = false } });
    // A agendada: a resposta vai mesmo se a original sumiu.
    try expectBody("{\"content\":\"oi\",\"nonce\":\"5\",\"tts\":false,\"message_reference\":{\"message_id\":\"9\",\"fail_if_not_exists\":false},\"allowed_mentions\":{\"parse\":[\"users\",\"roles\",\"everyone\"],\"replied_user\":true}}", .{ .content = "oi", .nonce = 5, .reply_to = 9, .opts = .{ .reply_soft = true } });
    try expectBody("{\"content\":\"oi\",\"nonce\":\"5\",\"tts\":false}", .{ .content = "oi", .nonce = 5, .opts = .{ .reply_soft = true } });
}

test "corpo: silenciosa, sem prévias e sem menções" {
    try expectBody("{\"content\":\"a\",\"nonce\":\"1\",\"tts\":false,\"flags\":4096}", .{ .content = "a", .nonce = 1, .opts = .{ .silent = true } });
    try expectBody("{\"content\":\"a\",\"nonce\":\"1\",\"tts\":false,\"flags\":4}", .{ .content = "a", .nonce = 1, .opts = .{ .no_embeds = true } });
    try expectBody("{\"content\":\"a\",\"nonce\":\"1\",\"tts\":false,\"flags\":4100,\"message_reference\":{\"message_id\":\"9\"},\"allowed_mentions\":{\"parse\":[],\"replied_user\":false}}", .{ .content = "a", .nonce = 1, .reply_to = 9, .opts = .{ .silent = true, .no_embeds = true, .no_pings = true } });
    // Sem responder, "não mencionar ninguém" também vale.
    try expectBody("{\"content\":\"@ana\",\"nonce\":\"1\",\"tts\":false,\"allowed_mentions\":{\"parse\":[],\"replied_user\":false}}", .{ .content = "@ana", .nonce = 1, .opts = .{ .no_pings = true } });
}

test "corpo: anexos com spoiler e texto alternativo" {
    const alt = "um gato \"laranja\"\nno sofá";
    try expectBody("{\"content\":\"\",\"nonce\":\"2\",\"tts\":false,\"attachments\":[{\"id\":0,\"filename\":\"SPOILER_gato.png\",\"is_spoiler\":true,\"description\":\"um gato \\\"laranja\\\"\\nno sofá\"},{\"id\":1,\"filename\":\"notas.txt\"}]}", .{
        .content = "",
        .nonce = 2,
        .names = &.{ "gato.png", "notas.txt" },
        .files = &.{.{ .spoiler = true, .alt = alt }},
    });
    // Já com o prefixo: não repete.
    var nb: [64]u8 = undefined;
    try std.testing.expectEqualStrings("SPOILER_x.png", uploadName(&nb, "SPOILER_x.png", true));
    try std.testing.expectEqualStrings("x.png", uploadName(&nb, "x.png", false));
}

test "mensagem de voz: o lugar do arquivo, o endereço e o corpo" {
    var sb: [256]u8 = undefined;
    try std.testing.expectEqualStrings("{\"files\":[{\"filename\":\"voice-message.ogg\",\"file_size\":48213,\"id\":\"0\",\"is_clip\":false,\"original_content_type\":\"audio/ogg\"}]}", voiceSlotBody(&sb, 48213));
    const gpa = std.testing.allocator;
    const resp = try std.json.parseFromSlice(Value, gpa, "{\"attachments\":[{\"id\":0,\"upload_url\":\"https://discord-attachments-uploads-prd.storage.googleapis.com/abc/voice-message.ogg?upload_id=x\",\"upload_filename\":\"abc/voice-message.ogg\"}]}", .{});
    defer resp.deinit();
    const slot = uploadSlot(resp.value).?;
    try std.testing.expectEqualStrings("abc/voice-message.ogg", slot.name);
    try std.testing.expect(uploadUrlOk(slot.url, false));
    // Outro host, HTTP, usuário no endereço ou porta: não sobe.
    try std.testing.expect(!uploadUrlOk("http://discord-attachments-uploads-prd.storage.googleapis.com/a", false));
    try std.testing.expect(!uploadUrlOk("https://discord-attachments-uploads-prd.storage.googleapis.com.evil.example/a", false));
    try std.testing.expect(!uploadUrlOk("https://discord-attachments-uploads-prd.storage.googleapis.com:8443/a", false));
    try std.testing.expect(!uploadUrlOk("https://evil.example/discord-attachments-uploads-prd.storage.googleapis.com/a", false));
    try std.testing.expect(!uploadUrlOk("http://127.0.0.1:9000/up", false));
    try std.testing.expect(uploadUrlOk("http://127.0.0.1:9000/up", true));
    const two = try std.json.parseFromSlice(Value, gpa, "{\"attachments\":[{\"upload_url\":\"x\",\"upload_filename\":\"a\"},{\"upload_url\":\"y\",\"upload_filename\":\"b\"}]}", .{});
    defer two.deinit();
    try std.testing.expect(uploadSlot(two.value) == null);

    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(gpa);
    try voiceBody(&b, gpa, .{ .nonce = 7, .uploaded = "abc/voice-message.ogg", .ms = 2345, .wave = &.{ 0, 128, 255 } });
    try std.testing.expectEqualStrings("{\"content\":\"\",\"nonce\":\"7\",\"tts\":false,\"flags\":8192,\"attachments\":[{\"id\":\"0\",\"filename\":\"voice-message.ogg\",\"uploaded_filename\":\"abc/voice-message.ogg\",\"duration_secs\":2.34,\"waveform\":\"AID/\"}]}", b.items);
    // Silenciosa e respondendo: as flags somam e a referência vai junto; JSON válido.
    b.clearRetainingCapacity();
    const big: [300]u8 = @splat(9);
    try voiceBody(&b, gpa, .{ .nonce = 8, .uploaded = "x", .ms = 61_005, .wave = &big, .reply_to = 99, .opts = .{ .silent = true } });
    const parsed = try std.json.parseFromSlice(Value, gpa, b.items, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(i64, 8192 | 4096), j.int(j.get(parsed.value, "flags")).?);
    try std.testing.expectEqual(@as(?Id, 99), j.id(j.get(j.get(parsed.value, "message_reference").?, "message_id")));
    const att = j.array(j.get(parsed.value, "attachments"))[0];
    try std.testing.expectEqual(@as(f64, 61.0), j.get(att, "duration_secs").?.float);
    // A forma de onda volta pelo leitor do app: no máximo 256 bytes.
    var bars: [types.wave_bars]u8 = undefined;
    try std.testing.expect(@import("../core/media_flags.zig").waveBars(j.str(j.get(att, "waveform")).?, &bars));
    try std.testing.expectEqual(@as(usize, std.base64.standard.Encoder.calcSize(256)), j.str(j.get(att, "waveform")).?.len);
}

test "arquivos: os lugares de todos num pedido só, a resposta e o corpo da mensagem" {
    const gpa = std.testing.allocator;
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(gpa);
    try slotsBody(&b, gpa, &.{ .{ .name = "gato.png", .size = 1234, .spoiler = true }, .{ .name = "notas \"x\".bin", .size = 7 } });
    try std.testing.expectEqualStrings("{\"files\":[{\"filename\":\"SPOILER_gato.png\",\"file_size\":1234,\"id\":\"0\",\"is_clip\":false,\"original_content_type\":\"image/png\"},{\"filename\":\"notas \\\"x\\\".bin\",\"file_size\":7,\"id\":\"1\",\"is_clip\":false}]}", b.items);
    const parsed = try std.json.parseFromSlice(Value, gpa, b.items, .{});
    parsed.deinit();
    try std.testing.expectEqualStrings("video/mp4", contentType("CLIP.MP4").?);
    try std.testing.expect(contentType("semextensao") == null);

    // A resposta fora de ordem volta na ordem dos arquivos, pelo `id`.
    const resp = try std.json.parseFromSlice(Value, gpa, "{\"attachments\":[{\"id\":\"1\",\"upload_url\":\"https://u/b\",\"upload_filename\":\"y/notas.bin\"},{\"id\":0,\"upload_url\":\"https://u/a\",\"upload_filename\":\"x/SPOILER_gato.png\"}]}", .{});
    defer resp.deinit();
    var slots: [2]UploadSlot = undefined;
    try std.testing.expect(uploadSlots(resp.value, &slots));
    try std.testing.expectEqualStrings("x/SPOILER_gato.png", slots[0].name);
    try std.testing.expectEqualStrings("y/notas.bin", slots[1].name);
    // Sem `id`: pela posição. Faltando, repetido, fora da lista ou com nome torto: não sobe.
    const sem_id = try std.json.parseFromSlice(Value, gpa, "{\"attachments\":[{\"upload_url\":\"u\",\"upload_filename\":\"a\"},{\"upload_url\":\"v\",\"upload_filename\":\"b\"}]}", .{});
    defer sem_id.deinit();
    try std.testing.expect(uploadSlots(sem_id.value, &slots));
    try std.testing.expectEqualStrings("b", slots[1].name);
    for ([_][]const u8{
        "{\"attachments\":[{\"id\":\"0\",\"upload_url\":\"u\",\"upload_filename\":\"a\"}]}",
        "{\"attachments\":[{\"id\":\"0\",\"upload_url\":\"u\",\"upload_filename\":\"a\"},{\"id\":\"0\",\"upload_url\":\"v\",\"upload_filename\":\"b\"}]}",
        "{\"attachments\":[{\"id\":\"0\",\"upload_url\":\"u\",\"upload_filename\":\"a\"},{\"id\":\"5\",\"upload_url\":\"v\",\"upload_filename\":\"b\"}]}",
        "{\"attachments\":[{\"id\":\"0\",\"upload_url\":\"u\",\"upload_filename\":\"a\"},{\"id\":\"1\",\"upload_url\":\"v\",\"upload_filename\":\"b\\n\"}]}",
        "{\"attachments\":[{\"id\":\"0\",\"upload_url\":\"u\",\"upload_filename\":\"a\"},{\"id\":-1,\"upload_url\":\"v\",\"upload_filename\":\"b\"}]}",
        "{}",
    }) |src| {
        const bad = try std.json.parseFromSlice(Value, gpa, src, .{});
        defer bad.deinit();
        try std.testing.expect(!uploadSlots(bad.value, &slots));
    }

    // A mensagem aponta para o que subiu, com o spoiler e o texto alternativo de antes.
    try expectBody("{\"content\":\"oi\",\"nonce\":\"2\",\"tts\":false,\"attachments\":[{\"id\":\"0\",\"filename\":\"SPOILER_gato.png\",\"uploaded_filename\":\"x/SPOILER_gato.png\",\"is_spoiler\":true,\"description\":\"um gato\"},{\"id\":\"1\",\"filename\":\"notas.bin\",\"uploaded_filename\":\"y/notas.bin\"}]}", .{
        .content = "oi",
        .nonce = 2,
        .names = &.{ "gato.png", "notas.bin" },
        .files = &.{.{ .spoiler = true, .alt = "um gato" }},
        .uploaded = &.{ "x/SPOILER_gato.png", "y/notas.bin" },
    });
    var db: [96]u8 = undefined;
    try std.testing.expectEqualStrings("demo-upload/0/SPOILER_gato.png", demoUploaded(&db, 0, "gato.png", true));
}

test "arquivos: apagar o que subiu e não foi usado" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/attachments/87e49c99-43f8/cat.png", deleteUploadPath(&buf, "87e49c99-43f8/cat.png").?);
    // Espaço, acento e o resto vão codificados; a barra entre os pedaços fica.
    try std.testing.expectEqualStrings("/attachments/abc/meu%20gato%C3%A9%3F.png", deleteUploadPath(&buf, "abc/meu gatoé?.png").?);
    // Nada de subir de pasta, pedaço vazio ou nome vazio.
    try std.testing.expect(deleteUploadPath(&buf, "abc/../x") == null);
    try std.testing.expect(deleteUploadPath(&buf, "abc//x") == null);
    try std.testing.expect(deleteUploadPath(&buf, "") == null);
    var tiny: [16]u8 = undefined;
    try std.testing.expect(deleteUploadPath(&tiny, "um-nome-bem-comprido/arquivo.png") == null);
}

test "corpo: o áudio gravado sem permissão de mensagem de voz vai como um anexo comum" {
    // Sozinho, sem texto: só o arquivo, sem `flags`, `duration_secs` nem `waveform`.
    try expectBody("{\"content\":\"\",\"nonce\":\"3\",\"tts\":false,\"attachments\":[{\"id\":0,\"filename\":\"audio-2026-11-17-1432.ogg\"}]}", .{
        .content = "",
        .nonce = 3,
        .names = &.{"audio-2026-11-17-1432.ogg"},
    });
    // Respondendo: a referência e as menções como numa mensagem de texto.
    try expectBody("{\"content\":\"\",\"nonce\":\"4\",\"tts\":false,\"message_reference\":{\"message_id\":\"9\"},\"allowed_mentions\":{\"parse\":[\"users\",\"roles\",\"everyone\"],\"replied_user\":true},\"attachments\":[{\"id\":0,\"filename\":\"audio-2026-11-17-1432.ogg\"}]}", .{
        .content = "",
        .nonce = 4,
        .reply_to = 9,
        .names = &.{"audio-2026-11-17-1432.ogg"},
    });
    // A parte do arquivo vai como audio/ogg; o resto fica com o tipo do curl.
    try std.testing.expectEqualStrings("audio/ogg", partType("audio-2026-11-17-1432.ogg").?);
    try std.testing.expectEqualStrings("audio/ogg", partType("Nota.OGG").?);
    try std.testing.expectEqualStrings("audio/ogg", partType("x.opus").?);
    try std.testing.expect(partType("gato.png") == null);
    try std.testing.expect(partType("ogg") == null);
}

test "corpo: texto alternativo longo é cortado em 1024 caracteres" {
    const long: [1500]u8 = @splat('a');
    const got = try body(.{ .content = "", .nonce = 1, .names = &.{"a.png"}, .files = &.{.{ .alt = &long }} });
    defer std.testing.allocator.free(got);
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, got, .{});
    defer parsed.deinit();
    const d = j.str(j.get(j.array(j.get(parsed.value, "attachments"))[0], "description")).?;
    try std.testing.expectEqual(@as(usize, 1024), d.len);
}

test "criar enquete: o corpo da mensagem" {
    const gpa = std.testing.allocator;
    const dr = try polls.dupeDraft(gpa, "Qual \"sabor\"?", &.{ "calabresa", "", "4 queijos\n" }, 72, false);
    defer polls.freeDraft(gpa, dr);
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(gpa);
    try pollBody(&b, gpa, dr, 77);
    try std.testing.expectEqualStrings("{\"content\":\"\",\"nonce\":\"77\",\"tts\":false,\"flags\":0,\"poll\":{\"question\":{\"text\":\"Qual \\\"sabor\\\"?\"},\"answers\":[{\"poll_media\":{\"text\":\"calabresa\"}},{\"poll_media\":{\"text\":\"4 queijos\"}}],\"allow_multiselect\":false,\"duration\":72,\"layout_type\":1}}", b.items);
    // Com emoji: Unicode pelo nome, personalizado pelo ID.
    const com = try polls.dupeDraftEmojis(gpa, "q", &.{ "a", "b", "c" }, &.{ types.Reaction.init("🍕"), types.Reaction.initCustom("gnu", 77, false) }, 1, false);
    defer polls.freeDraft(gpa, com);
    b.clearRetainingCapacity();
    try pollBody(&b, gpa, com, 1);
    try std.testing.expect(std.mem.indexOf(u8, b.items, "{\"poll_media\":{\"text\":\"a\",\"emoji\":{\"name\":\"🍕\"}}}") != null);
    try std.testing.expect(std.mem.indexOf(u8, b.items, "{\"poll_media\":{\"text\":\"b\",\"emoji\":{\"id\":\"77\",\"name\":\"gnu\"}}}") != null);
    try std.testing.expect(std.mem.indexOf(u8, b.items, "{\"poll_media\":{\"text\":\"c\"}}") != null);
    // JSON válido, com as dez opções e várias escolhas.
    const ten: [10][]const u8 = @splat("ok");
    const multi = try polls.dupeDraft(gpa, "q", &ten, 1, true);
    defer polls.freeDraft(gpa, multi);
    b.clearRetainingCapacity();
    try pollBody(&b, gpa, multi, 1);
    const parsed = try std.json.parseFromSlice(Value, gpa, b.items, .{});
    defer parsed.deinit();
    const poll = j.get(parsed.value, "poll").?;
    try std.testing.expectEqual(@as(usize, 10), j.array(j.get(poll, "answers")).len);
    try std.testing.expect(j.get(poll, "allow_multiselect").?.bool);
    try std.testing.expectEqual(@as(i64, 1), j.int(j.get(poll, "duration")).?);
    var pb: [96]u8 = undefined;
    try std.testing.expectEqualStrings("/channels/5/polls/9/expire", pollExpirePath(&pb, 5, 9));
}

test "canal de anúncios: publicar e seguir" {
    var b: [96]u8 = undefined;
    try std.testing.expectEqualStrings("/channels/5/messages/9/crosspost", crosspostPath(&b, 5, 9));
    try std.testing.expectEqualStrings("/channels/5/followers", followPath(&b, 5));
    try std.testing.expectEqualStrings("{\"webhook_channel_id\":\"1234567890123456789\"}", followBody(&b, 1234567890123456789));
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, "{\"id\":\"9\",\"flags\":1}", .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(?u32, types.msg_flag_crossposted), flagsOf(parsed.value));
    const none = try std.json.parseFromSlice(Value, std.testing.allocator, "{\"id\":\"9\"}", .{});
    defer none.deinit();
    try std.testing.expectEqual(@as(?u32, null), flagsOf(none.value));
}

test "voto na enquete" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("{\"answer_ids\":[1,3]}", pollVoteBody(&buf, &.{ 1, 3 }));
    try std.testing.expectEqualStrings("{\"answer_ids\":[]}", pollVoteBody(&buf, &.{}));
}

test "caminhos das listas sob demanda" {
    var buf: [320]u8 = undefined;
    try std.testing.expectEqualStrings("/channels/7/messages/pins?limit=50", pinsPath(&buf, 7, ""));
    try std.testing.expectEqualStrings("/channels/7/messages/pins?limit=50&before=2026-11-02T23%3A41%3A12.345000%2B00%3A00", pinsPath(&buf, 7, "2026-11-02T23:41:12.345000+00:00"));
    const thumbs = types.Reaction.init("👍");
    try std.testing.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%91%8D?limit=25&type=0", reactorsPath(&buf, 1, 2, &thumbs, false, 0));
    const custom = types.Reaction.initCustom("larper", 900101, false);
    try std.testing.expectEqualStrings("/channels/1/messages/2/reactions/larper:900101?limit=25&type=1&after=55", reactorsPath(&buf, 1, 2, &custom, true, 55));
    try std.testing.expectEqualStrings("/channels/1/polls/2/answers/3?limit=25", votersPath(&buf, 1, 2, 3, 0));
    try std.testing.expectEqualStrings("/channels/1/polls/2/answers/3?limit=25&after=99", votersPath(&buf, 1, 2, 3, 99));
}

test "leitura da enquete e do cartão parado" {
    const json =
        \\{"question":{"text":"qual editor?"},"allow_multiselect":true,"expiry":"2026-11-08T12:00:00.000000+00:00",
        \\ "answers":[{"answer_id":1,"poll_media":{"text":"vim","emoji":{"id":null,"name":"📝"}}},
        \\            {"answer_id":2,"poll_media":{"text":"emacs","emoji":{"id":"77","name":"gnu","animated":true}}},
        \\            {"answer_id":3,"poll_media":{"text":"helix"}}],
        \\ "results":{"is_finalized":false,"answer_counts":[{"id":1,"count":4,"me_voted":true},{"id":3,"count":1,"me_voted":false}]}}
    ;
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    const p = try parsePoll(parsed.value);
    defer polls.destroy(p);
    try std.testing.expectEqualStrings("qual editor?", p.question);
    try std.testing.expectEqual(@as(u8, 3), p.n);
    try std.testing.expect(p.multi and p.known and !p.finalized);
    try std.testing.expectEqual(j.isoTime("2026-11-08T12:00:00.000000+00:00"), p.expiry);
    try std.testing.expectEqualStrings("📝", p.answers[0].emoji.text());
    try std.testing.expectEqual(@as(Id, 77), p.answers[1].emoji.custom);
    try std.testing.expect(p.answers[1].emoji.animated);
    try std.testing.expectEqual(@as(u32, 4), p.answers[0].count);
    try std.testing.expect(p.answers[0].me and !p.answers[2].me);
    try std.testing.expectEqual(@as(u32, 0), p.answers[1].count);
    const e = try pollEmbed(p);
    defer types.freeEmbed(alloc, e);
    try std.testing.expect(e.poll);
    try std.testing.expectEqualStrings("- vim (**4**)\n- emacs (**0**)\n- helix (**1**)", e.description);
}

test "enquete sem resultados: votos desconhecidos" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, "{\"question\":{\"text\":\"?\"},\"answers\":[{\"answer_id\":1,\"poll_media\":{\"text\":\"a\"}}]}", .{});
    defer parsed.deinit();
    const p = try parsePoll(parsed.value);
    defer polls.destroy(p);
    try std.testing.expect(!p.known and p.expiry == 0 and !p.multi);
}

test "página de fixadas" {
    const json =
        \\{"items":[{"pinned_at":"2026-11-01T10:00:00+00:00","message":{"id":"1"}},
        \\          {"pinned_at":"2026-10-01T10:00:00.5+00:00","message":{"id":"2"}}],"has_more":true}
    ;
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    const pg = pinsPageOf(parsed.value);
    try std.testing.expectEqual(@as(usize, 2), pg.items.len);
    try std.testing.expect(pg.more);
    try std.testing.expectEqualStrings("2026-10-01T10:00:00.5+00:00", pg.cursor.slice());
    const old = try std.json.parseFromSlice(Value, std.testing.allocator, "[{\"id\":\"1\"}]", .{});
    defer old.deinit();
    try std.testing.expect(!pinsPageOf(old.value).more);
}

test "super reações e listas de pessoas" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, "{\"count\":5,\"count_details\":{\"burst\":2,\"normal\":3}}", .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(u16, 2), burstCount(parsed.value));
    const v = try std.json.parseFromSlice(Value, std.testing.allocator, "{\"users\":[{\"id\":\"1\"},{\"id\":\"2\"}]}", .{});
    defer v.deinit();
    try std.testing.expectEqual(@as(usize, 2), peopleItems(v.value, true).len);
    try std.testing.expectEqual(@as(usize, 0), peopleItems(v.value, false).len);
}
