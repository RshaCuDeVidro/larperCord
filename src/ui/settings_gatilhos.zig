//! Configurações → Notificações → Gatilhos (core/gatilhos.zig): a lista de regras, em
//! ordem (a primeira que bate é a que avisa), com o editor de cada uma (quando, quem, onde
//! e o que fazer), o Testar, e as listas "Pessoas que sempre notificam" e "Não tocar
//! chamadas de". Quem monta os fatos e faz o que a regra pede é app_gatilhos.zig.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const fuzzy = @import("fuzzy.zig");
const dropdown = @import("dropdown.zig");
const g = @import("../core/gatilhos.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

const base_id: usize = 0x6B000;

/// A regra aberta no editor.
var editando: ?usize = null;
/// De qual regra são os textos das caixas (abrir outra recarrega).
var carregada: ?usize = null;
/// A página rola até o editor no próximo quadro (regra nova, "Criar gatilho…").
var rolar = false;
var nome_buf: [65]u8 = @splat(0);
var texto_buf: [201]u8 = @splat(0);
var jogo_buf: [65]u8 = @splat(0);
var comando_buf: [256]u8 = @splat(0);
var busca_quem: [64]u8 = @splat(0);
var busca_onde: [64]u8 = @splat(0);
var busca_sempre: [64]u8 = @splat(0);
var busca_toque: [64]u8 = @splat(0);

/// O nome da condição (no editor, no resumo e no título do aviso de uma regra sem nome).
pub fn nomeDaCondicao(q: g.Quando) []const u8 {
    return switch (q) {
        .mensagem => i18n.tr("Uma mensagem chegar", "A message arrives"),
        .juntos => i18n.tr("Pessoas juntas numa call", "People together in a call"),
        .lotou => i18n.tr("Muita gente num canal de voz", "Many people in a voice channel"),
        .vaga => i18n.tr("Abrir vaga num canal cheio", "A slot opens in a full channel"),
        .live => i18n.tr("Alguém começar uma transmissão", "Someone starts a Go Live"),
        .online => i18n.tr("Um amigo ficar online", "A friend comes online"),
        .jogando => i18n.tr("Amigos jogando o mesmo jogo", "Friends playing the same game"),
        .reacao => i18n.tr("Reagirem à sua mensagem", "Someone reacts to your message"),
    };
}

fn nomeDaAcao(i: usize) []const u8 {
    return switch (i) {
        0 => i18n.tr("Notificação", "Notification"),
        1 => i18n.tr("Aviso no app", "In-app notice"),
        2 => i18n.tr("Som", "Sound"),
        3 => i18n.tr("Mascote", "Mascot"),
        4 => i18n.tr("Abrir o canal", "Open the channel"),
        5 => i18n.tr("Piscar a janela", "Flash the window"),
        else => i18n.tr("Comando", "Command"),
    };
}

/// "Criar gatilho…" no menu de alguém ou de um canal: uma regra nova já com a pessoa (ou o
/// canal), aberta no editor em Configurações → Notificações. De alguém: "ficou online"; de
/// um canal de voz: "muita gente nele"; de um canal com conversa: "uma mensagem chegar".
pub fn criarDe(ctx: *d.Ctx, pessoa: Id, canal: Id) void {
    const st = ctx.st;
    const l = &st.gatilhos;
    const voz = if (ctx.store.channel(canal)) |cs| cs.info.kind == .voice else false;
    var r: g.Regra = .{ .quando = if (pessoa != 0) .online else if (voz) .lotou else .mensagem };
    if (pessoa != 0) _ = r.porPessoa(pessoa);
    r.canal = canal;
    const i = l.nova(st.gpa, r) orelse {
        st.showToast(ctx.now_ms, true, "a lista de gatilhos está cheia ({d} no máximo)", "the trigger list is full ({d} at most)", .{g.max_regras});
        return;
    };
    abrir(i);
    st.settings.open = true;
    st.settings.page = .notificacoes;
}

fn abrir(i: usize) void {
    editando = i;
    carregada = null;
    rolar = true;
}

// --- A seção ----------------------------------------------------------------------

pub fn secao(p: anytype) void {
    const ctx = p.ctx;
    const st = ctx.st;
    const l = &st.gatilhos;
    const s = &st.settings;
    p.heading(i18n.tr("Gatilhos", "Triggers"));
    p.note(i18n.tr("Regras que só avisam você, aqui no computador, quando algo acontece: alguém falou uma palavra, duas pessoas entraram juntas numa call, um canal cheio abriu vaga, um amigo começou uma transmissão. A primeira regra ligada que bate é a que avisa.", "Rules that only alert you, here on this computer, when something happens: someone said a word, two people joined a call together, a full channel has a free slot, a friend started a Go Live. The first enabled rule that matches is the one that alerts."));
    p.note(i18n.tr("Um gatilho nunca faz nada na sua conta (entrar numa call, mandar mensagem, reagir): isso é coisa de self-bot, e o Discord bane contas por isso.", "A trigger never does anything on your account (joining a call, sending a message, reacting): that's self-bot behavior, and Discord bans accounts for it."));
    p.toggle(i18n.tr("Ligar os gatilhos", "Enable triggers"), i18n.tr("Desligado, nenhuma regra é olhada.", "Off: no rule is checked."), &s.triggers);
    if (editando) |e| if (e >= l.regras.items.len) {
        editando = null;
    };
    var acao: ?struct { i: usize, k: Botao } = null;
    for (l.regras.items, 0..) |*r, i| {
        if (linha(p, r, i, l.regras.items.len)) |k| acao = .{ .i = i, .k = k };
        if (editando == i) editor(p, r, i);
    }
    if (l.regras.items.len == 0) p.note(i18n.tr("Nenhuma regra ainda.", "No rules yet."));
    if (acao) |a| switch (a.k) {
        .subir, .descer => {
            const novo = l.mover(a.i, if (a.k == .subir) -1 else 1);
            if (editando == a.i) editando = novo else if (editando == novo) editando = a.i;
        },
        .apagar => {
            l.tirar(st.gpa, a.i);
            if (editando) |e| {
                if (e == a.i) editando = null else if (e > a.i) editando = e - 1;
            }
            carregada = null;
        },
    };
    if (p.button(i18n.tr("Nova regra", "New rule"), false)) {
        if (l.nova(st.gpa, .{})) |i| abrir(i) else st.showToast(ctx.now_ms, true, "a lista de gatilhos está cheia ({d} no máximo)", "the trigger list is full ({d} at most)", .{g.max_regras});
    }
    p.toggle(i18n.tr("Comandos nos gatilhos", "Commands in triggers"), i18n.tr("Deixa uma regra rodar um programa deste computador quando dispara (o programa e os argumentos, sem shell; {titulo} e {texto} viram o texto do aviso). Só ligue se souber o que o comando faz.", "Lets a rule run a program on this computer when it fires (the program and its arguments, no shell; {title} and {text} become the notice's text). Only turn this on if you know what the command does."), &s.trigger_commands);

    p.divider();
    p.heading(i18n.tr("Pessoas que sempre notificam", "People who always notify"));
    p.note(i18n.tr("As mensagens diretas e as menções delas notificam e tocam mesmo no Não perturbe e com a conversa ou o servidor silenciados (as mandadas com @silent continuam quietas). Também pelo botão direito na pessoa.", "Their direct messages and mentions notify and play a sound even in Do Not Disturb and with the conversation or server muted (messages sent with @silent stay quiet). Also from right-clicking the person."));
    pessoas(p, .sempre);
    p.heading(i18n.tr("Não tocar chamadas de", "Don't ring for calls from"));
    p.note(i18n.tr("Uma chamada dessas pessoas não toca, não aparece por cima de tudo e não vira notificação; a call continua na conversa, para entrar se quiser.", "A call from these people doesn't ring, doesn't pop up over everything and doesn't become a notification; the call stays in the conversation, to join if you want."));
    pessoas(p, .sem_toque);
}

const Botao = enum { subir, descer, apagar };

/// A linha de uma regra: o interruptor, o nome e o resumo, e os botões.
fn linha(p: anytype, r: *g.Regra, i: usize, total: usize) ?Botao {
    const ctx = p.ctx;
    const l = &ctx.st.gatilhos;
    const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 56 };
    const aberta = editando == i;
    d.rect(p.dl, row, if (aberta) ctx.col(.selected) else ctx.col(.rail).alpha(0.5), ctx.th.radius);
    // Interruptor.
    const sw: d.Rect = .{ .x = row.x + 10, .y = row.y + 16, .w = 40, .h = 24 };
    const sh = d.hit(ctx, base_id + i * 16, sw);
    qa.mark(sw, "gatilho-ligado:{d}", .{i});
    if (sh.clicked) {
        r.ligada = !r.ligada;
        l.save = true;
    }
    const on = anim.to(anim.id("gatilho-sw", i), if (r.ligada) 1 else 0, 22);
    d.rect(p.dl, sw, ctx.col(.faint).mix(ctx.col(.accent), on), 12);
    d.circle(p.dl, sw.x + 12 + on * 16, sw.y + 12, 9, d.Rgba.white);
    // Os botões, da direita para a esquerda.
    var x = row.right() - 8;
    var clicou: ?Botao = null;
    const bot = struct {
        fn f(pp: anytype, xx: *f32, y: f32, id: usize, label: []const u8, comptime mark: []const u8, idx: usize, danger: bool) bool {
            const cx = pp.ctx;
            const bw = d.width(pp.font(.semibold), 13, label) + 20;
            xx.* -= bw;
            const br: d.Rect = .{ .x = xx.*, .y = y, .w = bw, .h = 30 };
            xx.* -= 6;
            const hb = d.hit(cx, id, br);
            qa.mark(br, mark ++ ":{d}", .{idx});
            d.rect(pp.dl, br, (if (danger and hb.hovered) cx.col(.danger) else cx.col(.elevated)).mix(cx.col(.text), if (hb.hovered and !danger) @as(f32, 0.06) else 0), cx.th.radius);
            d.border(pp.dl, br, cx.col(.border), cx.th.radius, 1);
            d.text(pp.dl, pp.font(.semibold), 13, br.x + 10, d.centerY(br, 13), if (danger and hb.hovered) d.Rgba.white else cx.col(.text), label);
            return hb.clicked;
        }
    }.f;
    const by = row.y + 13;
    if (bot(p, &x, by, base_id + i * 16 + 1, i18n.tr("Apagar", "Delete"), "gatilho-apagar", i, true)) clicou = .apagar;
    if (bot(p, &x, by, base_id + i * 16 + 2, if (aberta) i18n.tr("Fechar", "Close") else i18n.tr("Editar", "Edit"), "gatilho-editar", i, false)) {
        if (aberta) editando = null else abrir(i);
        rolar = false;
    }
    if (bot(p, &x, by, base_id + i * 16 + 3, i18n.tr("Testar", "Test"), "gatilho-testar", i, false)) ctx.act(.{ .gatilho_teste = i });
    // Subir e descer: setinhas.
    const setas = [_]struct { b: Botao, ok: bool }{ .{ .b = .descer, .ok = i + 1 < total }, .{ .b = .subir, .ok = i > 0 } };
    for (setas, 0..) |st_, k| {
        x -= 28;
        const ar: d.Rect = .{ .x = x, .y = by, .w = 26, .h = 30 };
        x -= 2;
        const hb = d.hit(ctx, base_id + i * 16 + 4 + k, ar);
        qa.mark(ar, "gatilho-{s}:{d}", .{ if (st_.b == .subir) "subir" else "descer", i });
        if (hb.hovered and st_.ok) d.rect(p.dl, ar, ctx.col(.hover), ctx.th.radius);
        icons.chevron(p.dl, ar.x + 13, ar.y + 15, (if (st_.ok) ctx.col(.muted) else ctx.col(.faint).alpha(0.4)).u(), if (st_.b == .subir) 0 else 1);
        d.tip(ctx, ar, if (st_.b == .subir) i18n.tr("Subir (vem antes)", "Move up (checked first)") else i18n.tr("Descer", "Move down"), hb.hovered);
        if (hb.clicked and st_.ok) clicou = st_.b;
    }
    // O nome e o resumo, no espaço que sobrou.
    const tx = sw.right() + 12;
    const tw = @max(x - tx - 8, 20);
    const nome = if (r.nome.len > 0) r.nome.slice() else nomeDaCondicao(r.quando);
    const fade: f32 = if (r.ligada) 1 else 0.55;
    _ = d.textClipped(p.dl, p.font(.semibold), 15, tx, row.y + 9, ctx.col(.text).alpha(fade), nome, tw);
    var rb: [400]u8 = undefined;
    _ = d.textClipped(p.dl, p.font(.regular), 12.5, tx, row.y + 31, if (r.regex_ruim) ctx.col(.danger) else ctx.col(.muted).alpha(fade), resumo(ctx, &rb, r), tw);
    p.markText(.{ .x = tx, .y = row.y + 9, .w = tw, .h = 40 });
    p.y += row.h + 6;
    return clicou;
}

