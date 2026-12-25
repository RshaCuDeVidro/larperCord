//! Cancelamento de eco acústico do microfone: quem usa caixa de som devolve a call para
//! ela. O que a call toca (a mistura que vai para a saída) é a referência; o cancelador
//! do SpeexDSP (third_party/speexdsp, mdf.c) aprende o caminho da caixa até o microfone e
//! tira do microfone o que veio dela, e o pré-processador dele (preprocess.c) abaixa o eco
//! que o filtro linear não pegou. A supressão de ruído do pré-processador fica em 0 dB: a
//! do app é o RNNoise, que vem depois (core/voz.zig `etapas`).
//!
//! Duas partes, sem SDL (testadas aqui):
//!   - `Referencia`: o anel entre a thread de áudio do SDL, que escreve o que acabou de
//!     misturar para a saída (net/eco_audio.zig), e a thread de voz, que lê um quadro de
//!     referência para cada quadro do microfone, com a folga entre os dois mantida pequena
//!     e estável (o eco tem que chegar depois da referência, e um atraso que muda faz o
//!     filtro aprender de novo);
//!   - `Cancelador`: o estado do SpeexDSP, criado só com a opção ligada numa call e solto
//!     ao desligar, com a troca sem estalo.
//!
//! Tudo a 48 kHz, em mono, em blocos de 10 ms. Nada aloca por quadro.
const std = @import("std");
const voz = @import("voz.zig");

/// A demonstração no navegador (o mesmo teste de `sys.web`): sem voz, sem SpeexDSP no wasm.
const web = @hasDecl(@import("root"), "larper_web");

// --- SpeexDSP -----------------------------------------------------------------------

const EchoState = opaque {};
const PreprocessState = opaque {};
extern fn speex_echo_state_init(frame_size: c_int, filter_length: c_int) ?*EchoState;
extern fn speex_echo_state_destroy(st: *EchoState) void;
extern fn speex_echo_cancellation(st: *EchoState, rec: [*]const i16, play: [*]const i16, out: [*]i16) void;
extern fn speex_echo_ctl(st: *EchoState, request: c_int, ptr: ?*anyopaque) c_int;
extern fn speex_preprocess_state_init(frame_size: c_int, sampling_rate: c_int) ?*PreprocessState;
extern fn speex_preprocess_state_destroy(st: *PreprocessState) void;
extern fn speex_preprocess_run(st: *PreprocessState, x: [*]i16) c_int;
extern fn speex_preprocess_ctl(st: *PreprocessState, request: c_int, ptr: ?*anyopaque) c_int;

// speex_echo.h e speex_preprocess.h
const SPEEX_ECHO_SET_SAMPLING_RATE: c_int = 24;
const SPEEX_PREPROCESS_SET_DENOISE: c_int = 0;
const SPEEX_PREPROCESS_SET_NOISE_SUPPRESS: c_int = 18;
const SPEEX_PREPROCESS_SET_ECHO_STATE: c_int = 24;

/// Amostras por bloco do cancelador (10 ms): divide o quadro de 20 ms do microfone e o
/// pedaço de 10 ms (`ruido.piece_len`).
pub const bloco = voz.rate / 100;
/// Quanto do eco o filtro cobre: o atraso da saída e da entrada (dezenas de ms) mais a
/// reverberação da sala que importa. Medido em `zig build ruido-custo`.
pub const cauda_ms = 200;
pub const cauda = voz.rate * cauda_ms / 1000;

/// Estados vivos (para o QA e os testes verem o custo zero).
pub var live: std.atomic.Value(i32) = .init(0);

// --- O anel da referência -------------------------------------------------------------

