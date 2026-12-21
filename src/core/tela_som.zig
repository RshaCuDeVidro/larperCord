//! O porquê do som da tela (o "compartilhar o som"), sem sistema nem SDL (testável): onde a
//! captura não abriu ou parou no meio (o passo e o código: o HRESULT do WASAPI no Windows, o
//! erro do PipeWire no Linux), como ela abriu, quando abrir de novo depois de parar, e os
//! contadores do registro de depuração (Configurações → Avançado → Registro de depuração).
//!
//! Tudo em memória fixa: o motivo passa da thread da tela para a interface por cópia, e os
//! contadores são atômicos (a captura do PipeWire, a thread da tela e a de voz somam neles).
const std = @import("std");

/// O passo que recusou o som (ou em que ele parou no meio).
pub const Passo = enum(u8) {
    nenhum,
    // Windows: o loopback de processos sem a árvore do larperCord (do build 20348 em diante).
    windows_antigo,
    // Windows, a janela compartilhada cujo programa não vai sozinho (core/som_app.zig
    // `daJanela`): é de quem abriu o larperCord (incluir a árvore dele pegaria a call), é a
    // moldura de um app da loja sem o app dentro, ou não disse de quem é.
    janela_ancestral,
    moldura_sem_app,
    janela_sem_app,
    carregar_mmdevapi,
    achar_ativacao,
    ativacao,
    ativacao_demorou,
    resultado_ativacao,
    query_interface,
    // Windows: a saída padrão inteira, e o resto do caminho dos dois jeitos.
    enumerador,
    saida_padrao,
    ativar_cliente,
    formato_mix,
    initialize,
    evento,
    criar_evento,
    get_service,
    formato,
    start,
    // Windows: no meio da transmissão (na thread da captura).
    proximo_pacote,
    get_buffer,
    espera,
    // Linux (o PipeWire).
    carregar_pipewire,
    loop,
    conectar,
    propriedades,
    stream_new,
    pod,
    stream_connect,
    thread_start,
    stream_erro,
    desconectou,
    /// Linux, o som de um programa só: o registro do PipeWire (onde aparecem os streams).
    registro,
    // Os dois.
    memoria,
    thread,

    /// O nome técnico (a função do sistema, como na documentação dele): é o que aparece no
    /// painel e no registro, igual em todo idioma.
    pub fn nome(p: Passo) []const u8 {
        return switch (p) {
            .nenhum => "-",
            .windows_antigo => "Windows build < 20348",
            .janela_ancestral => "window owner is a parent of larperCord (pid)",
            .moldura_sem_app => "ApplicationFrameHost without the app window",
            .janela_sem_app => "GetWindowThreadProcessId",
            .carregar_mmdevapi => "LoadLibrary mmdevapi.dll",
            .achar_ativacao => "GetProcAddress ActivateAudioInterfaceAsync",
            .ativacao => "ActivateAudioInterfaceAsync",
            .ativacao_demorou => "ActivateAudioInterfaceAsync timeout (5 s)",
            .resultado_ativacao => "GetActivateResult",
            .query_interface => "QueryInterface IAudioClient",
            .enumerador => "CoCreateInstance MMDeviceEnumerator",
            .saida_padrao => "GetDefaultAudioEndpoint",
            .ativar_cliente => "IMMDevice::Activate",
            .formato_mix => "GetMixFormat",
            .initialize => "IAudioClient::Initialize",
            .evento => "SetEventHandle",
            .criar_evento => "CreateEventW",
            .get_service => "GetService IAudioCaptureClient",
            .formato => "mix format",
            .start => "IAudioClient::Start",
            .proximo_pacote => "GetNextPacketSize",
            .get_buffer => "IAudioCaptureClient::GetBuffer",
            .espera => "WaitForMultipleObjects",
            .carregar_pipewire => "dlopen libpipewire-0.3.so.0",
            .loop => "pw_thread_loop_new",
            .conectar => "pw_context_connect",
            .propriedades => "pw_properties_new_string",
            .stream_new => "pw_stream_new",
            .pod => "audio format pod",
            .stream_connect => "pw_stream_connect",
            .thread_start => "pw_thread_loop_start",
            .stream_erro => "PipeWire stream error",
            .desconectou => "PipeWire stream unconnected",
            .registro => "pw_core_get_registry",
            .memoria => "out of memory",
            .thread => "capture thread",
        };
    }

    /// O código desse passo é um HRESULT (vai em hexadecimal); o build do Windows e o erro
    /// do PipeWire vão em decimal.
    pub fn hresult(p: Passo) bool {
        const i = @intFromEnum(p);
        return i >= @intFromEnum(Passo.carregar_mmdevapi) and i <= @intFromEnum(Passo.espera);
    }
};