/// "Kaio e Juan · Geral → Notificação, Som".
fn resumo(ctx: *d.Ctx, buf: []u8, r: *const g.Regra) []const u8 {
    var len: usize = 0;
    const put = struct {
        fn f(b: []u8, n: *usize, s: []const u8) void {
            var k = @min(s.len, b.len - n.*);
            while (k > 0 and k < s.len and (s[k] & 0xC0) == 0x80) k -= 1;
            @memcpy(b[n.*..][0..k], s[0..k]);
            n.* += k;
        }
    }.f;
    if (r.regex_ruim) {
        put(buf, &len, i18n.tr("A regex tem um erro: a regra não dispara.", "The regex has an error: the rule won't fire."));
        return buf[0..len];
    }
    put(buf, &len, nomeDaCondicao(r.quando));
    if (r.n_quem > 0) {
        put(buf, &len, " · ");
        for (r.pessoas(), 0..) |id, k| {
            if (k > 0) put(buf, &len, ", ");
            put(buf, &len, nomePessoa(ctx, id));
        }
    }
    if (r.canal != 0 or r.servidor != 0) {
        put(buf, &len, " · ");
        var lb: [160]u8 = undefined;
        put(buf, &len, nomeLugar(ctx, &lb, r.canal, r.servidor));
    }
    if (r.quando.temN()) {
        var nb: [16]u8 = undefined;
        put(buf, &len, std.fmt.bufPrint(&nb, " · {d}+", .{r.n}) catch "");
    }
    if (r.quando == .mensagem and r.texto.len > 0) {
        put(buf, &len, " · “");
        put(buf, &len, r.texto.slice());
        put(buf, &len, "”");
    }
    put(buf, &len, " → ");
    if (r.acoes.nenhuma()) put(buf, &len, i18n.tr("nada", "nothing"));
    const bits: u8 = @bitCast(r.acoes);
    var primeira = true;
    for (0..7) |k| if (bits & (@as(u8, 1) << @intCast(k)) != 0) {
        if (!primeira) put(buf, &len, ", ");
        primeira = false;
        put(buf, &len, nomeDaAcao(k));
    };
    return buf[0..len];
}