/// O que a saída tocou, de uma thread para a outra, sem trava: só quem escreve mexe em
/// `w` e no estado da reamostragem; só quem lê mexe em `r` e no resto.
pub const Referencia = struct {
    pub const cap = 1 << 15; // 32768 amostras: 680 ms
    /// Folga que fica entre o que já foi escrito e o que a leitura entrega, no pior momento
    /// de cada janela (antes do próximo pedaço da saída chegar): 5 ms, contra o atraso de
    /// acordar das threads.
    pub const folga_alvo = voz.rate / 200;
    /// Sobrou mais que isto (10 ms) a janela inteira: a referência está velha demais, e
    /// encurta até a `folga_alvo`.
    pub const folga_max = voz.rate / 100;
    /// Leituras por janela (1 s com quadros de 20 ms).
    pub const janela = 50;
    /// Atrás mais que isto (100 ms além do quadro): a leitura parou (mudo, a thread
    /// atrasou); joga fora o que está na fila e espera a referência nova.
    pub const atraso_max = voz.rate / 10;

    buf: [cap]i16 = undefined,
    w: std.atomic.Value(u32) = .init(0),
    r: std.atomic.Value(u32) = .init(0),

    // Quem escreve (a thread de áudio).
    /// Posição da próxima amostra de saída entre `ultima` e a próxima de entrada (0..1).
    fase: f64 = 0,
    ultima: f32 = 0,
    perdidas: std.atomic.Value(u32) = .init(0),

    // Quem lê (a thread de voz).
    /// Sem folga ainda (começo ou depois de secar): espera dois quadros antes de entregar.
    esperando: bool = true,
    min_folga: u32 = std.math.maxInt(u32),
    leituras: u32 = 0,
    /// Quantas vezes jogou a fila fora, encurtou a folga ou secou (depuração).
    pulos: u32 = 0,
    ajustes: u32 = 0,
    secas: u32 = 0,

    /// Começa do zero. Só com ninguém escrevendo (antes de ligar o callback da saída).
    pub fn zerar(ref: *Referencia) void {
        ref.w.store(0, .monotonic);
        ref.r.store(0, .monotonic);
        ref.fase = 0;
        ref.ultima = 0;
        ref.perdidas.store(0, .monotonic);
        ref.esperando = true;
        ref.janelaNova();
        ref.pulos = 0;
        ref.ajustes = 0;
        ref.secas = 0;
    }

    fn janelaNova(ref: *Referencia) void {
        ref.min_folga = std.math.maxInt(u32);
        ref.leituras = 0;
    }

    /// Quem escreve: mono a 48 kHz. Cheio (a leitura parou), o que não cabe fica de fora:
    /// nunca escreve por cima do que ainda não foi lido.
    pub fn escrever(ref: *Referencia, mono: []const i16) void {
        const w = ref.w.load(.monotonic);
        const r = ref.r.load(.acquire);
        const livre = cap - @min(w -% r, cap);
        const n: u32 = @intCast(@min(mono.len, livre));
        if (n < mono.len) _ = ref.perdidas.fetchAdd(@intCast(mono.len - n), .monotonic);
        const at = w % cap;
        const first = @min(n, cap - at);
        @memcpy(ref.buf[at..][0..first], mono[0..first]);
        if (n > first) @memcpy(ref.buf[0 .. n - first], mono[first..n]);
        ref.w.store(w +% n, .release);
    }

    /// Quem escreve: o que o SDL misturou para a saída (float de -1 a 1, `canais`
    /// intercalados, na taxa do dispositivo), em mono a 48 kHz: a média dos dois primeiros
    /// canais e, fora de 48 kHz, interpolação linear (o eco da fala mora nos graves).
    pub fn escreverF32(ref: *Referencia, data: []const f32, canais: usize, taxa: u32) void {
        if (canais == 0 or taxa == 0) return;
        const frames = data.len / canais;
        var out: [256]i16 = undefined;
        var n: usize = 0;
        const passo: f64 = @as(f64, @floatFromInt(taxa)) / voz.rate;
        for (0..frames) |i| {
            const a = data[i * canais];
            const x = if (canais > 1) (a + data[i * canais + 1]) * 0.5 else a;
            if (taxa == voz.rate) {
                out[n] = toI16(x);
                n += 1;
            } else {
                // As saídas entre a amostra anterior e esta.
                while (ref.fase < 1) {
                    out[n] = toI16(ref.ultima + (x - ref.ultima) * @as(f32, @floatCast(ref.fase)));
                    n += 1;
                    ref.fase += passo;
                    if (n == out.len) {
                        ref.escrever(out[0..n]);
                        n = 0;
                    }
                }
                ref.fase -= 1;
                ref.ultima = x;
            }
            if (n == out.len) {
                ref.escrever(out[0..n]);
                n = 0;
            }
        }
        if (n > 0) ref.escrever(out[0..n]);
    }

    fn toI16(x: f32) i16 {
        if (std.math.isNan(x)) return 0;
        return @intFromFloat(@round(std.math.clamp(x * 32767, -32768, 32767)));
    }

    /// Quem lê: o quadro de referência para o quadro do microfone que acabou de chegar
    /// (`out.len` amostras mono). Sem referência boa (começo, saída parada), zeros: o
    /// cancelador não tira nada.
    pub fn ler(ref: *Referencia, out: []i16) void {
        const n: u32 = @intCast(out.len);
        const w = ref.w.load(.acquire);
        var r = ref.r.load(.monotonic);
        var avail = w -% r;
        if (avail > cap) {
            // Não acontece (só quem lê anda com o `r`), mas um anel estragado volta ao agora.
            r = w;
            avail = 0;
        }
        if (avail > n + atraso_max) {
            // Com o anel cheio, quem escreve parou de pôr o mais novo: o que está lá é
            // velho. Recomeça do que vier agora.
            r = w;
            avail = 0;
            ref.pulos += 1;
            ref.esperando = true;
        }
        if (ref.esperando) {
            if (avail < 2 * n) {
                @memset(out, 0);
                ref.r.store(r, .release);
                return;
            }
            ref.esperando = false;
            ref.janelaNova();
        }
        if (avail < n) {
            // Secou (a saída parou ou anda mais devagar que o microfone): zeros, e espera a
            // folga voltar.
            @memset(out, 0);
            ref.esperando = true;
            ref.secas += 1;
            ref.r.store(r, .release);
            return;
        }
        ref.min_folga = @min(ref.min_folga, avail - n);
        ref.leituras += 1;
        if (ref.leituras >= janela) {
            if (ref.min_folga > folga_max) {
                const pula = ref.min_folga - folga_alvo;
                r +%= pula;
                ref.ajustes += 1;
            }
            ref.janelaNova();
        }
        const at = r % cap;
        const first = @min(n, cap - at);
        @memcpy(out[0..first], ref.buf[at..][0..first]);
        if (n > first) @memcpy(out[first..n], ref.buf[0 .. n - first]);
        ref.r.store(r +% n, .release);
    }

    /// Amostras esperando leitura agora (para a depuração).
    pub fn folga(ref: *const Referencia) u32 {
        return ref.w.load(.acquire) -% ref.r.load(.monotonic);
    }
};

