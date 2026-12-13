//! A conversa entre o app e a janelinha web (platform/webview.zig), e as regras dela.
//!
//! A janelinha nunca roda dentro do app: o app abre `larpercord --webview-captcha -` (o
//! hCaptcha que o Discord pediu) ou `--webview-login -` (a página de entrada do Discord,
//! com e-mail e senha), manda o pedido numa linha JSON pela entrada padrão e lê UMA linha
//! JSON da saída: a resposta do captcha, o token da entrada, ou por que não deu. Depois
//! disso o processo sai. Fechar a entrada padrão (ou matar o processo) é cancelar.
//!
//! Aqui fica só o que não depende de janela: o pedido e o resultado em JSON, a espera
//! pela linha (com prazo e cancelamento), as regras de endereço (para onde a janelinha
//! pode ir) e a entrega (o que a página passa para o lado nativo, com a capacidade
//! sorteada, o prazo e a origem conferidos). Sem dependências (testado no `zig build test`).
const std = @import("std");
const captcha = @import("../core/captcha.zig");

pub const Tipo = enum { captcha, login };

/// O endereço da página do captcha. A página é nossa (um HTML local), mas o documento
/// precisa ter a origem https://discord.com, porque o hCaptcha confere o site: no Linux ela
/// carrega com essa base; no Windows, o pedido para ela é atendido por nós. Nenhum
/// documento do Discord é buscado.
pub const pagina_captcha = "https://discord.com/channels/@me";
/// Onde a entrada por e-mail começa.
pub const pagina_login = "https://discord.com/login";

/// Quanto cada janelinha vive (o desafio do Discord vale uns 5 minutos).
pub fn vida_ms(tipo: Tipo) i64 {
    return switch (tipo) {
        .captcha => 300_000,
        .login => 600_000,
    };
}

// --- O pedido (app → janelinha) --------------------------------------------------------

/// Os textos da página do captcha, já traduzidos pelo app (a janelinha não lê traduções).
pub const Textos = struct {
    carregando: []const u8 = "",
    instrucao: []const u8 = "",
    falhou: []const u8 = "",
    pronto: []const u8 = "",
    botao: []const u8 = "",
};

pub const Pedido = struct {
    tipo: Tipo,
    titulo: []const u8 = "",
    escuro: bool = true,
    /// O proxy das Configurações → Rede quando vale para o Discord (vazio = direto).
    proxy: []const u8 = "",
    /// Só do captcha.
    sitekey: []const u8 = "",
    rqdata: []const u8 = "",
    invisivel: bool = false,
    textos: Textos = .{},
};

const max_pedido = 16 * 1024;
const max_texto = 600;

/// Uma linha (sem o `\n`): o JSON do pedido.
pub fn escreverPedido(w: *std.Io.Writer, p: Pedido) !void {
    try std.json.Stringify.value(p, .{}, w);
}

fn textoOk(s: []const u8) bool {
    if (s.len > max_texto or !std.unicode.utf8ValidateSlice(s)) return false;
    for (s) |ch| if (ch < 0x20) return false;
    return true;
}

/// O pedido que chegou (null = estragado). Os textos apontam para `arena`.
pub fn lerPedido(arena: std.mem.Allocator, linha: []const u8) ?Pedido {
    if (linha.len == 0 or linha.len > max_pedido) return null;
    const p = std.json.parseFromSliceLeaky(Pedido, arena, linha, .{ .ignore_unknown_fields = true }) catch return null;
    if (!textoOk(p.titulo)) return null;
    inline for (@typeInfo(Textos).@"struct".field_names) |name| if (!textoOk(@field(p.textos, name))) return null;
    if (p.proxy.len > 0 and !captcha.visivel(p.proxy, 255)) return null;
    switch (p.tipo) {
        .captcha => {
            if (!captcha.sitekeyOk(p.sitekey)) return null;
            if (p.rqdata.len > 0 and !captcha.visivel(p.rqdata, captcha.max_rqdata)) return null;
        },
        .login => if (p.sitekey.len > 0 or p.rqdata.len > 0) return null,
    }
    return p;
}

// --- O resultado (janelinha → app) ------------------------------------------------------

pub const Porque = enum {
    /// A pessoa fechou a janela ou apertou Esc.
    cancelado,
    /// O desafio venceu (no hCaptcha ou o prazo da janelinha).
    expirou,
    /// A página não carregou ou o hCaptcha deu erro.
    falhou,
    /// Este sistema não tem o WebKitGTK (Linux) ou o WebView2 (Windows).
    sem_webview,
    /// O pedido chegou estragado.
    pedido,
    /// Entrada: a pessoa entrou na página do Discord, mas o token não foi pego (nem da
    /// resposta, nem do cabeçalho, nem do que a página guardou). A janela fecha mesmo assim.
    nao_capturou,
};

pub const Resultado = union(enum) {
    /// A resposta do hCaptcha (vai no `X-Captcha-Key`).
    captcha: []const u8,
    /// O token da conta que entrou na página do Discord.
    token: []const u8,
    nao: Porque,
};

/// O maior resultado: a resposta do captcha e o JSON em volta.
pub const max_linha = captcha.max_chave + 64;

/// Uma linha JSON com o `\n`. Um resultado que não passa nas regras vira `falhou`.
pub fn escreverResultado(buf: *[max_linha]u8, r: Resultado) []const u8 {
    const ok = switch (r) {
        .captcha => |k| captcha.chaveOk(k),
        .token => |tk| tokenOk(tk),
        .nao => true,
    };
    const res: Resultado = if (ok) r else .{ .nao = .falhou };
    const out = switch (res) {
        .captcha => |k| std.fmt.bufPrint(buf, "{{\"ok\":true,\"captcha\":\"{s}\"}}\n", .{k}),
        .token => |tk| std.fmt.bufPrint(buf, "{{\"ok\":true,\"token\":\"{s}\"}}\n", .{tk}),
        .nao => |why| std.fmt.bufPrint(buf, "{{\"ok\":false,\"why\":\"{t}\"}}\n", .{why}),
    } catch unreachable;
    return out;
}

/// O resultado de uma linha (sem o `\n`; os textos apontam para `linha`). null = não é
/// uma linha que a janelinha escreveria.
pub fn lerResultado(linha: []const u8) ?Resultado {
    if (linha.len > max_linha) return null;
    var mem: [max_linha * 3]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&mem);
    const Linha = struct { ok: bool, captcha: ?[]const u8 = null, token: ?[]const u8 = null, why: ?[]const u8 = null };
    const v = std.json.parseFromSliceLeaky(Linha, fba.allocator(), linha, .{}) catch return null;
    if (v.ok) {
        if (v.captcha != null and v.token != null) return null;
        if (v.captcha) |k| {
            if (!captcha.chaveOk(k)) return null;
            // Sem escape no JSON (chaveOk não deixa aspas nem barra): o texto está na linha.
            const at = std.mem.indexOf(u8, linha, k) orelse return null;
            return .{ .captcha = linha[at..][0..k.len] };
        }
        if (v.token) |tk| {
            if (!tokenOk(tk)) return null;
            const at = std.mem.indexOf(u8, linha, tk) orelse return null;
            return .{ .token = linha[at..][0..tk.len] };
        }
        return null;
    }
    const why = std.meta.stringToEnum(Porque, v.why orelse return null) orelse return null;
    return .{ .nao = why };
}

/// Tem cara de token do Discord: base64url com pontos, de 50 a 200 bytes (a mesma régua
/// do campo da tela de entrada). Nada de espaço, aspas ou quebra: vai num cabeçalho.
pub fn tokenOk(s: []const u8) bool {
    if (s.len < 50 or s.len > 200) return false;
    var dots: usize = 0;
    for (s) |ch| {
        if (ch == '.') {
            dots += 1;
        } else if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return false;
    }
    return dots >= 1 and s[0] != '.' and s[s.len - 1] != '.';
}

// --- Esperando a linha -------------------------------------------------------------------

/// Como a espera acabou.
pub const Fim = union(enum) {
    /// A linha chegou (os textos apontam para o buffer da `Espera`).
    veio: Resultado,
    /// O prazo passou sem linha: o app mata o processo.
    prazo,
    /// O processo saiu (ou fechou a saída) sem escrever nada.
    sumiu,
    /// Escreveu algo que não é um resultado.
    estragado,
    /// O app cancelou.
    cancelado,
};