fn nomePessoa(ctx: *d.Ctx, id: Id) []const u8 {
    if (ctx.store.user(id)) |u| return u.name;
    return "?";
}

fn nomeLugar(ctx: *d.Ctx, buf: []u8, canal: Id, servidor: Id) []const u8 {
    if (canal != 0) {
        const cs = ctx.store.channel(canal) orelse return i18n.tr("canal que sumiu", "a channel that's gone");
        if (cs.info.guild == 0) return std.fmt.bufPrint(buf, "@{s}", .{cs.info.name}) catch cs.info.name;
        const gname = if (ctx.store.guild(cs.info.guild)) |gd| gd.name else "";
        const prefixo: []const u8 = if (cs.info.kind == .voice) "🔊 " else "#";
        return std.fmt.bufPrint(buf, "{s}{s} ({s})", .{ prefixo, cs.info.name, gname }) catch cs.info.name;
    }
    if (servidor != 0) return if (ctx.store.guild(servidor)) |gd| gd.name else i18n.tr("servidor que sumiu", "a server that's gone");
    return i18n.tr("Qualquer lugar", "Anywhere");
}

// --- O editor -----------------------------------------------------------------------

fn carregar(r: *const g.Regra, i: usize) void {
    carregada = i;
    copiarZ(&nome_buf, r.nome.slice());
    copiarZ(&texto_buf, r.texto.slice());
    copiarZ(&jogo_buf, r.jogo.slice());
    copiarZ(&comando_buf, r.comando.slice());
    @memset(&busca_quem, 0);
    @memset(&busca_onde, 0);
}