// --- O cancelador -------------------------------------------------------------------

pub const Cancelador = struct {
    echo: ?*EchoState = null,
    pre: ?*PreprocessState = null,
    /// Quanto do som cancelado vale (0 = o som cru, 1 = o cancelado).
    mix: f32 = 0,
    /// O quadro anterior saiu cru (o microfone corria sem o cancelador): ligar agora entra
    /// aos poucos. Vindo do mudo, já começa valendo.
    passing: bool = false,
    zero_run: u32 = 0,
    /// Blocos seguidos com a saída calada, e se o som já está passando direto.
    calado: u32 = 0,
    direto: bool = false,
    /// Os dois últimos blocos do microfone. O pré-processador entrega o som um bloco depois:
    /// passando direto, sai com o mesmo atraso (a troca não tem emenda), e na volta os dois
    /// passam por ele antes, para ele continuar de onde o som está.
    hist: [2][bloco]i16 = @splat(@splat(0)),
    /// Blocos que o SpeexDSP tratou (testes).
    tratados: u32 = 0,

    /// Blocos seguidos de silêncio digital dos dois lados antes de parar de chamar o
    /// SpeexDSP (os filtros dele decairiam até números subnormais, que custam caro).
    const zero_blocks = 8;
    /// Blocos seguidos com a saída da call calada antes de o microfone passar direto, sem o
    /// SpeexDSP: 1 s, bem mais que a cauda de eco que ele cobre. Sem som na caixa não há eco.
    const calado_blocks = 100;
    /// A saída está calada até este valor (de 32768): um resto de mistura que não se ouve.
    const calado_max = 2;

    pub const Out = struct {
        /// Este quadro fez a transição com o som cru.
        switched: bool = false,
    };

    /// `pcm`: estéreo intercalado, 20 ms ou um pedaço de 10. `far`: a referência mono do
    /// mesmo tempo (`pcm.len / 2` amostras), ou nulo fora de uma call. Desligado, sem
    /// referência ou já sem estado: um teste e mais nada.
    pub fn process(s: *Cancelador, pcm: []i16, far: ?[]const i16, on: bool) Out {
        const n = pcm.len / voz.channels;
        const want = on and !web and far != null and n > 0 and n % bloco == 0 and n <= voz.frame_samples and far.?.len >= n;
        if (s.echo == null) {
            if (!want) {
                s.passing = true;
                return .{};
            }
            if (!s.criar()) {
                s.passing = true;
                return .{};
            }
            s.mix = if (s.passing) 0 else 1;
            s.zero_run = 0;
        }

        var mono: [voz.frame_samples]i16 = undefined;
        var wet: [voz.frame_samples]i16 = undefined;
        for (0..n) |i| {
            const l: i32 = pcm[i * voz.channels];
            const r: i32 = pcm[i * voz.channels + 1];
            mono[i] = @intCast(@divTrunc(l + r, 2));
        }
        const zeros: [bloco]i16 = @splat(0);
        const ref: []const i16 = if (want) far.? else &.{};
        var i: usize = 0;
        while (i < n) : (i += bloco) {
            const f = if (want) ref[i..][0..bloco] else &zeros;
            const perto = mono[i..][0..bloco];
            defer {
                s.hist[0] = s.hist[1];
                s.hist[1] = perto.*;
            }
            s.calado = if (quieto(f)) s.calado +| 1 else 0;
            if (s.calado > calado_blocks) {
                if (!s.direto) {
                    s.direto = true;
                    s.tratar(perto, f, wet[i..][0..bloco]);
                    cruzar(wet[i..][0..bloco], &s.hist[1], .entra);
                } else @memcpy(wet[i..][0..bloco], &s.hist[1]);
                continue;
            }
            if (s.direto) {
                s.direto = false;
                s.zero_run = 0;
                var lixo: [bloco]i16 = undefined;
                for (&s.hist) |*h| s.tratar(h, &zeros, &lixo);
                s.tratar(perto, f, wet[i..][0..bloco]);
                cruzar(wet[i..][0..bloco], &s.hist[1], .sai);
                continue;
            }
            if (allZero(mono[i..][0..bloco]) and allZero(f)) {
                s.zero_run +|= 1;
                if (s.zero_run > zero_blocks) {
                    @memset(wet[i..][0..bloco], 0);
                    continue;
                }
            } else s.zero_run = 0;
            s.tratar(perto, f, wet[i..][0..bloco]);
        }

        const from = s.mix;
        const to: f32 = if (want) 1 else 0;
        blend(pcm, wet[0..n], from, to);
        s.mix = to;
        if (!want) {
            // Desligou (ou a referência sumiu): este quadro já voltou ao cru; o estado sai.
            s.release();
            s.passing = true;
        }
        return .{ .switched = from != to };
    }

    fn tratar(s: *Cancelador, mic: *const [bloco]i16, far: *const [bloco]i16, out: *[bloco]i16) void {
        speex_echo_cancellation(s.echo.?, mic, far, out);
        _ = speex_preprocess_run(s.pre.?, out);
        s.tratados +%= 1;
    }

    fn quieto(b: *const [bloco]i16) bool {
        for (b) |v| if (v > calado_max or v < -calado_max) return false;
        return true;
    }

    /// Passa de `out` para `cru` (entra) ou de `cru` para `out` (sai) ao longo do bloco.
    fn cruzar(out: *[bloco]i16, cru: *const [bloco]i16, como: enum { entra, sai }) void {
        for (out, cru, 1..) |*o, v, i| {
            const k = @as(f32, @floatFromInt(i)) / bloco;
            const m = if (como == .entra) k else 1 - k;
            const a: f32 = @floatFromInt(o.*);
            const b: f32 = @floatFromInt(v);
            o.* = @intFromFloat(@round(a + (b - a) * m));
        }
    }

    fn criar(s: *Cancelador) bool {
        const echo = speex_echo_state_init(bloco, cauda) orelse return false;
        const pre = speex_preprocess_state_init(bloco, voz.rate) orelse {
            speex_echo_state_destroy(echo);
            return false;
        };
        var rate: c_int = voz.rate;
        _ = speex_echo_ctl(echo, SPEEX_ECHO_SET_SAMPLING_RATE, &rate);
        // O pré-processador só abaixa o eco com a supressão dele ligada; a 0 dB ela não
        // mexe no ruído (quem cuida dele é o RNNoise, depois). O ganho automático, a
        // detecção de voz e a dereverberação dele já começam desligados (pedir a detecção,
        // mesmo para desligar, escreve um aviso no stderr).
        var on: c_int = 1;
        var zero_db: c_int = 0;
        _ = speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_DENOISE, &on);
        _ = speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_NOISE_SUPPRESS, &zero_db);
        _ = speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_ECHO_STATE, echo);
        s.echo = echo;
        s.pre = pre;
        _ = live.fetchAdd(1, .monotonic);
        return true;
    }

    /// Solta o estado (opção desligada, fim da call): sem custo até ligar de novo.
    pub fn release(s: *Cancelador) void {
        if (s.pre) |p| speex_preprocess_state_destroy(p);
        if (s.echo) |e| {
            speex_echo_state_destroy(e);
            _ = live.fetchSub(1, .monotonic);
        }
        s.* = .{};
    }

    fn allZero(b: []const i16) bool {
        for (b) |v| if (v != 0) return false;
        return true;
    }
};