/// Junta a saída do processo até a primeira linha, com prazo. Uma só: depois do fim,
/// nada mais muda.
pub const Espera = struct {
    buf: [max_linha]u8 = undefined,
    len: usize = 0,
    prazo_ms: i64,
    fim: ?Fim = null,

    pub fn init(agora_ms: i64, tipo: Tipo) Espera {
        // Um pouco mais que a janelinha: ela mesma diz "expirou" antes.
        return .{ .prazo_ms = agora_ms + vida_ms(tipo) + 15_000 };
    }

    fn acabar(e: *Espera, f: Fim) Fim {
        e.fim = f;
        return f;
    }

    /// Bytes que chegaram. Devolve o fim quando a linha completou (ou passou do teto).
    pub fn feed(e: *Espera, bytes: []const u8) ?Fim {
        if (e.fim) |f| return f;
        for (bytes) |b| {
            if (b == '\n') {
                const linha = std.mem.trimEnd(u8, e.buf[0..e.len], "\r");
                return e.acabar(if (lerResultado(linha)) |r| .{ .veio = r } else .estragado);
            }
            if (e.len == e.buf.len) return e.acabar(.estragado);
            e.buf[e.len] = b;
            e.len += 1;
        }
        return null;
    }

    pub fn tick(e: *Espera, agora_ms: i64) ?Fim {
        if (e.fim) |f| return f;
        if (agora_ms >= e.prazo_ms) return e.acabar(.prazo);
        return null;
    }

    /// A saída fechou. Uma linha sem o `\n` do fim ainda vale.
    pub fn eof(e: *Espera) Fim {
        if (e.fim) |f| return f;
        if (e.len > 0) return e.feed("\n").?;
        return e.acabar(.sumiu);
    }

    pub fn cancel(e: *Espera) Fim {
        if (e.fim) |f| return f;
        return e.acabar(.cancelado);
    }

    /// Zera o que passou (pode ter sido um token).
    pub fn limpar(e: *Espera) void {
        std.crypto.secureZero(u8, &e.buf);
        e.len = 0;
    }
};

// --- Endereços -------------------------------------------------------------------------

/// As partes de um endereço absoluto que importam aqui.
pub const Url = struct {
    scheme: []const u8,
    /// Tinha `usuário@` antes do host.
    userinfo: bool,
    host: []const u8,
    /// null = a porta padrão do esquema.
    port: ?u16,
    /// Do primeiro `/` até antes de `?` ou `#` ("" quando não tem).
    path: []const u8,
};

/// Desmonta `esquema://[usuário@]host[:porta][/caminho][?consulta][#fragmento]`. null: não
/// é desse formato, ou tem algo que um navegador leria de outro jeito (barra invertida,
/// espaço, controle, porcento no host, porta vazia ou grande).
pub fn partes(url: []const u8) ?Url {
    for (url) |ch| if (ch <= 0x20 or ch >= 0x7f or ch == '\\') return null;
    const sep = std.mem.indexOf(u8, url, "://") orelse return null;
    const scheme = url[0..sep];
    if (scheme.len == 0) return null;
    for (scheme) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '+' and ch != '-' and ch != '.') return null;
    const rest = url[sep + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    var auth = rest[0..end];
    const tail = rest[end..];
    var userinfo = false;
    if (std.mem.lastIndexOfScalar(u8, auth, '@')) |at| {
        userinfo = true;
        auth = auth[at + 1 ..];
    }
    var host = auth;
    var port: ?u16 = null;
    if (std.mem.lastIndexOfScalar(u8, auth, ':')) |colon| {
        host = auth[0..colon];
        const ps = auth[colon + 1 ..];
        if (ps.len == 0 or ps.len > 5) return null;
        for (ps) |ch| if (!std.ascii.isDigit(ch)) return null;
        port = std.fmt.parseInt(u16, ps, 10) catch return null;
    }
    if (host.len == 0 or host.len > 253) return null;
    for (host) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '.') return null;
    const path_end = std.mem.indexOfAny(u8, tail, "?#") orelse tail.len;
    return .{ .scheme = scheme, .userinfo = userinfo, .host = host, .port = port, .path = tail[0..path_end] };
}

fn https(u: Url) bool {
    return std.ascii.eqlIgnoreCase(u.scheme, "https") and !u.userinfo and (u.port == null or u.port.? == 443);
}

/// https://discord.com, na porta 443, sem usuário: a origem da página do Discord.
pub fn origemDiscord(url: []const u8) bool {
    const u = partes(url) orelse return false;
    return https(u) and std.ascii.eqlIgnoreCase(u.host, "discord.com");
}

/// hcaptcha.com ou um subdomínio dele (newassets, js, api…), em https.
pub fn hcaptcha(url: []const u8) bool {
    const u = partes(url) orelse return false;
    if (!https(u)) return false;
    const h = u.host;
    if (std.ascii.eqlIgnoreCase(h, "hcaptcha.com")) return true;
    const suf = ".hcaptcha.com";
    if (h.len <= suf.len or !std.ascii.endsWithIgnoreCase(h, suf)) return false;
    // "evil..hcaptcha.com" não; "x.hcaptcha.com" sim.
    return h[h.len - suf.len - 1] != '.';
}

/// Um pedido à API do Discord (`/api/v<N>/…`), de onde o token é lido na entrada.
pub fn apiDiscord(url: []const u8) bool {
    if (!origemDiscord(url)) return false;
    const u = partes(url).?;
    const p = u.path;
    if (!std.mem.startsWith(u8, p, "/api/v")) return false;
    var i: usize = "/api/v".len;
    const d0 = i;
    while (i < p.len and std.ascii.isDigit(p[i])) i += 1;
    if (i == d0 or i - d0 > 3) return false;
    return i + 1 < p.len and p[i] == '/';
}

/// A página do captcha, exatamente.
pub fn paginaCaptcha(url: []const u8) bool {
    return std.mem.eql(u8, url, pagina_captcha);
}

/// Para onde a janelinha pode navegar (a página e os quadros dentro dela). O resto é
/// barrado: nenhum outro site, nada de http, de `data:` ou de `javascript:`.
pub fn navegacao(tipo: Tipo, url: []const u8) bool {
    // O quadro vazio que uma página cria antes de pôr algo nele.
    if (std.mem.eql(u8, url, "about:blank") or std.mem.eql(u8, url, "about:srcdoc")) return true;
    if (hcaptcha(url)) return true;
    return switch (tipo) {
        .captcha => paginaCaptcha(url),
        .login => origemDiscord(url),
    };
}

/// O documento principal (a página de cima): só a nossa do captcha, ou o Discord na entrada.
pub fn documento(tipo: Tipo, url: []const u8) bool {
    return switch (tipo) {
        .captcha => paginaCaptcha(url),
        .login => origemDiscord(url),
    };
}

// --- A página de entrada ------------------------------------------------------------------

/// As rotas da entrada do Discord: enquanto o documento de cima estiver numa delas, a pessoa
/// ainda está entrando (o código de dois fatores é um passo de /login). Saiu delas, entrou.
pub fn rotaDeEntrada(path_in: []const u8) bool {
    const path = path_in[0 .. std.mem.indexOfAny(u8, path_in, "?#") orelse path_in.len];
    const rotas = [_][]const u8{ "/login", "/register", "/reset", "/verify", "/mfa", "/authorize", "/oauth2/authorize" };
    for (rotas) |r| {
        if (std.mem.eql(u8, path, r)) return true;
        if (path.len > r.len and std.mem.startsWith(u8, path, r) and path[r.len] == '/') return true;
    }
    return false;
}

/// O app do Discord (a parte que pesa: /channels, /app…). A trava do lado nativo: com o
/// documento de cima numa destas, a janelinha para na hora, com ou sem os ganchos da página.
pub fn rotaDoApp(path_in: []const u8) bool {
    const path = path_in[0 .. std.mem.indexOfAny(u8, path_in, "?#") orelse path_in.len];
    const rotas = [_][]const u8{ "/app", "/channels", "/store", "/shop", "/library", "/discovery", "/guild-discovery", "/quest-home", "/activities", "/developers" };
    for (rotas) |r| {
        if (std.mem.eql(u8, path, r)) return true;
        if (path.len > r.len and std.mem.startsWith(u8, path, r) and path[r.len] == '/') return true;
    }
    return false;
}