fn copiarZ(buf: []u8, s: []const u8) void {
    @memset(buf, 0);
    var k = @min(s.len, buf.len - 1);
    while (k > 0 and k < s.len and (s[k] & 0xC0) == 0x80) k -= 1;
    @memcpy(buf[0..k], s[0..k]);
}

/// O que vai para o arquivo, para saber se algo mudou no quadro.
fn assinatura(r: *const g.Regra) u64 {
    var h = std.hash.Wyhash.init(7);
    h.update(r.nome.slice());
    h.update(r.texto.slice());
    h.update(r.jogo.slice());
    h.update(r.comando.slice());
    h.update(std.mem.sliceAsBytes(r.pessoas()));
    const nums = [_]u64{ @backingInt(r.quando), r.canal, r.servidor, @intFromBool(r.regex), @backingInt(r.mencao), r.n, @as(u8, @bitCast(r.acoes)), r.espera_s, @intFromBool(r.fora), @intFromBool(r.ligada) };
    h.update(std.mem.sliceAsBytes(&nums));
    return h.final();
}

fn editor(p: anytype, r: *g.Regra, i: usize) void {
    const ctx = p.ctx;
    const st = ctx.st;
    if (carregada != i) carregar(r, i);
    const antes = assinatura(r);
    const regex_antes = .{ r.regex, r.texto.len, std.hash.Wyhash.hash(0, r.texto.slice()), r.quando };
    const x0 = p.x;
    const w0 = p.w;
    const y_ini = p.y;
    if (rolar) {
        rolar = false;
        c.ImGui_SetScrollFromPosY(y_ini - 70 - c.ImGui_GetWindowPos().y, 0.2);
    }
    // Recuado, dentro de uma moldura.
    p.x += 16;
    p.w -= 32;
    p.y += 10;
    defer {
        p.x = x0;
        p.w = w0;
    }

    rotulo(p, i18n.tr("NOME", "NAME"));
    if (campo(p, "##g-nome", i18n.tr("Ex.: kaio e juan juntos", "E.g. kaio and juan together"), &nome_buf, p.w)) r.nome.set(std.mem.sliceTo(&nome_buf, 0));

    rotulo(p, i18n.tr("QUANDO", "WHEN"));
    quando(p, r, i);

    if (r.quando.temQuem()) {
        rotulo(p, if (r.quando == .juntos) i18n.tr("QUEM (TODAS JUNTAS NA MESMA CALL)", "WHO (ALL TOGETHER IN THE SAME CALL)") else i18n.tr("QUEM (VAZIO: QUALQUER PESSOA)", "WHO (EMPTY: ANYONE)"));
        quem(p, r);
    }
    if (r.quando.lugar() != .nenhum) {
        rotulo(p, i18n.tr("ONDE", "WHERE"));
        onde(p, r);
    }
    switch (r.quando) {
        .mensagem => {
            rotulo(p, i18n.tr("TEXTO", "TEXT"));
            if (campo(p, "##g-texto", if (r.regex) i18n.tr("Ex.: \\bcs2?\\b", "E.g. \\bcs2?\\b") else i18n.tr("Palavras separadas por vírgula (vazio: qualquer mensagem)", "Words separated by commas (empty: any message)"), &texto_buf, p.w)) r.texto.set(std.mem.sliceTo(&texto_buf, 0));
            p.toggle(i18n.tr("Regex", "Regex"), i18n.tr("O texto é uma expressão regular (sem diferenciar maiúsculas), em vez de palavras inteiras.", "The text is a regular expression (case-insensitive), instead of whole words."), &r.regex);
            if (r.regex_ruim) p.line(.medium, 13, ctx.col(.danger), i18n.tr("Essa regex tem um erro (ou é grande demais).", "That regex has an error (or is too big)."), 22);
            rotulo(p, i18n.tr("MENÇÃO", "MENTION"));
            const opts = [_][]const u8{ i18n.tr("Tanto faz", "Any"), i18n.tr("A mim", "Me"), "@everyone", i18n.tr("Cargo meu", "My role"), i18n.tr("Qualquer menção", "Any mention") };
            var m: u8 = @backingInt(r.mencao);
            p.segmented(&opts, &m);
            r.mencao = @fromBackingInt(@intCast(@min(m, 4)));
        },
        .lotou, .jogando => {
            rotulo(p, if (r.quando == .lotou) i18n.tr("QUANTAS PESSOAS", "HOW MANY PEOPLE") else i18n.tr("QUANTOS AMIGOS", "HOW MANY FRIENDS"));
            numero(p, &r.n);
            if (r.quando == .jogando) {
                rotulo(p, i18n.tr("JOGO (VAZIO: QUALQUER UM)", "GAME (EMPTY: ANY)"));
                if (campo(p, "##g-jogo", i18n.tr("Parte do nome, ex.: counter", "Part of the name, e.g. counter"), &jogo_buf, p.w)) r.jogo.set(std.mem.sliceTo(&jogo_buf, 0));
            }
        },
        .vaga => p.note(i18n.tr("Vale para canais de voz com limite de pessoas, quando alguém sai do canal cheio.", "Works for voice channels with a user limit, when someone leaves the full channel.")),
        else => {},
    }

    rotulo(p, i18n.tr("FAZER", "DO"));
    acoes(p, r);
    if (r.acoes.comando) {
        if (campo(p, "##g-comando", i18n.tr("Ex.: notify-send \"{titulo}\" \"{texto}\"", "E.g. notify-send \"{title}\" \"{text}\""), &comando_buf, p.w)) r.comando.set(std.mem.sliceTo(&comando_buf, 0));
        if (!st.settings.trigger_commands) p.note(i18n.tr("Ligue \"Comandos nos gatilhos\", abaixo da lista, para o comando rodar.", "Turn on \"Commands in triggers\", below the list, for the command to run."));
    }
    rotulo(p, i18n.tr("ESPERA DEPOIS DE AVISAR", "WAIT AFTER ALERTING"));
    {
        const opts = [_][]const u8{ i18n.tr("Nenhuma", "None"), "1 min", "5 min", "15 min", "1 h" };
        var k: u8 = 0;
        for (g.esperas, 0..) |e, j| if (r.espera_s >= e) {
            k = @intCast(j);
        };
        p.segmented(&opts, &k);
        r.espera_s = g.esperas[@min(k, g.esperas.len - 1)];
    }
    if (r.quando.lugar() != .nenhum) p.toggle(
        i18n.tr("Só quando eu não estiver nesse canal", "Only when I'm not in that channel"),
        if (r.quando.lugar() == .voz) i18n.tr("Dentro da call, ela não avisa.", "Inside the call, it doesn't alert.") else i18n.tr("Com a conversa aberta na tela, ela não avisa.", "With the conversation open on screen, it doesn't alert."),
        &r.fora,
    );
    if (p.button(i18n.tr("Pronto", "Done"), false)) editando = null;
    p.sameLine();
    if (p.buttonSoft(i18n.tr("Testar", "Test"))) ctx.act(.{ .gatilho_teste = i });

    // A moldura em volta de tudo, por baixo (desenhada depois, com a altura certa).
    const frame: d.Rect = .{ .x = x0 + 4, .y = y_ini, .w = w0 - 8, .h = p.y - y_ini + 4 };
    d.border(p.dl, frame, ctx.col(.accent).alpha(0.35), ctx.th.radius + 2, 1);
    p.y += 14;

    const depois = .{ r.regex, r.texto.len, std.hash.Wyhash.hash(0, r.texto.slice()), r.quando };
    if (!std.meta.eql(regex_antes, depois)) r.compilar(st.gpa);
    if (assinatura(r) != antes) st.gatilhos.save = true;
}