/// O HRESULT de um erro do Win32 (o GetLastError): HRESULT_FROM_WIN32.
pub fn deWin32(err: u32) i32 {
    if (err == 0) return 0;
    return @bitCast((err & 0xFFFF) | 0x8007_0000);
}

/// Um WAVEFORMATEX (mmreg.h), lido dos bytes: o formato da mistura do Windows, que o loopback
/// da saída padrão usa como vem.
pub const Wave = struct {
    tag: u16,
    canais: u16,
    hz: u32,
    bits: u16,
    float: bool,

    /// O que a captura converte: float de 32 bits ou PCM de 16.
    pub fn aceito(wv: Wave) bool {
        return (wv.float and wv.bits == 32) or (!wv.float and wv.bits == 16);
    }
};

pub const wave_pcm: u16 = 1;
pub const wave_float: u16 = 3;
pub const wave_extensible: u16 = 0xFFFE;

/// O formato em `b` (o WAVEFORMATEX e, no WAVEFORMATEXTENSIBLE, o subtipo, que começa no
/// byte 24: o primeiro número do GUID é 3 no float). null: curto demais.
pub fn leWave(b: []const u8) ?Wave {
    if (b.len < 16) return null;
    const tag = std.mem.readInt(u16, b[0..2], .little);
    var float = tag == wave_float;
    if (tag == wave_extensible) {
        if (b.len < 28) return null;
        float = std.mem.readInt(u32, b[24..28], .little) == wave_float;
    }
    return .{
        .tag = tag,
        .canais = std.mem.readInt(u16, b[2..4], .little),
        .hz = std.mem.readInt(u32, b[4..8], .little),
        .bits = std.mem.readInt(u16, b[14..16], .little),
        .float = float,
    };
}

/// O que o loopback de processos pede, nesta ordem (cada tentativa num cliente novo): float
/// de 32 bits e, recusado, PCM de 16, os dois a 48 kHz estéreo (o Windows converte).
pub const pedidos = [_]Wave{
    .{ .tag = wave_float, .canais = 2, .hz = 48000, .bits = 32, .float = true },
    .{ .tag = wave_pcm, .canais = 2, .hz = 48000, .bits = 16, .float = false },
};