/// O caminho de um endereço do Discord ("" se não for um).
pub fn caminho(url: []const u8) []const u8 {
    if (!origemDiscord(url)) return "";
    return partes(url).?.path;
}

/// Um pedido de entrada à API: `/api/v<N>/auth/login` ou `/api/v<N>/auth/mfa/<tipo>` (totp,
/// sms, backup, webauthn…). A resposta deles é que traz o token.
pub fn apiEntrada(url: []const u8) bool {
    if (!apiDiscord(url)) return false;
    const p = partes(url).?.path;
    const resto = p[std.mem.indexOfScalarPos(u8, p, 1, '/').?..];
    const depois = resto[std.mem.indexOfScalarPos(u8, resto, 1, '/') orelse return false ..];
    if (std.mem.eql(u8, depois, "/auth/login")) return true;
    const mfa = "/auth/mfa/";
    if (!std.mem.startsWith(u8, depois, mfa) or depois.len == mfa.len) return false;
    for (depois[mfa.len..]) |ch| if (!std.ascii.isLower(ch) and ch != '_' and ch != '-') return false;
    return true;
}

/// O que a resposta de um pedido de entrada diz.
pub const Resposta = union(enum) {
    /// Entrou: o token (aponta para `corpo`).
    token: []const u8,
    /// Falta o segundo fator (`mfa: true` com um `ticket`): o próximo pedido traz o token.
    mfa,
    /// Erro, captcha, senha errada, JSON estranho: nada a fazer, a página mostra.
    nada,
};

pub fn lerResposta(arena: std.mem.Allocator, status: i64, corpo: []const u8) Resposta {
    if (status != 200 or corpo.len == 0 or corpo.len > max_corpo) return .nada;
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena, corpo, .{}) catch return .nada;
    if (v != .object) return .nada;
    if (v.object.get("token")) |tk| if (tk == .string and tokenOk(tk.string)) return .{ .token = tk.string };
    if (v.object.get("mfa")) |m| if (m == .bool and m.bool) if (v.object.get("ticket")) |tk| if (tk == .string) return .mfa;
    return .nada;
}

/// O corpo de resposta que a página (ou o lado nativo) passa adiante: o do login com o
/// `user_settings` cabe folgado.
pub const max_corpo = 32 * 1024;
/// O que a função da página devolve de uma vez (várias mensagens, uma por linha).
pub const max_lote = 96 * 1024;

/// Uma mensagem da página de entrada (src/platform/webview/login.js), em JSON.
const Msg = struct {
    /// "resposta" (de um pedido de entrada), "cabecalho" (o Authorization de um pedido à
    /// API) ou "rota" (o documento de cima mudou de endereço, com o token que a página guardou).
    k: []const u8,
    url: ?[]const u8 = null,
    status: ?i64 = null,
    corpo: ?[]const u8 = null,
    valor: ?[]const u8 = null,
    path: ?[]const u8 = null,
    guardado: ?[]const u8 = null,
};

/// O `localStorage.token` do Discord: o token em JSON (uma string entre aspas).
pub fn tokenGuardado(arena: std.mem.Allocator, guardado: []const u8) ?[]const u8 {
    if (guardado.len == 0 or guardado.len > 512) return null;
    const tk = std.json.parseFromSliceLeaky([]const u8, arena, guardado, .{}) catch return null;
    return if (tokenOk(tk)) tk else null;
}

// --- A entrega ----------------------------------------------------------------------------

/// A capacidade da janelinha: 32 bytes sorteados, em hexadecimal. A página só entrega o
/// que começa com ela, e o lado nativo só aceita o que começa com ela.
pub const cap_len = 64;

pub fn capacidade(raw: *const [32]u8, out: *[cap_len]u8) void {
    out.* = std.fmt.bytesToHex(raw.*, .lower);
}

/// O que a página (ou o pedido à API, na entrada) entregou, conferido uma vez só.
pub const Entrega = struct {
    tipo: Tipo,
    cap: [cap_len]u8,
    aberta_ms: i64,
    entregue: bool = false,
    fechada: bool = false,
    /// Entrada: o login respondeu pedindo o segundo fator (só para o registro).
    mfa: bool = false,

    pub fn init(tipo: Tipo, cap: *const [cap_len]u8, agora_ms: i64) Entrega {
        return .{ .tipo = tipo, .cap = cap.*, .aberta_ms = agora_ms };
    }

    pub fn ativa(e: *const Entrega, agora_ms: i64) bool {
        return !e.fechada and !e.entregue and agora_ms - e.aberta_ms <= vida_ms(e.tipo);
    }

    pub fn fechar(e: *Entrega) void {
        e.fechada = true;
    }

    /// O que a página guardou para o lado nativo pegar: `<cap>:ok:<resposta>`,
    /// `<cap>:cancel:`, `<cap>:expired:`, `<cap>:error:` (captcha) ou `<cap>:token:<token>`
    /// (entrada). `uri`: onde a janelinha está agora. null = ignorado.
    pub fn aceitar(e: *Entrega, agora_ms: i64, uri: []const u8, corpo: []const u8) ?Resultado {
        if (!e.ativa(agora_ms) or !documento(e.tipo, uri)) return null;
        if (corpo.len > max_linha or corpo.len <= cap_len + 1) return null;
        if (!std.crypto.timing_safe.eql([cap_len]u8, corpo[0..cap_len].*, e.cap) or corpo[cap_len] != ':') return null;
        const msg = corpo[cap_len + 1 ..];
        const r: Resultado = switch (e.tipo) {
            .captcha => if (std.mem.startsWith(u8, msg, "ok:")) blk: {
                const k = msg[3..];
                if (!captcha.chaveOk(k)) return null;
                break :blk .{ .captcha = k };
            } else if (std.mem.eql(u8, msg, "cancel:"))
                .{ .nao = .cancelado }
            else if (std.mem.eql(u8, msg, "expired:"))
                .{ .nao = .expirou }
            else if (std.mem.eql(u8, msg, "error:"))
                .{ .nao = .falhou }
            else
                return null,
            .login => if (std.mem.startsWith(u8, msg, "token:")) blk: {
                const tk = msg[6..];
                if (!tokenOk(tk)) return null;
                break :blk .{ .token = tk };
            } else return null,
        };
        e.entregue = true;
        return r;
    }

    /// Na entrada: o `Authorization` de um pedido que a própria página fez à API do
    /// Discord (o lado nativo vê o pedido sair). `pedido`: o endereço do pedido; `uri`: onde a
    /// janelinha está.
    pub fn cabecalho(e: *Entrega, agora_ms: i64, pedido: []const u8, uri: []const u8, valor: []const u8) ?Resultado {
        if (e.tipo != .login or !e.ativa(agora_ms)) return null;
        if (!apiDiscord(pedido) or !origemDiscord(uri)) return null;
        const tk = std.mem.trim(u8, valor, " ");
        if (!tokenOk(tk)) return null;
        e.entregue = true;
        return .{ .token = tk };
    }

    /// Na entrada: a resposta de um pedido de entrada (`/auth/login`, `/auth/mfa/…`), vista
    /// pela página ou pelo lado nativo. Com o token, entrega na hora: a janelinha fecha antes
    /// de o app do Discord começar a carregar.
    pub fn resposta(e: *Entrega, arena: std.mem.Allocator, agora_ms: i64, url: []const u8, uri: []const u8, status: i64, corpo: []const u8) ?Resultado {
        if (e.tipo != .login or !e.ativa(agora_ms)) return null;
        if (!apiEntrada(url) or !origemDiscord(uri)) return null;
        switch (lerResposta(arena, status, corpo)) {
            .token => |tk| {
                e.entregue = true;
                return .{ .token = tk };
            },
            .mfa => e.mfa = true,
            .nada => {},
        }
        return null;
    }

    /// Na entrada: o documento de cima foi para `path` (pushState, replaceState, voltar ou
    /// uma navegação). Ainda numa rota de entrada, nada. Saiu dela: a pessoa entrou e o app do
    /// Discord vai carregar, então a janelinha acaba aqui: com o token que a página guardou
    /// (`guardado`, o `localStorage.token`), ou sem ele (`nao_capturou`).
    pub fn rota(e: *Entrega, arena: std.mem.Allocator, agora_ms: i64, path: []const u8, guardado: ?[]const u8) ?Resultado {
        if (e.tipo != .login or !e.ativa(agora_ms)) return null;
        if (rotaDeEntrada(path)) return null;
        e.entregue = true;
        if (guardado) |g| if (tokenGuardado(arena, g)) |tk| return .{ .token = tk };
        return .{ .nao = .nao_capturou };
    }

    /// Na entrada: um lote do que a página juntou (`<cap>:<json>` por linha, na ordem em
    /// que aconteceu). Linhas sem a capacidade, estragadas ou depois da entrega são ignoradas.
    /// Os textos do resultado apontam para `arena`.
    pub fn lote(e: *Entrega, arena: std.mem.Allocator, agora_ms: i64, uri: []const u8, texto: []const u8) ?Resultado {
        if (e.tipo != .login or texto.len > max_lote) return null;
        var it = std.mem.splitScalar(u8, texto, '\n');
        while (it.next()) |linha| {
            if (!e.ativa(agora_ms) or !origemDiscord(uri)) return null;
            if (linha.len <= cap_len + 1 or linha[cap_len] != ':') continue;
            if (!std.crypto.timing_safe.eql([cap_len]u8, linha[0..cap_len].*, e.cap)) continue;
            const m = std.json.parseFromSliceLeaky(Msg, arena, linha[cap_len + 1 ..], .{ .ignore_unknown_fields = true }) catch continue;
            const r = if (std.mem.eql(u8, m.k, "resposta"))
                e.resposta(arena, agora_ms, m.url orelse continue, uri, m.status orelse continue, m.corpo orelse continue)
            else if (std.mem.eql(u8, m.k, "cabecalho"))
                e.cabecalho(agora_ms, m.url orelse continue, uri, m.valor orelse continue)
            else if (std.mem.eql(u8, m.k, "rota"))
                e.rota(arena, agora_ms, m.path orelse continue, m.guardado)
            else
                null;
            if (r) |x| return x;
        }
        return null;
    }
};