fn rotulo(p: anytype, t: []const u8) void {
    d.text(p.dl, p.font(.bold), 11.5, p.x, p.y, p.ctx.col(.muted), t);
    p.markText(.{ .x = p.x, .y = p.y, .w = @min(d.width(p.font(.bold), 11.5, t), p.w), .h = 15 });
    p.y += 20;
}

/// Uma caixa de texto com a moldura das outras páginas. true: o texto mudou.
fn campo(p: anytype, comptime id: [:0]const u8, hint: []const u8, buf: []u8, wd: f32) bool {
    const ctx = p.ctx;
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = wd, .h = 36 };
    d.rect(p.dl, r, ctx.col(.rail).mix(ctx.col(.elevated), 0.3), ctx.th.radius);
    d.border(p.dl, r, ctx.col(.border), ctx.th.radius, 1);
    c.ImGui_PushFontFloat(ctx.ui.get(.regular), 14);
    c.ImGui_SetCursorScreenPos(d.v(r.x + 10, r.y + 8));
    c.ImGui_SetNextItemWidth(r.w - 20);
    var hz: [160]u8 = undefined;
    const hint_z = std.fmt.bufPrintSentinel(&hz, "{s}", .{d.utf8Prefix(hint, hz.len - 1)}, 0) catch "";
    const mudou = c.ImGui_InputTextWithHint(id.ptr, hint_z.ptr, buf.ptr, buf.len, 0);
    c.ImGui_PopFont();
    qa.mark(r, "gatilho-campo:{s}", .{id[2..]});
    p.y += 46;
    return mudou;
}