/// Troca `pcm` por `wet` (mono, nos dois canais), com a parte de `wet` indo de `from` a
/// `to` ao longo do quadro. Cada canal mistura com o que ele mesmo tinha.
fn blend(pcm: []i16, wet: []const i16, from: f32, to: f32) void {
    if (from == 1 and to == 1) {
        for (wet, 0..) |v, i| @memset(pcm[i * voz.channels ..][0..voz.channels], v);
        return;
    }
    const n: f32 = @floatFromInt(wet.len);
    for (wet, 0..) |v, i| {
        const m = from + (to - from) * (@as(f32, @floatFromInt(i)) + 1) / n;
        const w: f32 = @floatFromInt(v);
        for (pcm[i * voz.channels ..][0..voz.channels]) |*p| {
            const dry: f32 = @floatFromInt(p.*);
            p.* = @intFromFloat(@round(std.math.clamp(dry + (w - dry) * m, -32768, 32767)));
        }
    }
}

// --- Testes -------------------------------------------------------------------------

const tt = std.testing;

const Rand = struct {
    seed: u32 = 2463534242,

    fn next(r: *Rand) f32 {
        r.seed ^= r.seed << 13;
        r.seed ^= r.seed >> 17;
        r.seed ^= r.seed << 5;
        return @as(f32, @floatFromInt(r.seed >> 8)) / (1 << 24) * 2 - 1;
    }
};