// --- Fechar sem deixar nada para trás ------------------------------------------------------

/// A saída da janelinha, por qualquer caminho (entregou, cancelou, prazo, erro, entrada
/// fechada, sinal): uma vez só, para a página, termina o processo dela, fecha a janela e
/// espera o processo da página acabar (até `max_ms`) antes de sair. Nunca sobra um
/// WebKitWebProcess rodando o app do Discord sozinho.
pub const Desmonte = struct {
    fase: enum { rodando, desmontando, pronto } = .rodando,
    desde_ms: i64 = 0,
    /// O processo da página ainda não avisou que acabou.
    web_vivo: bool = true,

    pub const max_ms: i64 = 1500;

    /// Pede para sair. true só na primeira vez: quem chamou para a carga, termina o
    /// processo da página e fecha a janela; as outras vezes não fazem nada.
    pub fn pedir(d: *Desmonte, agora_ms: i64) bool {
        if (d.fase != .rodando) return false;
        d.fase = .desmontando;
        d.desde_ms = agora_ms;
        return true;
    }

    pub fn saindo(d: *const Desmonte) bool {
        return d.fase != .rodando;
    }

    /// O processo da página acabou (o "web-process-terminated").
    pub fn webTerminou(d: *Desmonte) void {
        d.web_vivo = false;
    }

    /// A cada volta do laço: true quando já dá para sair (o processo da página acabou, ou
    /// passou do tempo; quem chamou mata o grupo de processos antes de sair).
    pub fn podeSair(d: *Desmonte, agora_ms: i64) bool {
        switch (d.fase) {
            .rodando => return false,
            .pronto => return true,
            .desmontando => {},
        }
        if (d.web_vivo and agora_ms - d.desde_ms < max_ms) return false;
        d.fase = .pronto;
        return true;
    }
};

// --- O ambiente da janelinha ---------------------------------------------------------

/// O que a janelinha herda do ambiente do app: só o que o WebKitGTK (ou o WebView2) e o
/// GTK precisam para abrir na tela certa, no idioma certo e com o tema e os ajustes de
/// renderização de quem usa. Nada de token, chave de API ou o resto do que o terminal de
/// quem abriu o app tinha.
const env_linux = [_][]const u8{
    // A tela e o barramento da sessão (o portal, o a11y, o tema).
    "DISPLAY",
    "WAYLAND_DISPLAY",
    "WAYLAND_SOCKET",
    "XAUTHORITY",
    "XDG_RUNTIME_DIR",
    "XDG_SESSION_TYPE",
    "XDG_CURRENT_DESKTOP",
    "XDG_SESSION_DESKTOP",
    "DBUS_SESSION_BUS_ADDRESS",
    "GDK_BACKEND",
    "GDK_SCALE",
    "GDK_DPI_SCALE",
    "GTK_THEME",
    "GTK_A11Y",
    "NO_AT_BRIDGE",
    "XCURSOR_THEME",
    "XCURSOR_SIZE",
    "QT_SCALE_FACTOR",
    // Onde moram as coisas: casa, cache do WebKit, esquemas do GSettings, fontes, ícones.
    "HOME",
    "PATH",
    "USER",
    "LOGNAME",
    "XDG_DATA_DIRS",
    "XDG_CONFIG_DIRS",
    "XDG_DATA_HOME",
    "XDG_CONFIG_HOME",
    "XDG_CACHE_HOME",
    "XDG_STATE_HOME",
    "GSETTINGS_SCHEMA_DIR",
    "FONTCONFIG_FILE",
    "FONTCONFIG_PATH",
    "TMPDIR",
    "TZ",
    // Idioma.
    "LANG",
    "LANGUAGE",
    // Placa de vídeo (quem precisa forçar o software, ou outro driver, para o WebKit abrir).
    "LIBGL_ALWAYS_SOFTWARE",
    "__GLX_VENDOR_LIBRARY_NAME",
    "__EGL_VENDOR_LIBRARY_FILENAMES",
    "LD_LIBRARY_PATH",
    // Certificados fora do lugar de sempre.
    "SSL_CERT_FILE",
    "SSL_CERT_DIR",
    // A saída de erro dela junto da do app (platform/webview_proc.zig).
    "LARPER_WEBVIEW_DEBUG",
};
/// O mesmo, por prefixo: LC_ALL, LC_MESSAGES…; os ajustes do WebKit (WEBKIT_DISABLE_*) e do Mesa.
const env_linux_prefixos = [_][]const u8{ "LC_", "WEBKIT_", "MESA_" };

/// No Windows (os nomes não diferenciam maiúsculas): o sistema, o perfil (onde o WebView2
/// guarda os dados dele) e onde o runtime do Edge está.
const env_windows = [_][]const u8{
    "SystemRoot",
    "SystemDrive",
    "WINDIR",
    "ComSpec",
    "PATH",
    "PATHEXT",
    "TEMP",
    "TMP",
    "USERPROFILE",
    "APPDATA",
    "LOCALAPPDATA",
    "HOMEDRIVE",
    "HOMEPATH",
    "USERNAME",
    "USERDOMAIN",
    "ProgramFiles",
    "ProgramFiles(x86)",
    "ProgramW6432",
    "CommonProgramFiles",
    "CommonProgramFiles(x86)",
    "ProgramData",
    "PROCESSOR_ARCHITECTURE",
    "NUMBER_OF_PROCESSORS",
    "OS",
    "LARPER_WEBVIEW_DEBUG",
};
/// As opções do próprio WebView2 (WEBVIEW2_BROWSER_EXECUTABLE_FOLDER e afins).
const env_windows_prefixos = [_][]const u8{"WEBVIEW2_"};

/// A variável `nome` vai para a janelinha?
pub fn ambienteMantido(nome: []const u8, windows: bool) bool {
    if (windows) {
        for (env_windows) |k| if (std.ascii.eqlIgnoreCase(nome, k)) return true;
        for (env_windows_prefixos) |p| if (std.ascii.startsWithIgnoreCase(nome, p)) return true;
        return false;
    }
    for (env_linux) |k| if (std.mem.eql(u8, nome, k)) return true;
    for (env_linux_prefixos) |p| if (std.mem.startsWith(u8, nome, p)) return true;
    return false;
}

// --- Os argumentos do Chromium (WebView2) ----------------------------------------------