fn quando(p: anytype, r: *g.Regra, i: usize) void {
    const ctx = p.ctx;
    const box: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(p.w, 420), .h = 36 };
    const key = base_id + 0x800 + i;
    const hb = d.hit(ctx, key, box);
    qa.mark(box, "gatilho-quando", .{});
    if (hb.clicked) dropdown.toggle(key);
    const opened = dropdown.isOpen(key);
    d.rect(p.dl, box, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), ctx.th.radius);
    d.border(p.dl, box, if (hb.hovered or opened) ctx.col(.accent).alpha(0.6) else ctx.col(.border), ctx.th.radius, 1);
    _ = d.textClipped(p.dl, p.font(.medium), 14, box.x + 12, d.centerY(box, 14), ctx.col(.text), nomeDaCondicao(r.quando), box.w - 40);
    icons.chevron(p.dl, box.right() - 18, box.y + 18, ctx.col(.muted).u(), if (opened) 0 else 1);
    p.y += 46;
    const todas = std.enums.values(g.Quando);
    const row_h: f32 = 34;
    if (dropdown.beginAt(ctx, key, box, box.w, row_h * @as(f32, @floatFromInt(todas.len)), row_h * @as(f32, @floatFromInt(@backingInt(r.quando))))) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (todas) |q| {
            const sel = q == r.quando;
            const ro = dd.row(row_h, sel);
            qa.mark(ro.rect, "gatilho-quando-opt:{s}", .{q.chave()});
            if (ro.hit.clicked) {
                if (q != r.quando) {
                    r.quando = q;
                    // `juntos` precisa de gente; o resto aceita ninguém. O lugar de voz não
                    // serve para mensagem (e o contrário).
                    if (!q.temQuem()) r.n_quem = 0;
                    if (q.lugar() == .nenhum) {
                        r.canal = 0;
                        r.servidor = 0;
                    } else if (r.canal != 0) if (ctx.store.channel(r.canal)) |cs| {
                        const voz = cs.info.kind == .voice;
                        if (voz != (q.lugar() == .voz) and !(q.lugar() == .texto and cs.info.hasChat())) r.canal = 0;
                    };
                }
                dropdown.close();
            }
            _ = d.textClipped(dd.dl, p.font(if (sel) .semibold else .regular), 14, ro.rect.x + 8, d.centerY(ro.rect, 14), if (sel) ctx.col(.text) else ctx.col(.muted), nomeDaCondicao(q), ro.rect.w - 16);
        }
    }
}

/// Uma etiqueta com X. true: clicou no X.
fn etiqueta(p: anytype, x: f32, y: f32, id: usize, texto: []const u8, mark_i: usize) struct { fechar: bool, w: f32 } {
    const ctx = p.ctx;
    const cw = @min(d.width(p.font(.medium), 13.5, texto), p.w - 60) + 42;
    const chip: d.Rect = .{ .x = x, .y = y, .w = cw, .h = 30 };
    d.rect(p.dl, chip, ctx.col(.accent).alpha(0.14), 15);
    d.border(p.dl, chip, ctx.col(.accent).alpha(0.5), 15, 1);
    _ = d.textClipped(p.dl, p.font(.medium), 13.5, chip.x + 12, d.centerY(chip, 13.5), ctx.col(.text), texto, chip.w - 40);
    const xr: d.Rect = .{ .x = chip.right() - 28, .y = chip.y + 3, .w = 24, .h = 24 };
    const hb = d.hit(ctx, id, xr);
    qa.mark(xr, "gatilho-tirar:{d}", .{mark_i});
    const xc = if (hb.hovered) ctx.col(.text) else ctx.col(.muted);
    if (hb.hovered) d.circle(p.dl, xr.x + 12, xr.y + 12, 10, ctx.col(.hover));
    d.line(p.dl, xr.x + 8, xr.y + 8, xr.x + 16, xr.y + 16, xc, 1.6);
    d.line(p.dl, xr.x + 16, xr.y + 8, xr.x + 8, xr.y + 16, xc, 1.6);
    return .{ .fechar = hb.clicked, .w = cw };
}

fn quem(p: anytype, r: *g.Regra) void {
    const ctx = p.ctx;
    var cx = p.x;
    var tirar: ?Id = null;
    if (r.n_quem > 0) {
        for (r.pessoas(), 0..) |id, k| {
            const e = etiqueta(p, cx, p.y, base_id + 0x900 + k, nomePessoa(ctx, id), k);
            if (e.fechar) tirar = id;
            cx += e.w + 8;
        }
        p.y += 40;
    }
    if (tirar) |id| r.tirarPessoa(id);
    if (r.n_quem >= g.max_quem) return;
    _ = campo(p, "##g-quem", i18n.tr("Adicionar pessoa: digite o nome…", "Add a person: type the name…"), &busca_quem, @min(p.w, 420));
    var out: [5]Id = undefined;
    for (sugestoesPessoas(ctx, std.mem.sliceTo(&busca_quem, 0), &out, r.pessoas()), 0..) |id, k| {
        if (sugestao(p, base_id + 0xA00 + k, id, nomePessoa(ctx, id), "gatilho-quem-opt", k)) {
            _ = r.porPessoa(id);
            @memset(&busca_quem, 0);
        }
    }
}

fn onde(p: anytype, r: *g.Regra) void {
    const ctx = p.ctx;
    if (r.canal != 0 or r.servidor != 0) {
        var lb: [160]u8 = undefined;
        const e = etiqueta(p, p.x, p.y, base_id + 0xB00, nomeLugar(ctx, &lb, r.canal, r.servidor), 9);
        if (e.fechar) {
            r.canal = 0;
            r.servidor = 0;
        }
        p.y += 40;
    } else {
        var lb: [8]u8 = undefined;
        p.line(.medium, 13.5, ctx.col(.muted), nomeLugar(ctx, &lb, 0, 0), 22);
    }
    _ = campo(p, "##g-onde", if (r.quando.lugar() == .voz) i18n.tr("Procurar canal de voz ou servidor…", "Search a voice channel or server…") else i18n.tr("Procurar canal, conversa ou servidor…", "Search a channel, conversation or server…"), &busca_onde, @min(p.w, 420));
    var out: [6]Lugar = undefined;
    for (sugestoesLugares(ctx, std.mem.sliceTo(&busca_onde, 0), r.quando.lugar(), &out), 0..) |lg, k| {
        var lb: [160]u8 = undefined;
        if (sugestao(p, base_id + 0xC00 + k, 0, nomeLugar(ctx, &lb, lg.canal, lg.servidor), "gatilho-onde-opt", k)) {
            r.canal = lg.canal;
            r.servidor = if (lg.canal != 0) 0 else lg.servidor;
            @memset(&busca_onde, 0);
        }
    }
}