/// Os HRESULTs que o caminho do som pode devolver, com o nome do cabeçalho (audioclient.h,
/// winerror.h): quem lê o registro não precisa procurar o número.
const nomes_hr = [_]struct { hr: u32, nome: []const u8 }{
    .{ .hr = 0x8889_0001, .nome = "AUDCLNT_E_NOT_INITIALIZED" },
    .{ .hr = 0x8889_0002, .nome = "AUDCLNT_E_ALREADY_INITIALIZED" },
    .{ .hr = 0x8889_0003, .nome = "AUDCLNT_E_WRONG_ENDPOINT_TYPE" },
    .{ .hr = 0x8889_0004, .nome = "AUDCLNT_E_DEVICE_INVALIDATED" },
    .{ .hr = 0x8889_0008, .nome = "AUDCLNT_E_UNSUPPORTED_FORMAT" },
    .{ .hr = 0x8889_000A, .nome = "AUDCLNT_E_DEVICE_IN_USE" },
    .{ .hr = 0x8889_000E, .nome = "AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED" },
    .{ .hr = 0x8889_000F, .nome = "AUDCLNT_E_ENDPOINT_CREATE_FAILED" },
    .{ .hr = 0x8889_0010, .nome = "AUDCLNT_E_SERVICE_NOT_RUNNING" },
    .{ .hr = 0x8889_0014, .nome = "AUDCLNT_E_EVENTHANDLE_NOT_SET" },
    .{ .hr = 0x8889_0021, .nome = "AUDCLNT_E_INVALID_STREAM_FLAG" },
    .{ .hr = 0x8889_0026, .nome = "AUDCLNT_E_RESOURCES_INVALIDATED" },
    .{ .hr = 0x8000_4001, .nome = "E_NOTIMPL" },
    .{ .hr = 0x8000_4002, .nome = "E_NOINTERFACE" },
    .{ .hr = 0x8000_4003, .nome = "E_POINTER" },
    .{ .hr = 0x8000_4005, .nome = "E_FAIL" },
    .{ .hr = 0x8000_FFFF, .nome = "E_UNEXPECTED" },
    .{ .hr = 0x8001_0106, .nome = "RPC_E_CHANGED_MODE" },
    .{ .hr = 0x8004_0154, .nome = "REGDB_E_CLASSNOTREG" },
    .{ .hr = 0x8004_01F0, .nome = "CO_E_NOTINITIALIZED" },
    .{ .hr = 0x8007_0005, .nome = "E_ACCESSDENIED" },
    .{ .hr = 0x8007_000E, .nome = "E_OUTOFMEMORY" },
    .{ .hr = 0x8007_0057, .nome = "E_INVALIDARG" },
    .{ .hr = 0x8007_007E, .nome = "ERROR_MOD_NOT_FOUND" },
    .{ .hr = 0x8007_007F, .nome = "ERROR_PROC_NOT_FOUND" },
    .{ .hr = 0x8007_0490, .nome = "E_NOTFOUND" },
};

pub fn nomeHresult(hr: i32) ?[]const u8 {
    const u: u32 = @bitCast(hr);
    for (nomes_hr) |x| if (x.hr == u) return x.nome;
    return null;
}

/// Os erros que o PipeWire devolve negativos (-errno do Linux) mais comuns aqui.
fn nomeErrno(neg: i32) ?[]const u8 {
    return switch (neg) {
        -2 => "ENOENT",
        -5 => "EIO",
        -12 => "ENOMEM",
        -13 => "EACCES",
        -16 => "EBUSY",
        -22 => "EINVAL",
        -32 => "EPIPE",
        -104 => "ECONNRESET",
        -110 => "ETIMEDOUT",
        -111 => "ECONNREFUSED",
        else => null,
    };
}

/// Onde o som não abriu ou parou: o passo, o código (o HRESULT, o build do Windows ou o
/// -errno do PipeWire; 0: nenhum) e um detalhe curto (a mensagem do erro do PipeWire, o
/// formato que não convertemos).
pub const Motivo = struct {
    passo: Passo = .nenhum,
    codigo: i32 = 0,
    detalhe: [80]u8 = @splat(0),
    detalhe_len: u8 = 0,

    pub fn de(passo: Passo, codigo: i32) Motivo {
        return .{ .passo = passo, .codigo = codigo };
    }

    pub fn comDetalhe(passo: Passo, codigo: i32, detalhe: []const u8) Motivo {
        var m: Motivo = .{ .passo = passo, .codigo = codigo };
        const n = @min(detalhe.len, m.detalhe.len);
        @memcpy(m.detalhe[0..n], detalhe[0..n]);
        m.detalhe_len = @intCast(n);
        return m;
    }

    pub fn algum(m: *const Motivo) bool {
        return m.passo != .nenhum;
    }

    pub fn detalheSlice(m: *const Motivo) []const u8 {
        return m.detalhe[0..m.detalhe_len];
    }

    /// "IAudioClient::Initialize 0x88890008 AUDCLNT_E_UNSUPPORTED_FORMAT",
    /// "pw_stream_connect -2 ENOENT", "PipeWire stream error (no target node)".
    pub fn texto(m: *const Motivo, buf: []u8) []const u8 {
        var w = std.Io.Writer.fixed(buf);
        w.writeAll(m.passo.nome()) catch {};
        if (m.codigo != 0) {
            if (m.passo.hresult()) {
                w.print(" 0x{X:0>8}", .{@as(u32, @bitCast(m.codigo))}) catch {};
                if (nomeHresult(m.codigo)) |n| w.print(" {s}", .{n}) catch {};
            } else {
                w.print(" {d}", .{m.codigo}) catch {};
                if (m.codigo < 0) if (nomeErrno(m.codigo)) |n| w.print(" {s}", .{n}) catch {};
            }
        }
        if (m.detalhe_len > 0) w.print(" ({s})", .{m.detalheSlice()}) catch {};
        return w.buffered();
    }
};