/// O gateway do Discord não resolve na janelinha (#62): o app do Discord que vem com a página
/// de entrada mandaria o IDENTIFY com o token novo e levaria a renovação dele, e o token do
/// larperCord morreria segundos depois. O login.js já barra o WebSocket da página; isto pega o
/// que escapasse dele (um worker, por exemplo). Com proxy, quem resolve o nome é o proxy e a
/// regra não vale: aí fica só o login.js. Vale também no captcha (a página dele é nossa e não
/// conecta em nada do Discord): os mesmos argumentos nas duas evitam o WebView2 recusar o
/// ambiente por argumentos diferentes na mesma pasta de dados.
pub const regras_gateway = "--host-resolver-rules=\"MAP gateway.discord.gg ~NOTFOUND, MAP gateway-*.discord.gg ~NOTFOUND\"";

/// O proxy das Configurações → Rede como o Chromium aceita: sem login e senha (o WebView2 não
/// aceita eles aí), e o socks5h vira socks5 (o Chromium já resolve o nome no proxy).
pub const ProxyChromium = struct { esquema: []const u8, resto: []const u8, tinha_senha: bool };

pub fn proxyChromium(p: []const u8) ?ProxyChromium {
    if (p.len == 0) return null;
    const sep = std.mem.indexOf(u8, p, "://") orelse return null;
    const esquema = if (std.ascii.eqlIgnoreCase(p[0..sep], "socks5h")) "socks5" else p[0..sep];
    var resto = std.mem.trimEnd(u8, p[sep + 3 ..], "/");
    var senha = false;
    if (std.mem.lastIndexOfScalar(u8, resto, '@')) |at| {
        senha = true;
        resto = resto[at + 1 ..];
    }
    return .{ .esquema = esquema, .resto = resto, .tinha_senha = senha };
}

/// Os argumentos do navegador: as regras do gateway e, com proxy, `--proxy-server`. Um proxy
/// que não cabe fica de fora, como antes.
pub fn argumentosNavegador(buf: []u8, proxy: []const u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll(regras_gateway) catch return "";
    const sem_proxy = w.end;
    if (proxyChromium(proxy)) |p| w.print(" --proxy-server=\"{s}://{s}\"", .{ p.esquema, p.resto }) catch {
        w.end = sem_proxy;
    };
    return w.buffered();
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

/// `n` vezes o byte `ch` (para os testes).
fn rep(comptime ch: u8, comptime n: usize) *const [n]u8 {
    const a: [n]u8 = @splat(ch);
    return &a;
}

/// Um token de mentira com o formato que `tokenOk` aceita (nunca um de verdade; montado em
/// pedaços, para o arquivo não ter um texto com cara de token).
const token_teste = "TESTE" ++ rep('0', 22) ++ "." ++ rep('A', 6) ++ "." ++ rep('z', 37) ++ "_-";

test "webview: o pedido vai e volta em JSON" {
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try escreverPedido(&w, .{
        .tipo = .captcha,
        .titulo = "Verificação \"segura\" — 確認",
        .sitekey = "a9b5fb07-92ff-493f-86fe-352a2803b3df",
        .rqdata = "Zm9v+/=",
        .invisivel = true,
        .proxy = "socks5h://127.0.0.1:9050",
        .textos = .{ .carregando = "Carregando…", .botao = "Começar" },
    });
    const linha = w.buffered();
    try t.expect(std.mem.indexOfScalar(u8, linha, '\n') == null);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const p = lerPedido(arena.allocator(), linha).?;
    try t.expectEqual(Tipo.captcha, p.tipo);
    try t.expectEqualStrings("Verificação \"segura\" — 確認", p.titulo);
    try t.expectEqualStrings("a9b5fb07-92ff-493f-86fe-352a2803b3df", p.sitekey);
    try t.expectEqualStrings("Zm9v+/=", p.rqdata);
    try t.expect(p.invisivel);
    try t.expectEqualStrings("socks5h://127.0.0.1:9050", p.proxy);
    try t.expectEqualStrings("Começar", p.textos.botao);

    const l2 = lerPedido(arena.allocator(), "{\"tipo\":\"login\",\"escuro\":false,\"campo_novo\":1}").?;
    try t.expectEqual(Tipo.login, l2.tipo);
    try t.expect(!l2.escuro);
}

test "webview: pedido estragado não abre janela" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(lerPedido(a, "") == null);
    try t.expect(lerPedido(a, "{") == null);
    try t.expect(lerPedido(a, "{\"tipo\":\"outra\"}") == null);
    // Captcha sem chave do site, ou com uma que iria parar no script da página.
    try t.expect(lerPedido(a, "{\"tipo\":\"captcha\"}") == null);
    try t.expect(lerPedido(a, "{\"tipo\":\"captcha\",\"sitekey\":\"a'};alert(1)//\"}") == null);
    try t.expect(lerPedido(a, "{\"tipo\":\"captcha\",\"sitekey\":\"abc\",\"rqdata\":\"a b\"}") == null);
    // A entrada não leva desafio.
    try t.expect(lerPedido(a, "{\"tipo\":\"login\",\"sitekey\":\"abc\"}") == null);
    // Título com quebra de linha ou grande demais; proxy com espaço.
    try t.expect(lerPedido(a, "{\"tipo\":\"login\",\"titulo\":\"a\\nb\"}") == null);
    try t.expect(lerPedido(a, "{\"tipo\":\"login\",\"proxy\":\"http://a b\"}") == null);
    var big: [800]u8 = @splat('x');
    var lb: [1000]u8 = undefined;
    const longo = try std.fmt.bufPrint(&lb, "{{\"tipo\":\"login\",\"titulo\":\"{s}\"}}", .{&big});
    try t.expect(lerPedido(a, longo) == null);
}

test "webview: o resultado vai e volta numa linha" {
    var buf: [max_linha]u8 = undefined;
    const l1 = escreverResultado(&buf, .{ .captcha = "P1_eyJ0eXAi.abc-def" });
    try t.expectEqualStrings("{\"ok\":true,\"captcha\":\"P1_eyJ0eXAi.abc-def\"}\n", l1);
    try t.expectEqualStrings("P1_eyJ0eXAi.abc-def", lerResultado(l1[0 .. l1.len - 1]).?.captcha);

    const l2 = escreverResultado(&buf, .{ .token = token_teste });
    try t.expectEqualStrings(token_teste, lerResultado(l2[0 .. l2.len - 1]).?.token);

    const l3 = escreverResultado(&buf, .{ .nao = .sem_webview });
    try t.expectEqualStrings("{\"ok\":false,\"why\":\"sem_webview\"}\n", l3);
    try t.expectEqual(Porque.sem_webview, lerResultado(l3[0 .. l3.len - 1]).?.nao);

    // O que não passa nas regras nem sai: vira "falhou".
    const l4 = escreverResultado(&buf, .{ .token = "curto" });
    try t.expectEqual(Porque.falhou, lerResultado(l4[0 .. l4.len - 1]).?.nao);
    const l5 = escreverResultado(&buf, .{ .captcha = "a\"b" });
    try t.expectEqual(Porque.falhou, lerResultado(l5[0 .. l5.len - 1]).?.nao);

    // Do outro lado, só o que a janelinha escreveria.
    try t.expect(lerResultado("{\"ok\":true}") == null);
    try t.expect(lerResultado("{\"ok\":true,\"token\":\"x\"}") == null);
    try t.expect(lerResultado("{\"ok\":true,\"captcha\":\"a\",\"token\":\"" ++ token_teste ++ "\"}") == null);
    try t.expect(lerResultado("{\"ok\":false,\"why\":\"outro\"}") == null);
    try t.expect(lerResultado("{\"ok\":true,\"captcha\":\"a\\u0020b\"}") == null);
    try t.expect(lerResultado("não é json") == null);
}