test "eco: o anel entrega o que foi escrito, na ordem, com a saída em pedaços de outro tamanho" {
    const ref = try tt.allocator.create(Referencia);
    defer tt.allocator.destroy(ref);
    ref.* = .{};
    ref.zerar();
    // A saída escreve 1024 por vez (um período do PipeWire), o microfone lê 960 (20 ms).
    var pos: u32 = 0;
    var w_t: usize = 0;
    var r_t: usize = 960;
    var got: [960]i16 = undefined;
    var last: ?i16 = null;
    var reads: usize = 0;
    var data_reads: usize = 0;
    while (r_t < 48000 * 10) {
        if (w_t <= r_t) {
            var chunk: [1024]i16 = undefined;
            for (&chunk) |*v| {
                v.* = @bitCast(@as(u16, @truncate(pos)));
                pos +%= 1;
            }
            ref.escrever(&chunk);
            w_t += 1024;
        } else {
            ref.ler(&got);
            reads += 1;
            if (got[0] != 0 or got[959] != 0) {
                data_reads += 1;
                // Contínuo dentro do quadro e de um quadro para o outro (um ajuste de folga
                // pula amostras de uma vez: no máximo os poucos da janela).
                for (got[1..], 1..) |v, i| try tt.expectEqual(got[i - 1] +% 1, v);
                if (last) |l| {
                    const gap: u16 = @bitCast(got[0] -% l);
                    try tt.expect(gap == 1 or (gap > 1 and gap <= Referencia.folga_max + 1024));
                }
                last = got[959];
            }
            r_t += 960;
        }
    }
    // Depois de assentar, nenhum quadro sem referência e a folga pequena e estável.
    try tt.expect(data_reads + 3 >= reads);
    try tt.expectEqual(@as(u32, 0), ref.secas);
    try tt.expect(ref.ajustes <= 2);
    // O que fica na fila depois de cada leitura: a folga pequena mais, no máximo, os dois
    // últimos pedaços da saída.
    try tt.expect(ref.folga() <= Referencia.folga_max + 2 * 1024);
}

test "eco: a leitura que parou recomeça do que vier; a saída que parou dá zeros" {
    const ref = try tt.allocator.create(Referencia);
    defer tt.allocator.destroy(ref);
    ref.* = .{};
    ref.zerar();
    var chunk: [480]i16 = undefined;
    var pos: u16 = 1;
    var out: [960]i16 = undefined;
    const enche = struct {
        fn f(c: *[480]i16, p: *u16) void {
            for (c) |*x| {
                x.* = @bitCast(p.*);
                p.* +%= 1;
            }
        }
    }.f;
    // Microfone mudo por 2 s: a saída enche o anel e passa a perder o mais novo.
    for (0..200) |_| {
        enche(&chunk, &pos);
        ref.escrever(&chunk);
    }
    try tt.expect(ref.perdidas.load(.monotonic) > 0);
    // Volta: o velho sai e, até chegar folga nova, zeros.
    ref.ler(&out);
    try tt.expectEqual(@as(u32, 1), ref.pulos);
    for (out) |x| try tt.expectEqual(@as(i16, 0), x);
    enche(&chunk, &pos);
    const novo = chunk[0];
    ref.escrever(&chunk);
    for (0..3) |_| {
        enche(&chunk, &pos);
        ref.escrever(&chunk);
    }
    ref.ler(&out);
    try tt.expectEqual(novo, out[0]);
    ref.ler(&out);
    try tt.expectEqual(novo +% 960, out[0]);
    // Agora a saída para (ensurdecer): seca, zeros, e espera dois quadros de folga.
    ref.ler(&out);
    try tt.expectEqual(@as(u32, 1), ref.secas);
    for (out) |x| try tt.expectEqual(@as(i16, 0), x);
    for (0..2) |_| {
        enche(&chunk, &pos);
        ref.escrever(&chunk);
    }
    ref.ler(&out);
    for (out) |x| try tt.expectEqual(@as(i16, 0), x);
    enche(&chunk, &pos);
    ref.escrever(&chunk);
    enche(&chunk, &pos);
    ref.escrever(&chunk);
    ref.ler(&out);
    try tt.expectEqual(novo +% 1920, out[0]);
}

test "eco: anel cheio não escreve por cima do que não foi lido" {
    const ref = try tt.allocator.create(Referencia);
    defer tt.allocator.destroy(ref);
    ref.* = .{};
    ref.zerar();
    var big: [Referencia.cap - 10]i16 = undefined;
    @memset(&big, 7);
    ref.escrever(&big);
    var more: [100]i16 = undefined;
    @memset(&more, 9);
    ref.escrever(&more);
    try tt.expectEqual(@as(u32, Referencia.cap), ref.folga());
    try tt.expectEqual(@as(u32, 90), ref.perdidas.load(.monotonic));
}