/// Um nome curto em memória fixa (o do programa cujo som vai junto): passa entre as threads
/// por cópia, como o `Motivo`. Cortado em 63 bytes sem partir um caractere no meio.
pub const Nome = struct {
    b: [63]u8 = @splat(0),
    n: u8 = 0,

    pub fn de(s: []const u8) Nome {
        var x: Nome = .{};
        var n = @min(s.len, x.b.len);
        // Sem deixar um pedaço de UTF-8 no fim.
        while (n > 0 and n < s.len and s[n] & 0xC0 == 0x80) n -= 1;
        @memcpy(x.b[0..n], s[0..n]);
        x.n = @intCast(n);
        return x;
    }

    pub fn slice(x: *const Nome) []const u8 {
        return x.b[0..x.n];
    }
};

/// Como o som abriu.
pub const Modo = struct {
    tipo: Tipo = .nenhum,
    hz: u32 = 0,
    canais: u16 = 0,
    float: bool = false,
    bits: u16 = 0,
    /// O programa, nos dois tipos de um programa só (`processo_app`, `pipewire_app`).
    app: Nome = .{},

    pub const Tipo = enum(u8) {
        nenhum,
        /// Windows 20348+: tudo menos a árvore do larperCord (a call não volta).
        processos,
        /// Windows 20348+, uma janela compartilhada: só a árvore do programa dela.
        processo_app,
        /// Windows mais antigo (ou o de processos não abriu): a saída padrão inteira.
        saida_padrao,
        /// Linux: o monitor da saída padrão pelo PipeWire.
        pipewire,
        /// Linux: só os streams de saída do programa escolhido, ligados no nosso.
        pipewire_app,
        /// Demonstração e QA: o tom de teste.
        teste,
    };

    /// Para o registro: "o loopback de processos sem o larperCord, 48000 Hz, 2 canais, float de 32 bits".
    pub fn texto(m: *const Modo, buf: []u8) []const u8 {
        var w = std.Io.Writer.fixed(buf);
        switch (m.tipo) {
            .nenhum => w.writeAll("nenhum") catch {},
            .processos => w.writeAll("o loopback de processos sem o larperCord") catch {},
            .processo_app => w.print("o loopback de processos só de {s} (e dos processos abertos por ele)", .{m.app.slice()}) catch {},
            .saida_padrao => w.writeAll("o loopback da saída padrão inteira (a call vai junto)") catch {},
            .pipewire => w.writeAll("o monitor da saída padrão pelo PipeWire") catch {},
            .pipewire_app => w.print("os streams de saída de {s} pelo PipeWire", .{m.app.slice()}) catch {},
            .teste => w.writeAll("o tom de teste") catch {},
        }
        if (m.hz != 0) w.print(", {d} Hz, {d} canais, {s} de {d} bits", .{ m.hz, m.canais, if (m.float) "float" else "PCM", m.bits }) catch {};
        return w.buffered();
    }
};

/// O que a abertura conta: como abriu (`modo`) ou onde parou (`motivo`); e, no Windows, por
/// que o loopback de processos não abriu, quando foi para a saída padrão inteira (`antes`),
/// e por que o de um programa só (a janela compartilhada) não abriu, quando foi para o de
/// tudo menos o larperCord (`antes_app`).
pub const Abertura = struct {
    modo: Modo = .{},
    motivo: Motivo = .{},
    antes: Motivo = .{},
    antes_app: Motivo = .{},
};