test "webview: a espera pega a primeira linha, com prazo e cancelamento" {
    // Em pedaços, com \r\n.
    var e = Espera.init(1000, .captcha);
    try t.expect(e.feed("{\"ok\":true,") == null);
    try t.expect(e.tick(2000) == null);
    const f = e.feed("\"captcha\":\"abc\"}\r\nlixo depois").?;
    try t.expectEqualStrings("abc", f.veio.captcha);
    // Depois do fim, nada muda: nem prazo, nem cancelamento, nem mais bytes.
    try t.expectEqualStrings("abc", e.tick(std.math.maxInt(i64)).?.veio.captcha);
    try t.expectEqualStrings("abc", e.cancel().veio.captcha);
    e.limpar();

    // O prazo: o da janelinha e uma folga.
    var p = Espera.init(0, .login);
    try t.expect(p.tick(vida_ms(.login)) == null);
    try t.expect(p.tick(vida_ms(.login) + 15_000).? == .prazo);
    try t.expect(p.feed("{\"ok\":false,\"why\":\"cancelado\"}\n").? == .prazo);

    // Cancelado pelo app.
    var c = Espera.init(0, .captcha);
    try t.expect(c.cancel() == .cancelado);
    try t.expect(c.feed("{\"ok\":false,\"why\":\"falhou\"}\n").? == .cancelado);

    // Saiu sem escrever; saiu no meio da linha (sem \n, mas inteira); lixo; linha enorme.
    var s = Espera.init(0, .captcha);
    try t.expect(s.eof() == .sumiu);
    var m = Espera.init(0, .captcha);
    try t.expect(m.feed("{\"ok\":false,\"why\":\"expirou\"}") == null);
    try t.expectEqual(Porque.expirou, m.eof().veio.nao);
    var g = Espera.init(0, .captcha);
    try t.expect(g.feed("Gtk-WARNING: algo\n").? == .estragado);
    var big = Espera.init(0, .captcha);
    const chunk: [1024]u8 = @splat('a');
    var fim: ?Fim = null;
    for (0..20) |_| fim = fim orelse big.feed(&chunk);
    try t.expect(fim.? == .estragado);
}

test "webview: endereços do Discord e do hCaptcha, sem pegadinhas" {
    try t.expect(origemDiscord("https://discord.com/login"));
    try t.expect(origemDiscord("https://discord.com"));
    try t.expect(origemDiscord("https://discord.com:443/channels/@me"));
    try t.expect(origemDiscord("https://DISCORD.COM/app?x=1#y"));
    for ([_][]const u8{
        "http://discord.com/login",
        "https://discord.com.evil.test/login",
        "https://evil.test/discord.com",
        "https://user@discord.com/login",
        "https://user:pw@discord.com/",
        "https://evil.test@discord.com/",
        "https://discord.com:444/login",
        "https://discord.com:/login",
        "https://discord.com:99999/",
        "https://discord.com./login",
        "https://xdiscord.com/",
        "https://discord.com\\@evil.test/",
        "https://disc%6Frd.com/",
        "https://discord.com /",
        "wss://discord.com/",
        "javascript:alert(1)",
        "data:text/html,<p>",
        "blob:https://discord.com/1234",
        "//discord.com/",
        "",
    }) |u| {
        if (origemDiscord(u)) {
            std.debug.print("passou: {s}\n", .{u});
            return error.TestUnexpectedResult;
        }
    }
    try t.expect(hcaptcha("https://hcaptcha.com/1/api.js"));
    try t.expect(hcaptcha("https://newassets.hcaptcha.com/captcha/v1/abc/static/hcaptcha.html#frame=checkbox"));
    try t.expect(hcaptcha("https://js.hcaptcha.com/1/api.js?onload=x"));
    for ([_][]const u8{
        "http://hcaptcha.com/",
        "https://hcaptcha.com.evil.test/",
        "https://evilhcaptcha.com/",
        "https://.hcaptcha.com/",
        "https://a..hcaptcha.com/",
        "https://user@hcaptcha.com/",
        "https://hcaptcha.com:8443/",
    }) |u| try t.expect(!hcaptcha(u));
}

test "webview: o que é pedido à API, e para onde cada janelinha navega" {
    try t.expect(apiDiscord("https://discord.com/api/v9/users/@me"));
    try t.expect(apiDiscord("https://discord.com/api/v10/science?x=1"));
    for ([_][]const u8{
        "https://discord.com/login",
        "https://discord.com/api/x/users",
        "https://discord.com/api/vx/users",
        "https://discord.com/api/v9",
        "https://discord.com/api/v9/",
        "https://discord.com/api/v12345/x",
        "http://discord.com/api/v9/users/@me",
        "https://discord.com.evil.test/api/v9/users/@me",
        "https://discord.com:444/api/v9/users/@me",
        "https://evil.test/https://discord.com/api/v9/x",
    }) |u| try t.expect(!apiDiscord(u));

    // Captcha: só a nossa página e o hCaptcha.
    try t.expect(navegacao(.captcha, pagina_captcha));
    try t.expect(navegacao(.captcha, "https://newassets.hcaptcha.com/captcha/v1/x"));
    try t.expect(navegacao(.captcha, "about:blank"));
    try t.expect(!navegacao(.captcha, "https://discord.com/login"));
    try t.expect(!navegacao(.captcha, "https://discord.com/channels/@me?next=1"));
    try t.expect(!navegacao(.captcha, "https://example.com/"));
    try t.expect(documento(.captcha, pagina_captcha));
    try t.expect(!documento(.captcha, "https://newassets.hcaptcha.com/x"));
    try t.expect(!documento(.captcha, "about:blank"));

    // Entrada: o Discord e o hCaptcha; o documento de cima, só o Discord.
    try t.expect(navegacao(.login, pagina_login));
    try t.expect(navegacao(.login, "https://discord.com/channels/@me"));
    try t.expect(navegacao(.login, "https://hcaptcha.com/checkbox"));
    try t.expect(!navegacao(.login, "https://support.discord.com/hc"));
    try t.expect(!navegacao(.login, "https://discord.gg/abc"));
    try t.expect(!navegacao(.login, "http://discord.com/login"));
    try t.expect(!navegacao(.login, "data:text/html,x"));
    try t.expect(documento(.login, "https://discord.com/app"));
    try t.expect(!documento(.login, "https://hcaptcha.com/"));
}

test "webview: a entrega confere capacidade, origem, prazo e formato, uma vez só" {
    var raw: [32]u8 = undefined;
    for (&raw, 0..) |*b, i| b.* = @intCast(i * 7 + 1);
    var cap: [cap_len]u8 = undefined;
    capacidade(&raw, &cap);
    try t.expectEqualStrings("01080f161d242b323940474e555c636a71787f868d949ba2a9b0b7bec5ccd3da", &cap);

    var e = Entrega.init(.captcha, &cap, 0);
    var b: [max_linha + 100]u8 = undefined;
    const ok = try std.fmt.bufPrint(&b, "{s}:ok:P1_resposta.x", .{&cap});
    // Outra página, outra capacidade, formato estranho: nada.
    try t.expect(e.aceitar(1, "https://discord.com/login", ok) == null);
    try t.expect(e.aceitar(1, "https://newassets.hcaptcha.com/x", ok) == null);
    var outra = cap;
    outra[0] = 'f';
    var b2: [200]u8 = undefined;
    try t.expect(e.aceitar(1, pagina_captcha, try std.fmt.bufPrint(&b2, "{s}:ok:P1_resposta.x", .{&outra})) == null);
    try t.expect(e.aceitar(1, pagina_captcha, try std.fmt.bufPrint(&b2, "{s}:ok:com espaço", .{&cap})) == null);
    try t.expect(e.aceitar(1, pagina_captcha, try std.fmt.bufPrint(&b2, "{s}:token:" ++ token_teste, .{&cap})) == null);
    try t.expect(e.aceitar(1, pagina_captcha, try std.fmt.bufPrint(&b2, "{s}ok:x", .{&cap})) == null);
    try t.expect(e.aceitar(1, pagina_captcha, cap[0..]) == null);
    // A certa, uma vez.
    try t.expectEqualStrings("P1_resposta.x", e.aceitar(1, pagina_captcha, ok).?.captcha);
    try t.expect(e.aceitar(2, pagina_captcha, ok) == null);

    // Cancelar, expirar e erro da página.
    var c = Entrega.init(.captcha, &cap, 0);
    try t.expectEqual(Porque.cancelado, c.aceitar(1, pagina_captcha, try std.fmt.bufPrint(&b2, "{s}:cancel:", .{&cap})).?.nao);
    var x = Entrega.init(.captcha, &cap, 0);
    try t.expectEqual(Porque.falhou, x.aceitar(1, pagina_captcha, try std.fmt.bufPrint(&b2, "{s}:error:", .{&cap})).?.nao);

    // Depois do prazo ou fechada: nada.
    var v = Entrega.init(.captcha, &cap, 0);
    try t.expect(v.aceitar(vida_ms(.captcha) + 1, pagina_captcha, ok) == null);
    var f = Entrega.init(.captcha, &cap, 0);
    f.fechar();
    try t.expect(f.aceitar(1, pagina_captcha, ok) == null);

    // Entrada: o token pela página, na origem do Discord.
    var l = Entrega.init(.login, &cap, 0);
    const tok = try std.fmt.bufPrint(&b, "{s}:token:" ++ token_teste, .{&cap});
    try t.expect(l.aceitar(1, "https://discord.com.evil.test/", tok) == null);
    try t.expect(l.aceitar(1, "https://hcaptcha.com/", tok) == null);
    try t.expect(l.aceitar(1, "https://discord.com/login", try std.fmt.bufPrint(&b2, "{s}:token:curto", .{&cap})) == null);
    try t.expect(l.aceitar(1, "https://discord.com/login", try std.fmt.bufPrint(&b2, "{s}:ok:abc", .{&cap})) == null);
    try t.expectEqualStrings(token_teste, l.aceitar(1, "https://discord.com/channels/@me", tok).?.token);
    try t.expect(l.aceitar(2, "https://discord.com/channels/@me", tok) == null);

    // Entrada: o Authorization de um pedido da página à API.
    var h = Entrega.init(.login, &cap, 0);
    try t.expect(h.cabecalho(1, "https://discord.com/login", "https://discord.com/login", token_teste) == null);
    try t.expect(h.cabecalho(1, "https://evil.test/api/v9/users/@me", "https://discord.com/login", token_teste) == null);
    try t.expect(h.cabecalho(1, "https://discord.com/api/v9/users/@me", "https://evil.test/", token_teste) == null);
    try t.expect(h.cabecalho(1, "https://discord.com/api/v9/users/@me", "https://discord.com/login", "undefined") == null);
    try t.expect(h.cabecalho(1, "https://discord.com/api/v9/users/@me", "https://discord.com/login", "Bot " ++ token_teste) == null);
    try t.expectEqualStrings(token_teste, h.cabecalho(1, "https://discord.com/api/v9/users/@me", "https://discord.com/app", token_teste).?.token);
    try t.expect(h.cabecalho(2, "https://discord.com/api/v9/users/@me", "https://discord.com/app", token_teste) == null);
    // O captcha não lê cabeçalho nenhum.
    var hc = Entrega.init(.captcha, &cap, 0);
    try t.expect(hc.cabecalho(1, "https://discord.com/api/v9/users/@me", "https://discord.com/app", token_teste) == null);
}