test "eco: a saída a 44,1 kHz e com mais canais vira mono a 48 kHz" {
    const ref = try tt.allocator.create(Referencia);
    defer tt.allocator.destroy(ref);
    ref.* = .{};
    ref.zerar();
    // Meio segundo de um seno de 1 kHz a 44,1 kHz em 6 canais (os dois da frente com o som).
    var ph: f32 = 0;
    var buf: [441 * 6]f32 = undefined;
    for (0..50) |_| {
        for (0..441) |i| {
            const x = @sin(ph) * 0.5;
            ph += 2 * std.math.pi * 1000.0 / 44100.0;
            buf[i * 6] = x;
            buf[i * 6 + 1] = x;
            for (2..6) |k| buf[i * 6 + k] = 0.9;
        }
        ref.escreverF32(&buf, 6, 44100);
    }
    const n = ref.folga();
    try tt.expect(n >= 23998 and n <= 24002);
    // A frequência continua 1 kHz (2000 cruzamentos por zero por segundo, a 48 kHz) e a
    // amplitude, 0,5 do fundo de escala.
    const got = ref.buf[0..n];
    var cross: usize = 0;
    var peak: i32 = 0;
    for (got[1..], 1..) |x, i| {
        if ((got[i - 1] < 0) != (x < 0)) cross += 1;
        peak = @max(peak, @as(i32, @intCast(@abs(@as(i32, x)))));
    }
    const per_s = @as(f32, @floatFromInt(cross)) * 48000 / @as(f32, @floatFromInt(n));
    try tt.expect(per_s > 1980 and per_s < 2020);
    try tt.expect(peak > 15500 and peak < 17000);
}

test "eco: a saída um pouco mais rápida que o microfone é corrigida sem secar" {
    const ref = try tt.allocator.create(Referencia);
    defer tt.allocator.destroy(ref);
    ref.* = .{};
    ref.zerar();
    // A saída escreve 960 + 1 a cada 20 ms (50 ppm é bem menos; isto acelera o teste).
    var chunk: [961]i16 = undefined;
    @memset(&chunk, 5);
    var out: [960]i16 = undefined;
    for (0..3000) |_| {
        ref.escrever(&chunk);
        ref.ler(&out);
    }
    try tt.expect(ref.ajustes > 0);
    try tt.expectEqual(@as(u32, 0), ref.secas);
    try tt.expect(ref.folga() <= 960 + Referencia.folga_max + 961);
}

/// Sinal parecido com fala para o eco: ruído colorido com sílabas (3 por segundo).
fn falaLonge(r: *Rand, state: *f32, t: usize) i16 {
    state.* = state.* * 0.85 + r.next() * 0.15;
    const env = @abs(@sin(@as(f32, @floatFromInt(t)) * std.math.pi * 3.0 / 48000.0));
    return @intFromFloat(std.math.clamp(state.* * 9000 * (0.2 + env), -32000, 32000));
}

/// A voz de quem está perto do microfone: harmônicos com o tom variando (outro sinal,
/// sem relação com a referência).
fn falaPerto(t: usize) f32 {
    const ts: f32 = @as(f32, @floatFromInt(t)) / 48000.0;
    const f0 = 140 + 30 * @sin(ts * 2.1);
    var s: f32 = 0;
    for (1..8) |k| s += @sin(ts * 2 * std.math.pi * f0 * @as(f32, @floatFromInt(k))) / @as(f32, @floatFromInt(k));
    return s * 1800 * (0.6 + 0.4 * @sin(ts * 9));
}

/// O caminho da caixa até o microfone: 30 ms de atraso (saída, ar, entrada) e uma sala
/// pequena com reflexões.
const eco_atraso = 1440;
const eco_taps = [_]struct { at: usize, g: f32 }{ .{ .at = 0, .g = 0.5 }, .{ .at = 13, .g = -0.22 }, .{ .at = 95, .g = 0.14 }, .{ .at = 410, .g = -0.08 }, .{ .at = 1900, .g = 0.04 } };

fn ecoDe(far: []const i16, t: usize) f32 {
    var s: f32 = 0;
    for (eco_taps) |tap| {
        const k = eco_atraso + tap.at;
        if (t >= k) s += @as(f32, @floatFromInt(far[t - k])) * tap.g;
    }
    return s;
}

const Medida = struct { entrada: f64 = 0, saida: f64 = 0 };