/// O som da tela visto da interface.
pub const Estado = enum(u8) {
    /// Não foi pedido (ou a transmissão nem começou).
    desligado,
    ativo,
    /// Foi pedido e não abriu (da primeira vez, ou nas tentativas depois de parar).
    nao_abriu,
    /// Parou no meio; abre de novo daqui a pouco.
    reabrindo,
    /// Parou no meio tantas vezes seguidas que desistiu.
    parou,
};

/// Abrir de novo o som que parou no meio: quando a saída padrão do Windows muda (um fone
/// Bluetooth conecta, a pessoa troca a saída), o WASAPI responde AUDCLNT_E_DEVICE_INVALIDATED
/// para sempre e o som some calado. No máximo uma tentativa a cada `intervalo_ms`; depois de
/// `max_falhas` seguidas, desiste (o motivo fica no painel). Conta como falha a tentativa que
/// não abre e a que abre e para de novo antes de `firme_ms` (um dispositivo que cai sempre).
pub const Reabre = struct {
    pub const intervalo_ms: i64 = 2000;
    pub const firme_ms: i64 = 10_000;
    pub const max_falhas: u8 = 3;

    /// A última abertura (ou tentativa).
    ultima_ms: ?i64 = null,
    /// Quando abriu pela última vez (null: está fechado).
    aberto_ms: ?i64 = null,
    falhas: u8 = 0,
    desistiu: bool = false,

    /// Abriu (`abriu`) ou tentou abrir e não deu, em `agora`.
    pub fn tentou(r: *Reabre, agora: i64, abriu: bool) void {
        r.ultima_ms = agora;
        if (abriu) r.aberto_ms = agora else r.conta();
    }

    /// Parou no meio em `agora`. Tendo ficado de pé um tempo, é uma troca nova: as falhas
    /// zeram; tendo caído logo depois de abrir, conta uma.
    pub fn parou(r: *Reabre, agora: i64) void {
        if (r.aberto_ms) |a| {
            if (agora - a < firme_ms) r.conta() else r.falhas = 0;
        }
        r.aberto_ms = null;
    }

    /// Dá para tentar abrir agora.
    pub fn podeTentar(r: *const Reabre, agora: i64) bool {
        if (r.desistiu) return false;
        const u = r.ultima_ms orelse return true;
        return agora - u >= intervalo_ms;
    }

    fn conta(r: *Reabre) void {
        r.falhas +|= 1;
        if (r.falhas >= max_falhas) r.desistiu = true;
    }
};

/// Os contadores do som da tela, do sistema até o pacote, para o registro (a cada 5 s).
pub const Campo = enum(u8) {
    /// Quadros de áudio (uma amostra por canal) que vieram do sistema.
    quadros,
    /// Pacotes do WASAPI ou buffers do PipeWire.
    pacotes,
    /// Desses, os de silêncio (a flag SILENT do WASAPI; no PipeWire, os só de zeros).
    silenciosos,
    /// Quadros de 20 ms que a conexão tirou da fila (`pegaSom`).
    tirados,
    /// A conexão pediu e a captura não estava aberta.
    sem_captura,
    /// A conexão pediu e a fila não tinha 20 ms.
    fila_vazia,
    /// Pacotes de som que saíram pela rede.
    enviados,
    /// O que não saiu e por quê (na thread de voz).
    sem_codificador,
    sem_transporte,
    opus_falhou,
    dave_falhou,
    grande_demais,
    sendto_falhou,
};

const n_campos = @typeInfo(Campo).@"enum".field_names.len;

pub const Contagem = struct {
    v: [n_campos]std.atomic.Value(u64) = @splat(.init(0)),

    pub fn soma(c: *Contagem, campo: Campo, n: u64) void {
        _ = c.v[@intFromEnum(campo)].fetchAdd(n, .monotonic);
    }

    pub fn um(c: *Contagem, campo: Campo) void {
        c.soma(campo, 1);
    }

    /// O que juntou desde a última vez (e zera).
    pub fn tira(c: *Contagem) Retrato {
        var r: Retrato = .{};
        for (&r.v, &c.v) |*o, *a| o.* = a.swap(0, .monotonic);
        return r;
    }
};