test "webview: o token de teste tem a cara certa e o resto não" {
    try t.expect(tokenOk(token_teste));
    try t.expect(!tokenOk(rep('a', 60)));
    try t.expect(!tokenOk("." ++ rep('a', 60)));
    try t.expect(!tokenOk(rep('a', 30) ++ "." ++ rep('a', 30) ++ "\""));
    try t.expect(!tokenOk(rep('a', 30) ++ ". " ++ rep('a', 30)));
    try t.expect(!tokenOk(rep('a', 100) ++ "." ++ rep('a', 100)));
}

// --- Testes da entrada com e-mail -----------------------------------------------------------

/// Uma linha como a página manda: a capacidade e o JSON da mensagem.
fn linhaTeste(arena: std.mem.Allocator, cap: *const [cap_len]u8, m: Msg) ![]const u8 {
    const json = try std.json.Stringify.valueAlloc(arena, m, .{ .emit_null_optional_fields = false });
    return std.fmt.allocPrint(arena, "{s}:{s}", .{ cap, json });
}

fn capTeste() [cap_len]u8 {
    var raw: [32]u8 = undefined;
    for (&raw, 0..) |*b, i| b.* = @intCast(i * 5 + 3);
    var cap: [cap_len]u8 = undefined;
    capacidade(&raw, &cap);
    return cap;
}

test "webview: entrada sem segundo fator, o token vem na resposta do login" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cap = capTeste();
    var e = Entrega.init(.login, &cap, 0);
    const corpo = "{\"user_id\":\"1\",\"token\":\"" ++ token_teste ++ "\",\"user_settings\":{\"locale\":\"pt-BR\",\"theme\":\"dark\"}}";
    const l = try linhaTeste(a, &cap, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/login", .status = 200, .corpo = corpo });
    try t.expectEqualStrings(token_teste, e.lote(a, 1, pagina_login, l).?.token);
    // Entregou: o resto (a rota que veio depois, outro token) não muda nada.
    const depois = try linhaTeste(a, &cap, .{ .k = "rota", .path = "/channels/@me" });
    try t.expect(e.lote(a, 2, "https://discord.com/channels/@me", depois) == null);
}

test "webview: entrada com segundo fator, login, código e o token na resposta do mfa" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cap = capTeste();
    var e = Entrega.init(.login, &cap, 0);
    // Senha errada, depois captcha: nada.
    const errada = try linhaTeste(a, &cap, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/login", .status = 400, .corpo = "{\"code\":50035,\"errors\":{}}" });
    try t.expect(e.lote(a, 1, pagina_login, errada) == null);
    const cap400 = try linhaTeste(a, &cap, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/login", .status = 400, .corpo = "{\"captcha_key\":[\"captcha-required\"],\"captcha_sitekey\":\"x\"}" });
    try t.expect(e.lote(a, 2, pagina_login, cap400) == null);
    // O login pede o segundo fator.
    const login = try linhaTeste(a, &cap, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/login", .status = 200, .corpo = "{\"user_id\":\"1\",\"mfa\":true,\"sms\":false,\"ticket\":\"WzEsIm1mYSJd.abc\",\"backup\":true,\"totp\":true,\"webauthn\":null,\"token\":null}" });
    try t.expect(e.lote(a, 3, pagina_login, login) == null);
    try t.expect(e.mfa);
    // Código errado (400), depois o certo: o token.
    const ruim = try linhaTeste(a, &cap, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/mfa/totp", .status = 400, .corpo = "{\"message\":\"Invalid two-factor code\",\"code\":60008}" });
    const boa = try linhaTeste(a, &cap, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/mfa/totp", .status = 200, .corpo = "{\"token\":\"" ++ token_teste ++ "\",\"user_settings\":{\"locale\":\"en-US\"}}" });
    const juntas = try std.fmt.allocPrint(a, "{s}\n{s}", .{ ruim, boa });
    try t.expectEqualStrings(token_teste, e.lote(a, 4, pagina_login, juntas).?.token);
}

test "webview: entrou sem token visto, o que a página guardou, ou falha clara" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cap = capTeste();
    // Ainda na entrada: nada (o replaceState do próprio /login, o passo do código).
    var e = Entrega.init(.login, &cap, 0);
    for ([_][]const u8{ "/login", "/login?redirect_to=%2Fchannels%2F%40me", "/login/handoff", "/register", "/mfa" }) |p| {
        const l = try linhaTeste(a, &cap, .{ .k = "rota", .path = p });
        try t.expect(e.lote(a, 1, pagina_login, l) == null);
    }
    // pushState para o app: o token que a página guardou no localStorage (em JSON).
    const guardado = "\"" ++ token_teste ++ "\"";
    const l1 = try linhaTeste(a, &cap, .{ .k = "rota", .path = "/channels/@me", .guardado = guardado });
    try t.expectEqualStrings(token_teste, e.lote(a, 2, "https://discord.com/channels/@me", l1).?.token);

    // Sem nada guardado: falha, e a janelinha fecha mesmo assim.
    var f = Entrega.init(.login, &cap, 0);
    const l2 = try linhaTeste(a, &cap, .{ .k = "rota", .path = "/app" });
    try t.expectEqual(Porque.nao_capturou, f.lote(a, 2, "https://discord.com/app", l2).?.nao);
    // Guardado estragado (sem aspas, curto, com espaço): também falha.
    for ([_][]const u8{ token_teste, "\"curto\"", "\"a b\"", "null", "" }) |g| {
        var x = Entrega.init(.login, &cap, 0);
        const l = try linhaTeste(a, &cap, .{ .k = "rota", .path = "/channels/@me", .guardado = g });
        try t.expectEqual(Porque.nao_capturou, x.lote(a, 2, "https://discord.com/channels/@me", l).?.nao);
    }
}