/// Uma linha clicável embaixo da caixa de busca (com a foto, se é uma pessoa).
fn sugestao(p: anytype, id: usize, pessoa: Id, texto: []const u8, comptime mark: []const u8, k: usize) bool {
    const ctx = p.ctx;
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(p.w, 420), .h = 32 };
    const hb = d.hit(ctx, id, r);
    qa.mark(r, mark ++ ":{d}", .{k});
    if (hb.hovered) d.rect(p.dl, r, ctx.col(.hover), ctx.th.radius);
    var tx = r.x + 10;
    if (pessoa != 0) {
        w.avatar(ctx, p.dl, r.x + 22, r.y + 16, 22, pessoa, .circle, null, 1);
        tx = r.x + 40;
    }
    _ = d.textClipped(p.dl, p.font(.medium), 13.5, tx, d.centerY(r, 13.5), ctx.col(.text), texto, r.right() - tx - 8);
    p.y += 34;
    return hb.clicked;
}

/// As pessoas cujo nome bate com a busca: amigos primeiro, depois quem o app conhece.
fn sugestoesPessoas(ctx: *d.Ctx, busca: []const u8, out: *[5]Id, fora: []const Id) []Id {
    const q = std.mem.trim(u8, busca, " ");
    if (q.len == 0) return out[0..0];
    var notas: [5]i32 = undefined;
    var n: usize = 0;
    var it = ctx.store.users.iterator();
    while (it.next()) |kv| {
        const id = kv.key_ptr.*;
        if (id == ctx.store.me or std.mem.indexOfScalar(Id, fora, id) != null) continue;
        var nota = fuzzy.score(q, kv.value_ptr.name) orelse continue;
        if (ctx.store.relationship(id) == .friend) nota += 1000;
        inserir(Id, out, &notas, &n, id, nota);
    }
    return out[0..n];
}

const Lugar = struct { canal: Id = 0, servidor: Id = 0 };

/// Canais (de voz, ou com conversa) e servidores cujo nome bate com a busca.
fn sugestoesLugares(ctx: *d.Ctx, busca: []const u8, tipo: g.Quando.Lugar, out: *[6]Lugar) []Lugar {
    const q = std.mem.trim(u8, busca, " ");
    if (q.len == 0) return out[0..0];
    var notas: [6]i32 = undefined;
    var n: usize = 0;
    for (ctx.store.guilds.items) |gd| {
        if (fuzzy.score(q, gd.name)) |nota| inserir(Lugar, out, &notas, &n, .{ .servidor = gd.id }, nota + 5);
        for (ctx.store.channelsOf(gd.id)) |ch| if (ctx.store.channel(ch)) |cs| {
            const ok = switch (tipo) {
                .voz => cs.info.kind == .voice,
                else => cs.info.hasChat() and cs.info.thread == null,
            };
            if (!ok) continue;
            if (fuzzy.score(q, cs.info.name)) |nota| inserir(Lugar, out, &notas, &n, .{ .canal = ch }, nota);
        };
    }
    // As conversas diretas (mensagem e reação).
    if (tipo == .texto) for (ctx.store.channelsOf(0)) |ch| if (ctx.store.channel(ch)) |cs| {
        if (fuzzy.score(q, cs.info.name)) |nota| inserir(Lugar, out, &notas, &n, .{ .canal = ch }, nota);
    };
    return out[0..n];
}

/// Guarda os de nota maior, em ordem (poucos: inserção basta).
fn inserir(comptime T: type, out: anytype, notas: anytype, n: *usize, x: T, nota: i32) void {
    const cap = out.len;
    var at: usize = n.*;
    while (at > 0 and notas[at - 1] < nota) at -= 1;
    if (at >= cap) return;
    var k: usize = @min(n.*, cap - 1);
    while (k > at) : (k -= 1) {
        out[k] = out[k - 1];
        notas[k] = notas[k - 1];
    }
    out[at] = x;
    notas[at] = nota;
    if (n.* < cap) n.* += 1;
}