pub const Retrato = struct {
    v: [n_campos]u64 = @splat(0),

    pub fn de(r: *const Retrato, campo: Campo) u64 {
        return r.v[@intFromEnum(campo)];
    }
};

/// Um buffer de i16 só de zeros (o silêncio que o PipeWire manda com a saída parada).
pub fn tudoZero(pcm: []align(1) const i16) bool {
    for (pcm) |x| if (x != 0) return false;
    return true;
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

test "som da tela: o motivo diz o passo, o HRESULT com o nome e o erro do PipeWire" {
    var b: [160]u8 = undefined;
    const inv = Motivo.de(.proximo_pacote, @bitCast(@as(u32, 0x8889_0004)));
    try t.expectEqualStrings("GetNextPacketSize 0x88890004 AUDCLNT_E_DEVICE_INVALIDATED", inv.texto(&b));
    try t.expectEqualStrings("IAudioClient::Initialize 0x88890008 AUDCLNT_E_UNSUPPORTED_FORMAT", Motivo.de(.initialize, @bitCast(@as(u32, 0x8889_0008))).texto(&b));
    // Um HRESULT que a tabela não conhece vai só com o número.
    try t.expectEqualStrings("IAudioClient::Start 0x88890099", Motivo.de(.start, @bitCast(@as(u32, 0x8889_0099))).texto(&b));
    // O LoadLibrary falhou com ERROR_MOD_NOT_FOUND (126): o HRESULT dele.
    try t.expectEqual(@as(i32, @bitCast(@as(u32, 0x8007_007E))), deWin32(126));
    try t.expectEqual(@as(i32, 0), deWin32(0));
    try t.expectEqualStrings("LoadLibrary mmdevapi.dll 0x8007007E ERROR_MOD_NOT_FOUND", Motivo.de(.carregar_mmdevapi, deWin32(126)).texto(&b));
    // Sem código: só o passo.
    try t.expectEqualStrings("ActivateAudioInterfaceAsync timeout (5 s)", Motivo.de(.ativacao_demorou, 0).texto(&b));
    // O build do Windows e o erro do PipeWire em decimal.
    try t.expectEqualStrings("Windows build < 20348 19045", Motivo.de(.windows_antigo, 19045).texto(&b));
    try t.expectEqualStrings("pw_stream_connect -2 ENOENT", Motivo.de(.stream_connect, -2).texto(&b));
    try t.expectEqualStrings("pw_context_connect -999", Motivo.de(.conectar, -999).texto(&b));
    // A mensagem do PipeWire e o formato vão como detalhe (cortados no tamanho que cabe).
    try t.expectEqualStrings("PipeWire stream error (no target node available)", Motivo.comDetalhe(.stream_erro, 0, "no target node available").texto(&b));
    try t.expectEqualStrings("mix format (PCM 24)", Motivo.comDetalhe(.formato, 0, "PCM 24").texto(&b));
    const xs: [200]u8 = @splat('x');
    const longo = Motivo.comDetalhe(.stream_erro, 0, &xs);
    try t.expectEqual(@as(u8, 80), longo.detalhe_len);
    // Buffer pequeno: corta sem estourar.
    var p: [10]u8 = undefined;
    try t.expectEqualStrings("GetNextPac", inv.texto(&p));
    try t.expect(!(Motivo{}).algum());
    try t.expect(inv.algum());
}

test "som da tela: só os passos do WASAPI levam o código em hexadecimal" {
    try t.expect(!Passo.windows_antigo.hresult());
    try t.expect(Passo.carregar_mmdevapi.hresult());
    try t.expect(Passo.initialize.hresult());
    try t.expect(Passo.get_buffer.hresult());
    try t.expect(Passo.espera.hresult());
    try t.expect(Passo.criar_evento.hresult());
    try t.expect(!Passo.thread.hresult());
    try t.expect(!Passo.carregar_pipewire.hresult());
    try t.expect(!Passo.stream_connect.hresult());
    try t.expect(!Passo.memoria.hresult());
    // Todo passo tem nome.
    for (std.enums.values(Passo)) |p| try t.expect(p.nome().len > 0);
    try t.expectEqualStrings("E_NOTFOUND", nomeHresult(@bitCast(@as(u32, 0x8007_0490))).?);
    try t.expect(nomeHresult(0) == null);
}

test "som da tela: o formato da mistura do Windows e o que o loopback de processos pede" {
    // WAVEFORMATEX float 48 kHz estéreo.
    var f: [18]u8 = @splat(0);
    std.mem.writeInt(u16, f[0..2], wave_float, .little);
    std.mem.writeInt(u16, f[2..4], 2, .little);
    std.mem.writeInt(u32, f[4..8], 48000, .little);
    std.mem.writeInt(u16, f[14..16], 32, .little);
    const a = leWave(&f).?;
    try t.expect(a.float and a.aceito() and a.canais == 2 and a.hz == 48000);
    // WAVEFORMATEXTENSIBLE: o subtipo decide (float 32 de 6 canais, como a mistura de um 5.1).
    var x: [40]u8 = @splat(0);
    std.mem.writeInt(u16, x[0..2], wave_extensible, .little);
    std.mem.writeInt(u16, x[2..4], 6, .little);
    std.mem.writeInt(u32, x[4..8], 44100, .little);
    std.mem.writeInt(u16, x[14..16], 32, .little);
    std.mem.writeInt(u32, x[24..28], wave_float, .little);
    const e = leWave(&x).?;
    try t.expect(e.float and e.aceito() and e.canais == 6);
    // PCM de 24 bits no extensível: não convertemos.
    std.mem.writeInt(u32, x[24..28], wave_pcm, .little);
    std.mem.writeInt(u16, x[14..16], 24, .little);
    const p = leWave(&x).?;
    try t.expect(!p.float and !p.aceito());
    // PCM de 16: sim.
    std.mem.writeInt(u16, x[14..16], 16, .little);
    try t.expect(leWave(&x).?.aceito());
    // Curto: nada (o extensível precisa do subtipo).
    try t.expect(leWave(f[0..10]) == null);
    try t.expect(leWave(x[0..20]) == null);
    // Primeiro float, depois PCM de 16, os dois aceitos e a 48 kHz estéreo.
    try t.expect(pedidos[0].float and pedidos[0].bits == 32);
    try t.expect(!pedidos[1].float and pedidos[1].bits == 16);
    for (pedidos) |pd| try t.expect(pd.aceito() and pd.hz == 48000 and pd.canais == 2);
}

test "som da tela: como abriu, para o registro" {
    var b: [160]u8 = undefined;
    const m: Modo = .{ .tipo = .processos, .hz = 48000, .canais = 2, .float = true, .bits = 32 };
    try t.expectEqualStrings("o loopback de processos sem o larperCord, 48000 Hz, 2 canais, float de 32 bits", m.texto(&b));
    const s: Modo = .{ .tipo = .saida_padrao, .hz = 44100, .canais = 6, .bits = 16 };
    try t.expectEqualStrings("o loopback da saída padrão inteira (a call vai junto), 44100 Hz, 6 canais, PCM de 16 bits", s.texto(&b));
    try t.expectEqualStrings("o tom de teste", (Modo{ .tipo = .teste }).texto(&b));
    const app: Modo = .{ .tipo = .processo_app, .hz = 48000, .canais = 2, .float = true, .bits = 32, .app = .de("chrome") };
    try t.expectEqualStrings("o loopback de processos só de chrome (e dos processos abertos por ele), 48000 Hz, 2 canais, float de 32 bits", app.texto(&b));
    const pw: Modo = .{ .tipo = .pipewire_app, .hz = 48000, .canais = 2, .bits = 16, .app = .de("Spotify") };
    try t.expectEqualStrings("os streams de saída de Spotify pelo PipeWire, 48000 Hz, 2 canais, PCM de 16 bits", pw.texto(&b));
}

test "som da tela: o nome do programa cabe em 63 bytes sem partir um caractere" {
    try t.expectEqualStrings("Spotify", Nome.de("Spotify").slice());
    try t.expectEqualStrings("", Nome.de("").slice());
    // 62 'a' e um "é" (2 bytes): o "é" não cabe inteiro e sai.
    const a62: [62]u8 = @splat('a');
    const longo: [64]u8 = a62 ++ "é".*;
    try t.expectEqualStrings(&a62, Nome.de(&longo).slice());
    const cabe: [63]u8 = a62[0..61].* ++ "é".*;
    try t.expectEqualStrings(&cabe, Nome.de(&cabe).slice());
    const b100: [100]u8 = @splat('b');
    try t.expectEqual(@as(u8, 63), Nome.de(&b100).n);
}

test "som da tela: abrir de novo no máximo a cada 2 s e desistir depois de 3 falhas seguidas" {
    var r: Reabre = .{};
    try t.expect(r.podeTentar(0));
    r.tentou(1000, true);
    // A saída trocou um minuto depois: abre na hora (a última tentativa foi há muito).
    r.parou(61_000);
    try t.expectEqual(@as(u8, 0), r.falhas);
    try t.expect(r.podeTentar(61_000));
    // A primeira tentativa não abriu: a próxima só 2 s depois.
    r.tentou(61_000, false);
    try t.expectEqual(@as(u8, 1), r.falhas);
    try t.expect(!r.podeTentar(62_999));
    try t.expect(r.podeTentar(63_000));
    // A segunda abriu, e ficou de pé: zera na próxima parada.
    r.tentou(63_000, true);
    r.parou(200_000);
    try t.expectEqual(@as(u8, 0), r.falhas);
    try t.expect(!r.desistiu);
    // Três seguidas sem abrir: desiste, e não tenta mais.
    r.tentou(200_000, false);
    r.tentou(202_000, false);
    try t.expect(!r.desistiu);
    r.tentou(204_000, false);
    try t.expect(r.desistiu);
    try t.expect(!r.podeTentar(1_000_000));
}

test "som da tela: um dispositivo que cai logo depois de abrir conta como falha" {
    var r: Reabre = .{};
    r.tentou(0, true);
    // Abre e cai em menos de 10 s, três vezes: desiste, mesmo tendo aberto toda vez.
    r.parou(3000);
    try t.expectEqual(@as(u8, 1), r.falhas);
    try t.expect(r.podeTentar(3000));
    r.tentou(3000, true);
    try t.expect(!r.podeTentar(4999));
    r.parou(4000);
    r.tentou(5000, true);
    try t.expect(!r.desistiu);
    r.parou(9000);
    try t.expect(r.desistiu);
    // Parar duas vezes sem abrir no meio não conta de novo.
    var q: Reabre = .{};
    q.tentou(0, true);
    q.parou(1000);
    q.parou(1500);
    try t.expectEqual(@as(u8, 1), q.falhas);
}

test "som da tela: os contadores juntam de várias threads e zeram ao tirar" {
    var c: Contagem = .{};
    const Soma = struct {
        fn run(cc: *Contagem) void {
            for (0..1000) |_| {
                cc.um(.enviados);
                cc.soma(.quadros, 960);
            }
        }
    };
    var ths: [4]std.Thread = undefined;
    for (&ths) |*th| th.* = try std.Thread.spawn(.{}, Soma.run, .{&c});
    for (ths) |th| th.join();
    c.um(.fila_vazia);
    const r = c.tira();
    try t.expectEqual(@as(u64, 4000), r.de(.enviados));
    try t.expectEqual(@as(u64, 4000 * 960), r.de(.quadros));
    try t.expectEqual(@as(u64, 1), r.de(.fila_vazia));
    try t.expectEqual(@as(u64, 0), r.de(.dave_falhou));
    // Zerou.
    try t.expectEqual(@as(u64, 0), c.tira().de(.enviados));
    try t.expect(tudoZero(&.{ 0, 0, 0 }));
    try t.expect(!tudoZero(&.{ 0, 1, 0 }));
}