test "webview: o lote só aceita o que é da página certa" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cap = capTeste();
    var e = Entrega.init(.login, &cap, 0);
    const corpo = "{\"token\":\"" ++ token_teste ++ "\"}";
    // Outra capacidade, sem os dois pontos, JSON estragado, tipo desconhecido.
    var outra = cap;
    outra[5] = if (outra[5] == 'a') 'b' else 'a';
    const l_outra = try linhaTeste(a, &outra, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/login", .status = 200, .corpo = corpo });
    try t.expect(e.lote(a, 1, pagina_login, l_outra) == null);
    try t.expect(e.lote(a, 1, pagina_login, try std.fmt.allocPrint(a, "{s}{{}}", .{&cap})) == null);
    try t.expect(e.lote(a, 1, pagina_login, try std.fmt.allocPrint(a, "{s}:{{\"k\":", .{&cap})) == null);
    try t.expect(e.lote(a, 1, pagina_login, try linhaTeste(a, &cap, .{ .k = "outra", .corpo = corpo })) == null);
    // Um pedido que não é de entrada (o token num perfil, num webhook…), ou fora do Discord.
    for ([_][]const u8{
        "https://discord.com/api/v9/users/@me",
        "https://discord.com/api/v9/auth/logout",
        "https://discord.com/api/v9/auth/mfa/",
        "https://discord.com/api/v9/auth/mfa/totp/x",
        "https://discord.com.evil.test/api/v9/auth/login",
        "http://discord.com/api/v9/auth/login",
        "https://evil.test/api/v9/auth/login",
    }) |u| try t.expect(e.lote(a, 1, pagina_login, try linhaTeste(a, &cap, .{ .k = "resposta", .url = u, .status = 200, .corpo = corpo })) == null);
    // A janelinha fora do Discord, ou depois do prazo.
    const boa = try linhaTeste(a, &cap, .{ .k = "resposta", .url = "https://discord.com/api/v9/auth/login", .status = 200, .corpo = corpo });
    try t.expect(e.lote(a, 1, "https://hcaptcha.com/", boa) == null);
    try t.expect(e.lote(a, vida_ms(.login) + 1, pagina_login, boa) == null);
    // O captcha não lê lote nenhum.
    var c = Entrega.init(.captcha, &cap, 0);
    try t.expect(c.lote(a, 1, pagina_captcha, boa) == null);
    // E a certa, por fim.
    try t.expectEqualStrings(token_teste, e.lote(a, 2, pagina_login, boa).?.token);
}

test "webview: rotas da entrada, do app e os pedidos de entrada" {
    try t.expect(rotaDeEntrada("/login"));
    try t.expect(rotaDeEntrada("/login?x=1"));
    try t.expect(!rotaDeEntrada("/loginx"));
    try t.expect(!rotaDeEntrada("/channels/@me"));
    try t.expect(!rotaDeEntrada("/"));
    try t.expect(rotaDoApp("/channels/@me"));
    try t.expect(rotaDoApp("/channels/1/2"));
    try t.expect(rotaDoApp("/app"));
    try t.expect(rotaDoApp("/app?x"));
    try t.expect(!rotaDoApp("/application"));
    try t.expect(!rotaDoApp("/login"));
    try t.expectEqualStrings("/channels/@me", caminho("https://discord.com/channels/@me?x=1"));
    try t.expectEqualStrings("", caminho("https://evil.test/channels/@me"));
    try t.expect(apiEntrada("https://discord.com/api/v9/auth/login"));
    try t.expect(apiEntrada("https://discord.com/api/v10/auth/mfa/totp"));
    try t.expect(apiEntrada("https://discord.com/api/v9/auth/mfa/webauthn?x=1"));
    try t.expect(!apiEntrada("https://discord.com/api/v9/auth/register"));
    try t.expect(!apiEntrada("https://discord.com/api/v9/auth/login/x"));
    try t.expect(!apiEntrada("https://discord.com/api/v9/auth/mfa/TOTP"));
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(lerResposta(a, 200, "{\"token\":\"" ++ token_teste ++ "\"}") == .token);
    try t.expect(lerResposta(a, 200, "{\"mfa\":true,\"ticket\":\"x\",\"token\":null}") == .mfa);
    try t.expect(lerResposta(a, 200, "{\"mfa\":true}") == .nada);
    try t.expect(lerResposta(a, 201, "{\"token\":\"" ++ token_teste ++ "\"}") == .nada);
    try t.expect(lerResposta(a, 200, "[1]") == .nada);
    try t.expect(lerResposta(a, 200, "{\"token\":\"curto\"}") == .nada);
}

test "webview: o desmonte é um só, espera o processo da página e tem teto" {
    var d: Desmonte = .{};
    try t.expect(!d.saindo());
    try t.expect(!d.podeSair(10));
    // O primeiro pedido desmonta; os outros (o cancelamento depois da entrega, o sinal, a
    // entrada fechada) não fazem nada de novo.
    try t.expect(d.pedir(100));
    try t.expect(d.saindo());
    try t.expect(!d.pedir(110));
    try t.expect(!d.pedir(5000));
    // Espera o processo da página…
    try t.expect(!d.podeSair(200));
    d.webTerminou();
    try t.expect(d.podeSair(201));
    try t.expect(d.podeSair(202));

    // …ou o teto, se ele não avisar.
    var e: Desmonte = .{};
    try t.expect(e.pedir(0));
    try t.expect(!e.podeSair(Desmonte.max_ms - 1));
    try t.expect(e.podeSair(Desmonte.max_ms));

    // O processo da página caiu antes de alguém pedir para sair: sai assim que pedir.
    var f: Desmonte = .{};
    f.webTerminou();
    try t.expect(!f.podeSair(0));
    try t.expect(f.pedir(0));
    try t.expect(f.podeSair(0));
}

test "webview: o ambiente da janelinha só leva o que ela precisa" {
    for ([_][]const u8{ "DISPLAY", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR", "HOME", "LANG", "LC_ALL", "LC_MESSAGES", "DBUS_SESSION_BUS_ADDRESS", "XDG_DATA_DIRS", "XDG_CONFIG_HOME", "GDK_BACKEND", "PATH", "XAUTHORITY", "WEBKIT_DISABLE_DMABUF_RENDERER" }) |k|
        try t.expect(ambienteMantido(k, false));
    for ([_][]const u8{ "LARPER_TOKEN", "DISCORD_TOKEN", "AWS_SECRET_ACCESS_KEY", "GITHUB_TOKEN", "SSH_AUTH_SOCK", "LD_PRELOAD", "display", "LCX", "HISTFILE" }) |k|
        try t.expect(!ambienteMantido(k, false));
    for ([_][]const u8{ "SystemRoot", "SYSTEMROOT", "windir", "LOCALAPPDATA", "APPDATA", "TEMP", "TMP", "USERPROFILE", "Path", "WEBVIEW2_USER_DATA_FOLDER" }) |k|
        try t.expect(ambienteMantido(k, true));
    for ([_][]const u8{ "LARPER_TOKEN", "DISPLAY", "GITHUB_TOKEN" }) |k|
        try t.expect(!ambienteMantido(k, true));
}

test "webview: o Chromium não acha o gateway do Discord, com ou sem proxy (#62)" {
    var b: [600]u8 = undefined;
    try t.expectEqualStrings(regras_gateway, argumentosNavegador(&b, ""));
    try t.expect(std.mem.indexOf(u8, regras_gateway, "MAP gateway.discord.gg ~NOTFOUND") != null);
    try t.expect(std.mem.indexOf(u8, regras_gateway, "MAP gateway-*.discord.gg ~NOTFOUND") != null);
    // O QR da página (remote-auth-gateway) e o resto do Discord continuam resolvendo.
    try t.expect(std.mem.indexOf(u8, regras_gateway, "remote-auth") == null);
    try t.expect(std.mem.indexOf(u8, regras_gateway, "MAP *") == null);
    try t.expectEqualStrings(regras_gateway ++ " --proxy-server=\"socks5://127.0.0.1:1080\"", argumentosNavegador(&b, "socks5h://127.0.0.1:1080/"));
    try t.expectEqualStrings(regras_gateway ++ " --proxy-server=\"http://proxy.lan:3128\"", argumentosNavegador(&b, "http://eu:senha@proxy.lan:3128"));
    try t.expect(proxyChromium("http://eu:senha@proxy.lan:3128").?.tinha_senha);
    try t.expect(!proxyChromium("socks5://h:1").?.tinha_senha);
    try t.expect(proxyChromium("sem-esquema:1") == null);
    try t.expectEqualStrings(regras_gateway, argumentosNavegador(&b, "sem-esquema:1"));
    // O proxy que não cabe fica de fora; as regras, nunca.
    var pequeno: [regras_gateway.len + 10]u8 = undefined;
    try t.expectEqualStrings(regras_gateway, argumentosNavegador(&pequeno, "http://proxy.muito.longo.lan:3128"));
}