/// Uma call simulada: a saída escreve em pedaços de 1024 no anel, o microfone (eco da
/// saída, mais a voz de perto se `perto`) lê de 960 em 960 e passa por `cap`. Mede a
/// energia do que entrou e do que saiu entre `de` e `ate` segundos (só o eco, ou só a voz
/// de perto quando a referência está calada).
fn simular(comptime Cap: type, comptime Cfg: type, cap: *Cap, cfg_base: Cfg, segundos: usize, longe_ate: usize, perto_de: usize, de: usize, ate: usize) !Medida {
    const total = 48000 * segundos;
    const far = try tt.allocator.alloc(i16, total + 2048);
    defer tt.allocator.free(far);
    var r: Rand = .{};
    var st: f32 = 0;
    for (far, 0..) |*v, t| v.* = if (t < 48000 * longe_ate) falaLonge(&r, &st, t) else 0;
    const ref = try tt.allocator.create(Referencia);
    defer tt.allocator.destroy(ref);
    ref.* = .{};
    ref.zerar();
    var m: Medida = .{};
    var w_t: usize = 0;
    var r_t: usize = 960;
    var noise: Rand = .{ .seed = 99 };
    while (r_t <= total) {
        if (w_t <= r_t) {
            ref.escrever(far[w_t..][0..1024]);
            w_t += 1024;
            continue;
        }
        var pcm: [voz.frame_len]i16 = undefined;
        var ref_in: [voz.frame_samples]f32 = undefined;
        for (0..voz.frame_samples) |i| {
            const t = r_t - voz.frame_samples + i;
            const e = ecoDe(far, t);
            const near: f32 = if (t >= 48000 * perto_de) falaPerto(t) else 0;
            ref_in[i] = if (near != 0) near else e;
            const v: i16 = @intFromFloat(std.math.clamp(e + near + noise.next() * 20, -32768, 32767));
            pcm[i * 2] = v;
            pcm[i * 2 + 1] = v;
        }
        var far_frame: [voz.frame_samples]i16 = undefined;
        ref.ler(&far_frame);
        var cfg = cfg_base;
        cfg.far = &far_frame;
        _ = cap.process(&pcm, cfg);
        const sec = (r_t - 960) / 48000;
        if (sec >= de and sec < ate) for (0..voz.frame_samples) |i| {
            m.entrada += ref_in[i] * ref_in[i];
            const o: f64 = @floatFromInt(pcm[i * 2]);
            m.saida += o * o;
        };
        r_t += 960;
    }
    return m;
}

const Sozinho = struct {
    c: Cancelador = .{},

    const Cfg = struct { far: ?[]const i16 = null, on: bool = true };

    fn process(s: *Sozinho, pcm: []i16, cfg: Cfg) Cancelador.Out {
        return s.c.process(pcm, cfg.far, cfg.on);
    }
};

test "eco: o eco de uma voz do outro lado cai mais de 20 dB depois de aprender" {
    var s: Sozinho = .{};
    defer s.c.release();
    const m = try simular(Sozinho, Sozinho.Cfg, &s, .{}, 10, 10, 99, 4, 10);
    // Mais de 20 dB a menos de eco (o filtro linear e o que sobra, abaixado).
    try tt.expect(m.entrada > 0);
    try tt.expect(m.saida * 100 < m.entrada);
}

test "eco: a voz de perto passa quando o outro lado está calado" {
    var s: Sozinho = .{};
    defer s.c.release();
    // 5 s do outro lado falando (o filtro aprende), depois só a voz de perto.
    const m = try simular(Sozinho, Sozinho.Cfg, &s, .{}, 9, 5, 6, 7, 9);
    // Menos de 3 dB perdidos.
    try tt.expect(m.saida * 2 > m.entrada);
    try tt.expect(m.saida < m.entrada * 2);
}

test "eco: desligado ou sem referência não cria estado nem mexe no som" {
    var c: Cancelador = .{};
    var r: Rand = .{};
    var pcm: [voz.frame_len]i16 = undefined;
    for (0..pcm.len / 2) |i| {
        pcm[i * 2] = @intFromFloat(r.next() * 9000);
        pcm[i * 2 + 1] = @intFromFloat(r.next() * 9000);
    }
    var copy = pcm;
    const far: [voz.frame_samples]i16 = @splat(1000);
    const before = live.load(.monotonic);
    for (0..20) |_| {
        try tt.expect(!c.process(&pcm, &far, false).switched);
        try tt.expect(!c.process(&pcm, null, true).switched);
    }
    try tt.expectEqualSlices(i16, &copy, &pcm);
    try tt.expect(c.echo == null and c.pre == null);
    try tt.expectEqual(before, live.load(.monotonic));
    copy = pcm;
}

test "eco: ligar e desligar com a voz passando, sem estalo, e o estado sai" {
    var c: Cancelador = .{};
    const before = live.load(.monotonic);
    var pcm: [voz.frame_len]i16 = undefined;
    const far: [voz.frame_samples]i16 = @splat(0);
    var last: i32 = 0;
    var first = true;
    var worst: i32 = 0;
    var switches: u32 = 0;
    var t: usize = 0;
    for (0..240) |frame| {
        const on = frame / 60 % 2 == 1;
        for (0..voz.frame_samples) |i| {
            const v: i16 = @intFromFloat(falaPerto(t));
            pcm[i * 2] = v;
            pcm[i * 2 + 1] = v;
            t += 1;
        }
        if (c.process(&pcm, &far, on).switched) switches += 1;
        var i: usize = 0;
        while (i < pcm.len) : (i += 2) {
            if (!first) worst = @max(worst, @as(i32, @intCast(@abs(@as(i32, pcm[i]) - last))));
            first = false;
            last = pcm[i];
        }
    }
    // A voz anda até uns 450 por amostra; trocar seco com o atraso de 10 ms do
    // pré-processador pularia milhares.
    try tt.expect(worst < 1200);
    try tt.expectEqual(@as(u32, 3), switches);
    // Desligar solta o estado (com um quadro de volta ao cru).
    try tt.expect(c.echo != null);
    try tt.expect(c.process(&pcm, &far, false).switched);
    try tt.expect(c.echo == null);
    try tt.expectEqual(before, live.load(.monotonic));
}