fn numero(p: anytype, v: *u8) void {
    const ctx = p.ctx;
    const y = p.y;
    const menos: d.Rect = .{ .x = p.x, .y = y, .w = 36, .h = 36 };
    const mais: d.Rect = .{ .x = p.x + 100, .y = y, .w = 36, .h = 36 };
    for ([_]d.Rect{ menos, mais }, 0..) |br, k| {
        const hb = d.hit(ctx, base_id + 0xD00 + k, br);
        qa.mark(br, "gatilho-n-{s}", .{if (k == 0) "menos" else "mais"});
        d.rect(p.dl, br, ctx.col(.elevated).mix(ctx.col(.text), if (hb.hovered) @as(f32, 0.08) else 0), ctx.th.radius);
        d.border(p.dl, br, ctx.col(.border), ctx.th.radius, 1);
        const cx = br.x + 18;
        const cy = br.y + 18;
        d.line(p.dl, cx - 6, cy, cx + 6, cy, ctx.col(.text), 2);
        if (k == 1) d.line(p.dl, cx, cy - 6, cx, cy + 6, ctx.col(.text), 2);
        if (hb.clicked) {
            if (k == 0 and v.* > 2) v.* -= 1;
            if (k == 1 and v.* < 99) v.* += 1;
        }
    }
    var nb: [8]u8 = undefined;
    const txt = std.fmt.bufPrint(&nb, "{d}", .{v.*}) catch "";
    const tw = d.width(p.font(.semibold), 16, txt);
    d.text(p.dl, p.font(.semibold), 16, p.x + 68 - tw / 2, d.centerY(menos, 16), ctx.col(.text), txt);
    p.markText(.{ .x = p.x + 40, .y = y, .w = 56, .h = 36 });
    p.y += 46;
}

fn acoes(p: anytype, r: *g.Regra) void {
    const ctx = p.ctx;
    var bits: u8 = @bitCast(r.acoes);
    var cx = p.x;
    for (0..7) |k| {
        const nome = nomeDaAcao(k);
        const cw = d.width(p.font(.medium), 13.5, nome) + 28;
        if (cx + cw > p.x + p.w and cx > p.x) {
            cx = p.x;
            p.y += 38;
        }
        const chip: d.Rect = .{ .x = cx, .y = p.y, .w = cw, .h = 30 };
        cx += cw + 8;
        const on = bits & (@as(u8, 1) << @intCast(k)) != 0;
        const hb = d.hit(ctx, base_id + 0xE00 + k, chip);
        qa.mark(chip, "gatilho-acao:{d}", .{k});
        const fill = if (on) ctx.col(.accent) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.text), 0.05);
        d.rect(p.dl, chip, fill, 15);
        if (!on) d.border(p.dl, chip, ctx.col(.border), 15, 1);
        d.text(p.dl, p.font(.medium), 13.5, chip.x + 14, d.centerY(chip, 13.5), if (on) ctx.col(.accent_text) else ctx.col(.text), nome);
        if (hb.clicked) bits ^= @as(u8, 1) << @intCast(k);
    }
    r.acoes = @bitCast(bits);
    p.y += 42;
}

// --- As duas listas de pessoas ----------------------------------------------------

const QualLista = enum { sempre, sem_toque };

fn pessoas(p: anytype, qual: QualLista) void {
    const ctx = p.ctx;
    const st = ctx.st;
    const l = &st.gatilhos;
    const ids = if (qual == .sempre) l.sempre.items else l.sem_toque.items;
    const tag = if (qual == .sempre) "sempre" else "sem-toque";
    const off: usize = if (qual == .sempre) 0xF00 else 0xF80;
    var tirar: ?Id = null;
    for (ids, 0..) |uid, k| {
        const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 44 };
        d.rect(p.dl, row, ctx.col(.rail).alpha(0.5), ctx.th.radius);
        w.avatar(ctx, p.dl, row.x + 24, row.y + 22, 28, uid, .circle, null, 1);
        const label = i18n.tr("Tirar", "Remove");
        const bw = d.width(p.font(.semibold), 13, label) + 24;
        _ = d.textClipped(p.dl, p.font(.semibold), 14.5, row.x + 48, d.centerY(row, 14.5), ctx.col(.text), nomePessoa(ctx, uid), row.w - bw - 70);
        const br: d.Rect = .{ .x = row.right() - bw - 8, .y = row.y + 7, .w = bw, .h = 30 };
        const hb = d.hit(ctx, base_id + off + k, br);
        qa.mark(br, "pessoa-tirar:{s}:{d}", .{ tag, k });
        d.rect(p.dl, br, ctx.col(.elevated).mix(ctx.col(.text), if (hb.hovered) @as(f32, 0.06) else 0), ctx.th.radius);
        d.border(p.dl, br, ctx.col(.border), ctx.th.radius, 1);
        d.text(p.dl, p.font(.semibold), 13, br.x + 12, d.centerY(br, 13), ctx.col(.text), label);
        if (hb.clicked) tirar = uid;
        p.markText(.{ .x = row.x + 48, .y = row.y, .w = row.w - bw - 70, .h = 44 });
        p.y += 50;
    }
    if (tirar) |uid| {
        if (qual == .sempre) l.marcarSempre(st.gpa, uid, false) else l.marcarSemToque(st.gpa, uid, false);
    }
    const buf = if (qual == .sempre) &busca_sempre else &busca_toque;
    if (qual == .sempre)
        _ = campo(p, "##g-sempre", i18n.tr("Adicionar pessoa: digite o nome…", "Add a person: type the name…"), buf, @min(p.w, 420))
    else
        _ = campo(p, "##g-toque", i18n.tr("Adicionar pessoa: digite o nome…", "Add a person: type the name…"), buf, @min(p.w, 420));
    var out: [5]Id = undefined;
    for (sugestoesPessoas(ctx, std.mem.sliceTo(buf, 0), &out, ids), 0..) |id, k| {
        if (sugestao(p, base_id + off + 0x40 + k, id, nomePessoa(ctx, id), "pessoa-opt", k)) {
            if (qual == .sempre) l.marcarSempre(st.gpa, id, true) else l.marcarSemToque(st.gpa, id, true);
            @memset(buf, 0);
        }
    }
}