test "eco: silêncio digital dos dois lados para de chamar o SpeexDSP e continua silêncio" {
    var c: Cancelador = .{};
    defer c.release();
    var pcm: [voz.frame_len]i16 = @splat(0);
    const far: [voz.frame_samples]i16 = @splat(0);
    for (0..50) |_| {
        @memset(&pcm, 0);
        _ = c.process(&pcm, &far, true);
        for (pcm) |v| try tt.expectEqual(@as(i16, 0), v);
    }
    try tt.expect(c.zero_run > Cancelador.zero_blocks);
    try tt.expect(c.echo != null);
}

test "eco: com a saída calada o microfone passa direto, sem emenda, e a volta não tem eco" {
    // Outro lado: 6 s falando, 3 s calado, 3 s falando de novo. Perto: sempre falando baixo
    // no meio, e nada nas pontas, para medir só o eco.
    var s: Cancelador = .{};
    defer s.release();
    const total = 48000 * 12;
    const far = try tt.allocator.alloc(i16, total);
    defer tt.allocator.free(far);
    var r: Rand = .{};
    var st: f32 = 0;
    for (far, 0..) |*v, t| v.* = if (t < 48000 * 6 or t >= 48000 * 9) falaLonge(&r, &st, t) else 0;
    var voltou_eco: f64 = 0;
    var voltou_saida: f64 = 0;
    var ultimo: i32 = 0;
    var salto: i32 = 0;
    var parados: u32 = 0;
    var t0: usize = 0;
    while (t0 < total) : (t0 += voz.frame_samples) {
        var pcm: [voz.frame_len]i16 = undefined;
        for (0..voz.frame_samples) |i| {
            const t = t0 + i;
            const perto: f32 = if (t >= 48000 * 65 / 10 and t < 48000 * 88 / 10) falaPerto(t) else 0;
            const v: i16 = @intFromFloat(std.math.clamp(ecoDe(far, t) + perto, -32768, 32767));
            pcm[i * 2] = v;
            pcm[i * 2 + 1] = v;
        }
        const antes = s.tratados;
        _ = s.process(&pcm, far[t0..][0..voz.frame_samples], true);
        if (s.tratados == antes) parados += 1;
        for (0..voz.frame_samples) |i| {
            const t = t0 + i;
            const o: i32 = pcm[i * 2];
            // Em volta da parada (7 s) com a voz passando: nenhum degrau.
            if (t > 48000 * 68 / 10 and t < 48000 * 87 / 10) salto = @max(salto, @as(i32, @intCast(@abs(o - ultimo))));
            ultimo = o;
            // O primeiro meio segundo de eco da volta.
            if (t >= 48000 * 9 + eco_atraso and t < 48000 * 95 / 10) {
                voltou_eco += ecoDe(far, t) * ecoDe(far, t);
                voltou_saida += @as(f64, @floatFromInt(o)) * @as(f64, @floatFromInt(o));
            }
        }
    }
    // Uns 2 dos 3 s calados sem tratar nada (mais o silêncio digital das pontas).
    try tt.expect(parados >= 95 and parados <= 120);
    try tt.expect(salto < 1200);
    // O filtro não esqueceu a sala: mais de 15 dB já no começo.
    try tt.expect(voltou_eco > 0);
    try tt.expect(voltou_saida * 31 < voltou_eco);
}

test "eco: parado, o som sai igual ao que entrou, um bloco depois" {
    var s: Cancelador = .{};
    defer s.release();
    const far: [voz.frame_samples]i16 = @splat(0);
    var antes: [bloco]i16 = @splat(0);
    for (0..80) |q| {
        var pcm: [voz.frame_len]i16 = undefined;
        for (0..voz.frame_samples) |i| @memset(pcm[i * 2 ..][0..2], @intFromFloat(falaPerto(q * voz.frame_samples + i)));
        var fim: [bloco]i16 = undefined;
        for (&fim, 0..) |*v, i| v.* = pcm[(bloco + i) * 2];
        const meio = pcm[0];
        _ = s.process(&pcm, &far, true);
        if (q > 55) {
            for (antes, 0..) |v, i| try tt.expectEqual(v, pcm[i * 2]);
            try tt.expectEqual(meio, pcm[bloco * 2]);
        }
        antes = fim;
    }
}
