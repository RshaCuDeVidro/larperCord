//! Lógica da voz que não depende de SDL, de rede nem de janela: nível do
//! microfone, limiar de detecção (fixo ou aprendido), aperte para falar,
//! filtros de captura, escolha de dispositivo pelo nome e qualidade da call
//! (os bipes e o toque de chamada ficam em core/sons.zig). A thread de voz
//! (net/voice.zig) e o teste de microfone (net/voz_audio.zig) usam as mesmas
//! funções, testadas aqui.
const std = @import("std");
const ruido = @import("ruido.zig");
const eco = @import("eco.zig");

pub const rate = 48000;
pub const frame_ms = 20;
pub const frame_samples = rate * frame_ms / 1000; // 960 por canal
pub const channels = 2;
/// Amostras de um quadro de 20 ms (intercaladas, os dois canais).
pub const frame_len = frame_samples * channels;

// --- Nível -----------------------------------------------------------------

pub const db_min: f32 = -80;
pub const db_silence: f32 = -100;

pub fn rmsOf(pcm: []const i16) f32 {
    if (pcm.len == 0) return 0;
    var sum: u64 = 0;
    for (pcm) |s| sum += @intCast(@as(i32, s) * @as(i32, s));
    return @floatCast(std.math.sqrt(@as(f64, @floatFromInt(sum)) / @as(f64, @floatFromInt(pcm.len))));
}

/// RMS (de i16) em dB relativos ao fundo de escala.
pub fn dbOf(rms: f32) f32 {
    if (rms < 0.5) return db_silence;
    return 20 * std.math.log10(rms / 32768);
}

/// Posição de um nível numa barra (0 = -80 dB, 1 = 0 dB).
pub fn dbToPos(db: f32) f32 {
    return std.math.clamp((db - db_min) / -db_min, 0, 1);
}

pub fn posToDb(pos: f32) f32 {
    return db_min + std.math.clamp(pos, 0, 1) * -db_min;
}

/// Sensibilidade salva (0..100, a posição na barra) em dB. O padrão é o
/// limiar antigo, fixo em RMS 120.
pub const default_sens: u8 = 39;

pub fn sensToDb(sens: u8) f32 {
    return posToDb(@as(f32, @floatFromInt(@min(sens, 100))) / 100);
}

pub fn dbToSens(db: f32) u8 {
    return @intFromFloat(std.math.round(dbToPos(db) * 100));
}

/// Volume de entrada: multiplica e satura (não dá a volta no i16).
pub fn applyGain(pcm: []i16, gain: f32) void {
    if (gain == 1) return;
    for (pcm) |*s| {
        const v = @as(f32, @floatFromInt(s.*)) * gain;
        s.* = @intFromFloat(std.math.clamp(v, -32768, 32767));
    }
}

// --- Filtros ---------------------------------------------------------------

/// Passa-altas de 2ª ordem (Butterworth, 90 Hz): tira ronco, vento e o zumbido
/// da rede elétrica sem mexer na voz. Um estado por canal.
pub const HighPass = struct {
    z1: [channels]f32 = @splat(0),
    z2: [channels]f32 = @splat(0),

    const fc = 90.0;
    const w0 = 2.0 * std.math.pi * fc / @as(comptime_float, rate);
    const q = std.math.sqrt1_2;

    fn coeffs() [5]f32 {
        const cs = @cos(@as(f64, w0));
        const alpha = @sin(@as(f64, w0)) / (2.0 * q);
        const a0 = 1.0 + alpha;
        const b0 = (1.0 + cs) / 2.0 / a0;
        return .{
            @floatCast(b0),
            @floatCast(-(1.0 + cs) / a0),
            @floatCast(b0),
            @floatCast(-2.0 * cs / a0),
            @floatCast((1.0 - alpha) / a0),
        };
    }

    pub fn process(h: *HighPass, pcm: []i16) void {
        const k = coeffs();
        var i: usize = 0;
        while (i < pcm.len) : (i += 1) {
            const ch = i % channels;
            const x: f32 = @floatFromInt(pcm[i]);
            const y = k[0] * x + h.z1[ch];
            h.z1[ch] = k[1] * x - k[3] * y + h.z2[ch];
            h.z2[ch] = k[2] * x - k[4] * y;
            // Silêncio longo: sem números subnormais (que custam caro).
            if (@abs(h.z1[ch]) < 1e-12) h.z1[ch] = 0;
            if (@abs(h.z2[ch]) < 1e-12) h.z2[ch] = 0;
            pcm[i] = @intFromFloat(std.math.clamp(y, -32768, 32767));
        }
    }
};

/// Acompanha o ruído de fundo: cai rápido quando fica mais silencioso e sobe
/// devagar, então a fala (que tem pausas) quase não o empurra para cima.
pub const NoiseFloor = struct {
    db: f32 = -60,
    frames: u32 = 0,

    /// Nos primeiros 2 s aprende depressa para os dois lados.
    const learn_frames = 100;
    const margin_db: f32 = 14;
    const min_threshold: f32 = -70;
    const max_threshold: f32 = -24;

    pub fn update(n: *NoiseFloor, level_db: f32) void {
        const l = @max(level_db, -90);
        if (n.frames < learn_frames) {
            n.frames += 1;
            n.db += (l - n.db) * 0.1;
        } else if (l < n.db) {
            n.db += (l - n.db) * 0.08;
        } else {
            n.db += @min(l - n.db, 12) * 0.002;
        }
    }

    /// O limiar do modo automático.
    pub fn threshold(n: *const NoiseFloor) f32 {
        return std.math.clamp(n.db + margin_db, min_threshold, max_threshold);
    }
};

/// Porta de ruído: abaixo do ruído de fundo + margem, abaixa o som; abre na
/// hora e fecha com folga, com rampa dentro do quadro para não estalar.
pub const Gate = struct {
    gain: f32 = 1,
    hold: u8 = 0,

    pub const margin_db: f32 = 8;
    const hold_frames = 6; // 120 ms
    const closed_gain: f32 = 0.05;

    pub fn process(g: *Gate, pcm: []i16, level_db: f32, open_db: f32) void {
        if (level_db >= open_db) {
            g.hold = hold_frames;
        } else if (g.hold > 0) g.hold -= 1;
        const target: f32 = if (g.hold > 0) 1 else closed_gain;
        if (target == 1 and g.gain == 1) return;
        const n: f32 = @floatFromInt(@max(pcm.len / channels, 1));
        const step = (target - g.gain) / n;
        var i: usize = 0;
        while (i < pcm.len) : (i += 1) {
            if (i % channels == 0) g.gain += step;
            pcm[i] = @intFromFloat(@as(f32, @floatFromInt(pcm[i])) * std.math.clamp(g.gain, 0, 1));
        }
        g.gain = target;
    }
};

// --- Captura: um quadro por vez --------------------------------------------

pub const Cfg = struct {
    gain: f32 = 1,
    threshold_db: f32 = -48.8,
    auto: bool = false,
    highpass: bool = true,
    gate: bool = false,
    /// O padrão de quem usa o app está em Settings (`voice_denoise`).
    denoise: ruido.Mode = .off,
    /// Cancelamento de eco (core/eco.zig; `voice_echo` em Settings): vale só com `far`.
    echo: bool = false,
    /// O que a call tocou na saída, alinhado com este quadro do microfone (mono, uma
    /// amostra por amostra de canal; net/eco_audio.zig). Nulo fora de uma call (o teste do
    /// microfone, gravar áudio): sem cancelamento.
    far: ?[]const i16 = null,
};

pub const Result = struct {
    rms: f32,
    /// Nível depois do volume, do passa-altas e do supressor, antes da porta.
    db: f32,
    /// O limiar em uso (o manual ou o aprendido).
    threshold_db: f32,
    voice: bool,
};

/// No automático, com o motor dizendo que não é voz, o nível não abre o
/// microfone: depois de limpo, o limiar aprendido fica tão baixo que uma batida
/// na mesa passaria. Com o limiar manual, quem manda é o que a pessoa escolheu.
pub fn isVoice(db: f32, threshold_db: f32, auto: bool, vad: ?f32) bool {
    if (db < threshold_db) return false;
    if (auto) if (vad) |p| return p >= vad_min;
    return true;
}

const vad_min: f32 = 0.5;

/// As etapas da captura, na ordem em que rodam (`Capture.process` segue esta tabela).
/// O eco sai antes do supressor: o cancelador aprende um caminho linear da caixa até o
/// microfone, e o RNNoise (com o atraso e o ganho que muda a cada quadro) quebraria isso;
/// e o nível vem depois dos dois, para o eco e o ruído não abrirem o microfone.
pub const Etapa = enum { volume, passa_altas, eco, supressor, nivel, porta };
pub const etapas = [_]Etapa{ .volume, .passa_altas, .eco, .supressor, .nivel, .porta };

/// Volume -> passa-altas -> eco -> supressor -> nível -> ruído de fundo -> porta.
/// O limiar sai do mesmo nível que a barra mostra, e esse nível já é o do som
/// limpo: o que aparece na tela é o que decide, e ruído que o supressor tirou
/// (ou o eco da caixa de som) não abre o microfone.
pub const Capture = struct {
    hp: HighPass = .{},
    aec: eco.Cancelador = .{},
    ns: ruido.Supressor = .{},
    floor: NoiseFloor = .{},
    gate: Gate = .{},

    /// Mais baixo que isto é uma sala vazia, com qualquer limiar.
    const quieto_db: f32 = -58;

    pub fn process(cap: *Capture, pcm: []i16, cfg: Cfg) Result {
        var vad: ?f32 = null;
        var rms: f32 = 0;
        var db: f32 = db_silence;
        var th: f32 = cfg.threshold_db;
        inline for (etapas) |e| switch (e) {
            .volume => applyGain(pcm, cfg.gain),
            .passa_altas => if (cfg.highpass) cap.hp.process(pcm),
            .eco => _ = cap.aec.process(pcm, cfg.far, cfg.echo),
            .supressor => {
                // O supressor só tira som: o que chega abaixo do limiar já não abriria o
                // microfone, e num quarto quieto ele descansa.
                const lim = (if (cfg.auto) cap.floor.threshold() else cfg.threshold_db) - 1;
                const ns = cap.ns.processAcima(pcm, cfg.denoise, @min(quieto_db, lim));
                vad = ns.vad;
                // Ligou ou desligou no meio: o fundo mudou de patamar de uma vez, e subir
                // devagar deixaria o ruído abrindo o microfone por muitos segundos.
                if (ns.switched) cap.floor.frames = 0;
            },
            .nivel => {
                rms = rmsOf(pcm);
                db = dbOf(rms);
                // Parado, o silêncio que ele entrega não é o fundo de verdade.
                if (!cap.ns.parado) cap.floor.update(db);
                th = if (cfg.auto) cap.floor.threshold() else cfg.threshold_db;
            },
            .porta => if (cfg.gate) cap.gate.process(pcm, db, cap.floor.db + Gate.margin_db),
        };
        return .{ .rms = rms, .db = db, .threshold_db = th, .voice = isVoice(db, th, cfg.auto, vad) };
    }

    /// O microfone parou (mudo, tecla do aperte para falar solta): sem o supressor até ele
    /// voltar. O cancelador de eco fica (ele levaria segundos para aprender a sala de novo
    /// a cada aperto da tecla); quem solta ele é a opção desligada ou o fim da call.
    pub fn idle(cap: *Capture) void {
        cap.ns.release();
    }

    /// O microfone fechou de vez (fim da call, a página de Voz fechou): nada fica.
    pub fn release(cap: *Capture) void {
        cap.ns.release();
        cap.aec.release();
    }
};

/// Decide se o quadro vai para a call.
pub const Talk = struct {
    last_voice_ms: i64 = -1_000_000,
    last_key_ms: i64 = -1_000_000,

    /// Depois do último quadro com voz (para não cortar o fim das palavras).
    pub const voice_tail_ms = 400;
    /// Pequena folga ao soltar a tecla.
    pub const ptt_tail_ms = 200;

    pub const In = struct {
        voice: bool = false,
        ptt: bool = false,
        key: bool = false,
        /// Mudo, surdo, imposto pelo servidor ou sem microfone.
        blocked: bool = false,
    };

    /// Aperte para falar com a tecla solta (e a folga já passou): nada deste
    /// quadro vai para a call, então não há por que tratá-lo.
    pub fn pttIdle(t: *const Talk, now: i64, ptt: bool, key: bool) bool {
        return ptt and !key and now - t.last_key_ms >= ptt_tail_ms;
    }

    pub fn update(t: *Talk, now: i64, in: In) bool {
        if (in.blocked) {
            t.* = .{};
            return false;
        }
        if (in.ptt) {
            if (in.key) t.last_key_ms = now;
            return now - t.last_key_ms < ptt_tail_ms;
        }
        if (in.voice) t.last_voice_ms = now;
        return now - t.last_voice_ms < voice_tail_ms;
    }
};

// --- Atalho do aperte para falar -------------------------------------------

/// Tecla (scancode do SDL) ou botão do mouse. Guardado como "k:44" ou "m:4".
pub const Binding = union(enum) {
    none,
    key: u16,
    mouse: u8,

    pub fn parse(s: []const u8) Binding {
        if (s.len < 3 or s[1] != ':') return .none;
        const n = std.fmt.parseInt(u16, s[2..], 10) catch return .none;
        return switch (s[0]) {
            'k' => if (n > 0 and n < 512) .{ .key = n } else .none,
            'm' => if (n > 0 and n < 32) .{ .mouse = @intCast(n) } else .none,
            else => .none,
        };
    }

    pub fn format(b: Binding, buf: []u8) []const u8 {
        return switch (b) {
            .none => "",
            .key => |k| std.fmt.bufPrint(buf, "k:{d}", .{k}) catch "",
            .mouse => |m| std.fmt.bufPrint(buf, "m:{d}", .{m}) catch "",
        };
    }

    /// Em um número só, para passar entre threads.
    pub fn encode(b: Binding) u32 {
        return switch (b) {
            .none => 0,
            .key => |k| (1 << 16) | @as(u32, k),
            .mouse => |m| (2 << 16) | @as(u32, m),
        };
    }

    pub fn decode(v: u32) Binding {
        return switch (v >> 16) {
            1 => .{ .key = @truncate(v) },
            2 => .{ .mouse = @truncate(v) },
            else => .none,
        };
    }
};

/// O estado da tecla depois de um evento: null = o evento não é da tecla.
pub fn pttFromEvent(b: Binding, ev: union(enum) { key: struct { code: u16, down: bool }, mouse: struct { button: u8, down: bool }, focus_lost }) ?bool {
    return switch (ev) {
        // Sem foco o SDL não vê mais a tecla: melhor parar de transmitir.
        .focus_lost => false,
        .key => |k| if (b == .key and b.key == k.code) k.down else null,
        .mouse => |m| if (b == .mouse and b.mouse == m.button) m.down else null,
    };
}

/// A tecla do atalho no Windows, para a thread de voz ler com o GetAsyncKeyState
/// mesmo sem foco (platform/ptt_global.zig). `.scan`: tecla de caractere
/// (letras, números, pontuação), pela posição física (scancode do conjunto 1,
/// o do teclado PS/2); o código virtual dela depende do layout e vem do
/// MapVirtualKeyW. Pelo caractere (VkKeyScanW) não dá: ele devolve a primeira
/// tecla que digita aquele caractere com qualquer modificador, e no ABNT2 a
/// "/?" viraria o Q (AltGr+Q também dá "/").
pub const WinKey = union(enum) { vk: u8, scan: u16, none };

/// Scancode do conjunto 1 de cada letra, A a Z (o SDL numera de 4 a 29).
const scan_letters = [26]u16{ 0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32, 0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C };

pub fn winKey(b: Binding) WinKey {
    return switch (b) {
        .none => .none,
        .mouse => |m| switch (m) {
            1 => .{ .vk = 0x01 }, // VK_LBUTTON
            2 => .{ .vk = 0x04 }, // VK_MBUTTON
            3 => .{ .vk = 0x02 }, // VK_RBUTTON
            4 => .{ .vk = 0x05 }, // VK_XBUTTON1
            5 => .{ .vk = 0x06 }, // VK_XBUTTON2
            else => .none,
        },
        // Scancodes do SDL (os do USB HID).
        .key => |k| switch (k) {
            4...29 => .{ .scan = scan_letters[k - 4] },
            30...39 => .{ .scan = 0x02 + (k - 30) }, // 1..9, 0
            45 => .{ .scan = 0x0C }, // - _
            46 => .{ .scan = 0x0D }, // = +
            47 => .{ .scan = 0x1A }, // [ {
            48 => .{ .scan = 0x1B }, // ] }
            49, 50 => .{ .scan = 0x2B }, // \ | (e a mesma posição no ISO)
            51 => .{ .scan = 0x27 }, // ; :  (o Ç do ABNT2)
            52 => .{ .scan = 0x28 }, // ' "
            53 => .{ .scan = 0x29 }, // ` ~
            54 => .{ .scan = 0x33 }, // , <
            55 => .{ .scan = 0x34 }, // . >
            56 => .{ .scan = 0x35 }, // / ?
            100 => .{ .scan = 0x56 }, // a tecla a mais do ISO, ao lado do Shift esquerdo
            135 => .{ .scan = 0x73 }, // a "/?" do ABNT2 (ろ no JIS)
            137 => .{ .scan = 0x7D }, // ¥ do JIS
            40 => .{ .vk = 0x0D },
            41 => .{ .vk = 0x1B },
            42 => .{ .vk = 0x08 },
            43 => .{ .vk = 0x09 },
            44 => .{ .vk = 0x20 },
            57 => .{ .vk = 0x14 },
            58...69 => .{ .vk = @intCast(0x70 + (k - 58)) }, // F1..F12
            70 => .{ .vk = 0x2C },
            71 => .{ .vk = 0x91 },
            72 => .{ .vk = 0x13 },
            73 => .{ .vk = 0x2D },
            74 => .{ .vk = 0x24 },
            75 => .{ .vk = 0x21 },
            76 => .{ .vk = 0x2E },
            77 => .{ .vk = 0x23 },
            78 => .{ .vk = 0x22 },
            79 => .{ .vk = 0x27 },
            80 => .{ .vk = 0x25 },
            81 => .{ .vk = 0x28 },
            82 => .{ .vk = 0x26 },
            83 => .{ .vk = 0x90 },
            84 => .{ .vk = 0x6F },
            85 => .{ .vk = 0x6A },
            86 => .{ .vk = 0x6D },
            87 => .{ .vk = 0x6B },
            // Dígitos, ponto e Enter do teclado numérico: com o NumLock desligado os
            // dígitos viram setas e Home/End, e o Enter tem o mesmo código do outro.
            // Esses só valem com a janela em foco (os eventos do SDL distinguem).
            88...99 => .none,
            101 => .{ .vk = 0x5D },
            104...115 => .{ .vk = @intCast(0x7C + (k - 104)) }, // F13..F24
            224 => .{ .vk = 0xA2 }, // Ctrl, Shift, Alt e Windows, esquerdos e direitos
            225 => .{ .vk = 0xA0 },
            226 => .{ .vk = 0xA4 },
            227 => .{ .vk = 0x5B },
            228 => .{ .vk = 0xA3 },
            229 => .{ .vk = 0xA1 },
            230 => .{ .vk = 0xA5 },
            231 => .{ .vk = 0x5C },
            else => .none,
        },
    };
}

// --- Dispositivos ----------------------------------------------------------

pub const max_name = 255;

/// O nome como dá para salvar no KDL das configurações (sem aspas, barras e
/// controle; ui/settings_state.zig não escreve esses).
pub fn cleanName(buf: []u8, name: []const u8) []const u8 {
    var n: usize = 0;
    for (name) |ch| {
        if (ch == '"' or ch == '\\' or ch < 0x20) continue;
        if (n == buf.len) break;
        buf[n] = ch;
        n += 1;
    }
    return buf[0..n];
}

/// `saved` (já limpo) é este dispositivo?
pub fn sameName(saved: []const u8, device: []const u8) bool {
    var buf: [max_name]u8 = undefined;
    return std.mem.eql(u8, saved, cleanName(&buf, device));
}

/// Qual dispositivo usar: null = o padrão do sistema (nada escolhido, ou o
/// escolhido sumiu; o nome continua salvo, e volta quando ele voltar).
pub fn pickDevice(saved: []const u8, names: []const []const u8) ?usize {
    if (saved.len == 0) return null;
    for (names, 0..) |n, i| if (sameName(saved, n)) return i;
    return null;
}

// --- Qualidade da call -----------------------------------------------------

pub const Quality = enum { unknown, good, fair, bad };

/// Pelo ping do gateway de voz (0 = ainda não mediu).
pub fn qualityOf(ping_ms: u32) Quality {
    if (ping_ms == 0) return .unknown;
    if (ping_ms < 120) return .good;
    if (ping_ms < 250) return .fair;
    return .bad;
}

// --- Quem cala o microfone -------------------------------------------------

/// O que fecha o microfone e a saída de uma conexão de voz (net/voice.zig): o que o gateway
/// pôs nela, os botões do app (na hora, sem esperar o gateway) e o servidor. Nas conexões das
/// transmissões, os botões do app ficam de fora, como antes. O falso mudo/surdo não entra
/// aqui: só muda o que o op 4 diz aos outros (net/call_json.zig `noFio`).
pub const Bloqueio = struct {
    conexao_mudo: bool = false,
    conexao_surdo: bool = false,
    app_mudo: bool = false,
    app_surdo: bool = false,
    servidor_mudo: bool = false,
    servidor_surdo: bool = false,
    /// A conexão da call (não a de uma transmissão).
    call: bool = true,

    pub fn mic(b: Bloqueio) bool {
        return b.conexao_mudo or b.conexao_surdo or (b.call and (b.app_mudo or b.app_surdo)) or b.servidor_mudo or b.servidor_surdo;
    }

    pub fn saida(b: Bloqueio) bool {
        return b.conexao_surdo or (b.call and b.app_surdo) or b.servidor_surdo;
    }
};

// --- Testes ----------------------------------------------------------------

// --- Fila de quem fala ------------------------------------------------------

/// Decide o que fazer com cada pacote de voz que chega. A rede entrega fora de
/// ordem, atrasa e perde; a fila do SDL toca num ritmo fixo.
pub const Jitter = struct {
    last_seq: u16 = 0,
    /// O relógio RTP do último pacote: anda sem parar, mesmo sem nada para mandar.
    last_ts: u32 = 0,
    /// Folga de áudio no começo de uma fala e sempre que a fila esvazia. Cresce
    /// quando a rede engasga e volta a encolher em falas sem engasgo.
    cushion_ms: u32 = cushion_min,
    starved: bool = false,
    /// Quadros inventados desde o último pacote.
    concealed: u16 = 0,
    /// Quem fala avisou que parou (ou nunca falou): não há o que inventar.
    ended: bool = true,
    /// Chegaram quadros de silêncio: o próximo pacote abre uma fala nova, mesmo
    /// chegando logo (a sequência e o relógio seguem como se nada fosse).
    silent: bool = false,
    /// De quanto em quanto o dispositivo puxa áudio. Menos que isso na fila é buraco.
    pull_ms: u32 = 22,

    pub const cushion_min: u32 = 60;
    pub const cushion_max: u32 = 140;
    const cushion_step: u32 = 20;
    /// Quanto a fila pode passar da folga antes de descartar quadros.
    const behind_ms: u32 = 120;
    /// Daqui para cima (a thread ficou parada) é melhor recomeçar no presente.
    const reset_ms: u32 = 500;
    /// Buraco maior que isso: inventar soa pior que o silêncio.
    const max_lost: u16 = 3;
    /// Mais atrasado que isso não é pacote fora de ordem: a sequência recomeçou.
    const late_window: i16 = 64;
    /// Quadros inventados numa falta, o último termina em zero. O Opus já vai
    /// baixando o volume sozinho; depois disso soaria como um robô.
    const max_conceal: u16 = 3;

    pub const Plan = struct {
        /// Já passou o momento dele: nem decodifica.
        late: bool = false,
        /// Joga a fila fora antes de tudo.
        clear: bool = false,
        /// Silêncio antes do áudio.
        pad_ms: u32 = 0,
        /// Quadros perdidos que vêm antes deste.
        lost: u16 = 0,
        /// Decodifica (o Opus precisa ver), mas não toca: a fila está atrasada.
        skip: bool = false,
        /// Quem fala parou de mandar um pouco (a porta de ruído dele): a rede não tem culpa.
        paused: bool = false,
        /// Este áudio não continua de onde o anterior parou.
        gap: bool = false,
        /// Perdeu tanto que o decodificador ficou em outra hora: ele recomeça do zero.
        fresh: bool = false,
        /// Voltou depois dos quadros de silêncio: a fila secou no silêncio dele, e
        /// não na rede. O decodificador viu o silêncio e continua de onde parou.
        resumed: bool = false,
    };

    /// A folga nunca pode ser menor que uma puxada do dispositivo mais um quadro.
    fn floorMs(j: *const Jitter) u32 {
        return @max(cushion_min, j.pull_ms + frame_ms);
    }

    fn roofMs(j: *const Jitter) u32 {
        return @max(cushion_max, j.floorMs() + 4 * cushion_step);
    }

    pub fn plan(j: *Jitter, seq: u16, ts: u32, new_spurt: bool, queued_ms: u32) Plan {
        const concealed = j.concealed;
        const diff: i16 = @bitCast(seq -% j.last_seq);
        // Voltou logo depois dos quadros de silêncio: é fala nova para a folga. Sem
        // isso a volta vinha com a fila seca, e o Opus inventava no meio da fala.
        const resumed = !new_spurt and j.silent and diff > 0 and queued_ms <= j.cushion_ms + behind_ms;
        if (new_spurt or resumed) {
            if (!j.starved) j.cushion_ms -|= cushion_step;
            j.cushion_ms = @max(j.floorMs(), j.cushion_ms);
            j.starved = false;
            j.last_seq = seq;
            j.last_ts = ts;
            j.concealed = 0;
            j.ended = false;
            j.silent = false;
            return .{ .pad_ms = j.cushion_ms -| queued_ms, .gap = true, .resumed = resumed };
        }
        j.cushion_ms = @max(j.floorMs(), j.cushion_ms);
        if (diff <= 0 and diff >= -late_window) return .{ .late = true };
        j.silent = false;
        const lost: u16 = if (diff > 0) @intCast(diff - 1) else 0;
        // A sequência só anda com pacote; o relógio anda sempre. Relógio à frente
        // da sequência é tempo em que ele não mandou nada, e não atraso da rede.
        const ticks: i32 = @bitCast(ts -% j.last_ts);
        const paused = diff > 0 and @divTrunc(ticks, frame_samples) > diff;
        j.last_seq = seq;
        j.last_ts = ts;
        j.concealed = 0;
        j.ended = false;
        if (queued_ms > j.cushion_ms + reset_ms) return .{ .clear = true, .pad_ms = j.cushion_ms };
        if (queued_ms > j.cushion_ms + behind_ms) return .{ .skip = true };
        var out: Plan = .{ .lost = if (lost <= max_lost) lost -| concealed else 0, .fresh = lost > max_lost, .paused = paused, .gap = paused or lost > max_lost };
        if (paused) {
            // Refaz a folga dentro da pausa dele, onde ninguém ouve.
            out.pad_ms = j.cushion_ms -| queued_ms;
            return out;
        }
        if (concealed > 0 or queued_ms == 0) {
            // Faltou áudio no meio da fala: a próxima fala já começa com mais folga.
            // Nesta, silêncio não entra: o buraco só ficaria maior. O que atrasou
            // costuma chegar junto e refaz a fila, e `conceal` cobre o resto.
            j.starved = true;
            j.cushion_ms = @min(j.roofMs(), j.cushion_ms + cushion_step);
        }
        return out;
    }

    pub const Conceal = enum { none, frame, last };

    /// A cada volta da thread: a fila seca antes da próxima volta? Melhor a voz do
    /// Opus se apagando que um corte seco no meio da onda.
    pub fn conceal(j: *Jitter, queued_ms: u32) Conceal {
        if (j.ended or queued_ms >= j.pull_ms or j.concealed >= max_conceal) return .none;
        j.concealed += 1;
        return if (j.concealed == max_conceal) .last else .frame;
    }

    /// Quadro de silêncio: quem fala avisou que parou. Diz se ele entra na fila:
    /// são 20 ms de verdade da fala dele, e tocá-los guarda a folga para quando
    /// ele voltar logo em seguida, em vez de deixar a fila secar no silêncio. O
    /// primeiro traz o fim da fala (o Opus vai apagando) e entra sempre; os outros
    /// só até a folga, e o que passar dela (atraso de um engasgo) escoa no silêncio.
    pub fn silenceFrame(j: *Jitter, seq: u16, ts: u32, queued_ms: u32) bool {
        const first = !j.ended;
        j.ended = true;
        const diff: i16 = @bitCast(seq -% j.last_seq);
        if (diff <= 0) return false;
        j.last_seq = seq;
        j.last_ts = ts;
        j.silent = true;
        return if (first) queued_ms <= j.cushion_ms + behind_ms else queued_ms < j.cushion_ms;
    }
};

/// Emenda sem estalo. Quando o áudio não continua de onde parou (depois de silêncio
/// ou de um quadro jogado fora), o começo do próximo parte do último valor tocado.
pub const Seam = struct {
    last: [channels]i16 = .{ 0, 0 },
    broken: bool = false,

    const ramp = rate * 3 / 1000;

    /// Todo áudio passa por aqui antes de entrar na fila, em ordem.
    pub fn apply(s: *Seam, pcm: []i16) void {
        const frames = pcm.len / channels;
        if (frames == 0) return;
        if (s.broken) {
            s.broken = false;
            const n: i32 = @intCast(@min(ramp, frames));
            for (0..channels) |ch| {
                const gap = @as(i32, s.last[ch]) - pcm[ch];
                var i: i32 = 0;
                while (i < n) : (i += 1) {
                    const at = @as(usize, @intCast(i)) * channels + ch;
                    const v = @as(i32, pcm[at]) + @divTrunc(gap * (n - i), n);
                    pcm[at] = @intCast(std.math.clamp(v, -32768, 32767));
                }
            }
        }
        s.last = pcm[pcm.len - channels ..][0..channels].*;
    }

    /// Entrou silêncio na fila.
    pub fn silence(s: *Seam) void {
        s.last = .{ 0, 0 };
        s.broken = true;
    }

    /// Um quadro decodificado não entrou na fila.
    pub fn dropped(s: *Seam) void {
        s.broken = true;
    }

    /// O último quadro inventado: termina em zero, a fila pode acabar sem estalo.
    pub fn fadeOut(s: *Seam, pcm: []i16) void {
        s.apply(pcm);
        const frames = pcm.len / channels;
        for (0..frames) |i| {
            const k: i32 = @intCast(frames - 1 - i);
            for (0..channels) |ch| {
                const at = i * channels + ch;
                pcm[at] = @intCast(@divTrunc(@as(i32, pcm[at]) * k, @as(i32, @intCast(frames))));
            }
        }
        s.silence();
    }
};

const t_expect = std.testing.expect;
const t_eq = std.testing.expectEqual;

/// Um quadro de seno (`amp` em i16), dos dois canais.
fn tone(pcm: []i16, hz: f32, amp: f32, phase: *f32) void {
    var i: usize = 0;
    while (i < pcm.len) : (i += 2) {
        const v: i16 = @intFromFloat(@sin(phase.*) * amp);
        pcm[i] = v;
        pcm[i + 1] = v;
        phase.* += 2 * std.math.pi * hz / rate;
    }
}

test "nível: o limiar antigo (RMS 120) é o padrão" {
    try std.testing.expectApproxEqAbs(@as(f32, -48.7), dbOf(120), 0.1);
    try std.testing.expectApproxEqAbs(dbOf(120), sensToDb(default_sens), 0.5);
    try t_eq(db_silence, dbOf(0));
    try t_eq(@as(f32, 0), dbToPos(-120));
    try t_eq(@as(f32, 1), dbToPos(3));
    try t_eq(@as(u8, 50), dbToSens(sensToDb(50)));
    try t_eq(@as(f32, 0), rmsOf(&.{}));
    try std.testing.expectApproxEqAbs(@as(f32, 100), rmsOf(&.{ 100, -100, 100, -100 }), 0.01);
}

test "volume satura em vez de dar a volta" {
    var pcm = [_]i16{ 30000, -30000, 100, 0 };
    applyGain(&pcm, 2);
    try t_eq(@as(i16, 32767), pcm[0]);
    try t_eq(@as(i16, -32768), pcm[1]);
    try t_eq(@as(i16, 200), pcm[2]);
    applyGain(&pcm, 0);
    try t_eq(@as(i16, 0), pcm[0]);
}

test "passa-altas tira ronco e deixa a voz" {
    var low: HighPass = .{};
    var high: HighPass = .{};
    var ph: f32 = 0;
    var ph2: f32 = 0;
    var pcm: [frame_len]i16 = undefined;
    var low_rms: f32 = 0;
    var high_rms: f32 = 0;
    // Passa alguns quadros antes de medir (o filtro assenta).
    for (0..20) |_| {
        tone(&pcm, 30, 8000, &ph);
        low.process(&pcm);
        low_rms = rmsOf(&pcm);
        tone(&pcm, 1000, 8000, &ph2);
        high.process(&pcm);
        high_rms = rmsOf(&pcm);
    }
    const in_rms = 8000.0 * std.math.sqrt1_2;
    // 30 Hz: 2ª ordem a 90 Hz, cerca de -19 dB.
    try t_expect(low_rms < in_rms * 0.2);
    // 1 kHz passa praticamente igual.
    try std.testing.expectApproxEqRel(@as(f32, in_rms), high_rms, 0.03);
    // Silêncio continua silêncio (sem estado perdido).
    var quiet: HighPass = .{};
    var zero: [frame_len]i16 = @splat(0);
    quiet.process(&zero);
    try t_eq(@as(f32, 0), rmsOf(&zero));
}

test "ruído de fundo: aprende, não confunde fala com ruído, acompanha mudança" {
    var n: NoiseFloor = .{};
    for (0..150) |_| n.update(-55);
    try std.testing.expectApproxEqAbs(@as(f32, -55), n.db, 1);
    try std.testing.expectApproxEqAbs(@as(f32, -41), n.threshold(), 1);
    // Fala com pausas: 1,5 s de voz, 0,3 s de ruído, por 18 s.
    for (0..10) |_| {
        for (0..75) |_| n.update(-20);
        for (0..15) |_| n.update(-55);
    }
    try t_expect(n.threshold() < -36);
    // O ambiente ficou mais barulhento: em 10 s o limiar passa do ruído novo.
    for (0..500) |_| n.update(-44);
    try t_expect(n.threshold() > -44);
    // Mais silencioso: cai logo.
    for (0..50) |_| n.update(-70);
    try t_expect(n.db < -65);
    // Silêncio digital não leva o limiar para baixo de tudo.
    for (0..500) |_| n.update(db_silence);
    try t_eq(NoiseFloor.min_threshold, n.threshold());
}

test "porta de ruído fecha no ruído, abre na voz, com folga" {
    var g: Gate = .{};
    var ph: f32 = 0;
    var pcm: [frame_len]i16 = undefined;
    // Aberta com voz: não mexe.
    tone(&pcm, 500, 8000, &ph);
    const before = rmsOf(&pcm);
    g.process(&pcm, -20, -40);
    try t_eq(before, rmsOf(&pcm));
    // A folga segura as primeiras palavras caladas.
    for (0..Gate.hold_frames - 1) |_| {
        tone(&pcm, 500, 800, &ph);
        const b = rmsOf(&pcm);
        g.process(&pcm, -60, -40);
        try t_eq(b, rmsOf(&pcm));
    }
    // Depois fecha (com rampa) e fica baixo.
    tone(&pcm, 500, 800, &ph);
    g.process(&pcm, -60, -40);
    tone(&pcm, 500, 800, &ph);
    const b2 = rmsOf(&pcm);
    g.process(&pcm, -60, -40);
    try t_expect(rmsOf(&pcm) < b2 * 0.1);
    // Voz de novo: abre.
    tone(&pcm, 500, 8000, &ph);
    g.process(&pcm, -20, -40);
    tone(&pcm, 500, 8000, &ph);
    const b3 = rmsOf(&pcm);
    g.process(&pcm, -20, -40);
    try t_eq(b3, rmsOf(&pcm));
}

test "captura: limiar manual, automático e volume de entrada" {
    var cap: Capture = .{};
    var ph: f32 = 0;
    var pcm: [frame_len]i16 = undefined;
    // Manual: decide pelo limiar pedido.
    tone(&pcm, 1000, 2000, &ph);
    var r = cap.process(&pcm, .{ .threshold_db = -40 });
    try t_expect(r.voice);
    try std.testing.expectApproxEqAbs(@as(f32, -27.3), r.db, 1);
    tone(&pcm, 1000, 2000, &ph);
    r = cap.process(&pcm, .{ .threshold_db = -20 });
    try t_expect(!r.voice);
    try t_eq(@as(f32, -20), r.threshold_db);
    // Volume dobrado sobe 6 dB.
    tone(&pcm, 1000, 2000, &ph);
    r = cap.process(&pcm, .{ .threshold_db = -40, .gain = 2 });
    try std.testing.expectApproxEqAbs(@as(f32, -21.3), r.db, 1);
    // Automático: o ruído constante não conta como voz, a voz conta.
    var auto: Capture = .{};
    for (0..200) |_| {
        tone(&pcm, 1000, 60, &ph);
        r = auto.process(&pcm, .{ .auto = true });
    }
    try t_expect(!r.voice);
    tone(&pcm, 1000, 4000, &ph);
    r = auto.process(&pcm, .{ .auto = true });
    try t_expect(r.voice);
}

test "captura com supressor: ruído limpo não abre o microfone, e trocar não atrapalha" {
    var cap: Capture = .{};
    defer cap.release();
    var seed: u32 = 777;
    var pcm: [frame_len]i16 = undefined;
    const noise = struct {
        fn fill(out: []i16, s: *u32) void {
            var i: usize = 0;
            while (i < out.len) : (i += 2) {
                s.* = s.* *% 1664525 +% 1013904223;
                const v: i16 = @intFromFloat((@as(f32, @floatFromInt(s.* >> 8)) / (1 << 24) * 2 - 1) * 3000);
                out[i] = v;
                out[i + 1] = v;
            }
        }
    };
    const cfg_off: Cfg = .{ .threshold_db = -48.8 };
    const cfg_on: Cfg = .{ .threshold_db = -48.8, .denoise = .rnnoise };
    // Sem o supressor o ruído passa do limiar, e é ele que vai para a call.
    var r: Result = undefined;
    for (0..60) |_| {
        noise.fill(&pcm, &seed);
        r = cap.process(&pcm, cfg_off);
    }
    try t_expect(r.voice);
    const loud = r.db;
    // Ligado na mesma captura: o nível (o da barra) é o do som limpo.
    for (0..60) |_| {
        noise.fill(&pcm, &seed);
        r = cap.process(&pcm, cfg_on);
    }
    try t_expect(!r.voice);
    try t_expect(r.db < loud - 20);
    try std.testing.expectApproxEqAbs(r.db, dbOf(rmsOf(&pcm)), 0.01);
    // O ruído de fundo reaprende: desligar não deixa o automático aberto por segundos.
    const quiet_floor = cap.floor.db;
    for (0..30) |_| {
        noise.fill(&pcm, &seed);
        r = cap.process(&pcm, .{ .auto = true });
    }
    try t_expect(cap.floor.db > quiet_floor + 20);
    try t_expect(!r.voice);
    cap.release();
    try t_eq(@as(?*anyopaque, null), cap.ns.state);
}

test "captura: a ordem das etapas, com o eco antes do supressor" {
    const idx = struct {
        fn of(e: Etapa) usize {
            return std.mem.indexOfScalar(Etapa, &etapas, e).?;
        }
    }.of;
    // Cada etapa uma vez só.
    try t_eq(std.enums.values(Etapa).len, etapas.len);
    for (std.enums.values(Etapa)) |e| try t_eq(@as(usize, 1), std.mem.count(Etapa, &etapas, &.{e}));
    // O cancelador vê o caminho linear da caixa até o microfone: depois do volume e do
    // passa-altas (lineares, ele aprende junto), antes do RNNoise e da porta (não lineares).
    try t_expect(idx(.volume) < idx(.eco));
    try t_expect(idx(.passa_altas) < idx(.eco));
    try t_expect(idx(.eco) < idx(.supressor));
    try t_expect(idx(.eco) < idx(.porta));
    // O nível (o da barra e o da detecção de voz) é o do som já sem eco e sem ruído.
    try t_expect(idx(.eco) < idx(.nivel) and idx(.supressor) < idx(.nivel));
    try t_expect(idx(.nivel) < idx(.porta));
}

test "captura com eco: o eco da caixa não abre o microfone, e sem referência nada muda" {
    var cap: Capture = .{};
    defer cap.release();
    var pcm: [frame_len]i16 = undefined;
    var far_buf: [frame_samples * 200]i16 = undefined;
    var seed: u32 = 4242;
    var lp: f32 = 0;
    for (&far_buf) |*v| {
        seed = seed *% 1664525 +% 1013904223;
        lp = lp * 0.8 + (@as(f32, @floatFromInt(seed >> 8)) / (1 << 24) * 2 - 1) * 0.2;
        v.* = @intFromFloat(lp * 12000);
    }
    // O microfone ouve a caixa 20 ms depois (um quadro), mais fraca; a referência chega
    // na hora (como o anel entrega).
    const cfg: Cfg = .{ .threshold_db = -48.8, .highpass = false, .echo = true };
    var r: Result = undefined;
    const before = live_echo();
    for (1..200) |f| {
        const far = far_buf[f * frame_samples ..][0..frame_samples];
        const old = far_buf[(f - 1) * frame_samples ..][0..frame_samples];
        for (0..frame_samples) |i| {
            pcm[i * 2] = @divTrunc(old[i], 2);
            pcm[i * 2 + 1] = @divTrunc(old[i], 2);
        }
        var c = cfg;
        c.far = far;
        r = cap.process(&pcm, c);
        if (f == 1) try t_eq(before + 1, live_echo());
    }
    // Aprendido, o que sobra do eco fica abaixo do limiar.
    try t_expect(!r.voice);
    // Sem referência (fora da call): um quadro de volta ao cru, o estado sai, e daí em
    // diante o som passa como veio.
    @memset(&pcm, 9000);
    _ = cap.process(&pcm, .{ .highpass = false, .echo = true });
    try t_eq(before, live_echo());
    @memset(&pcm, 9000);
    _ = cap.process(&pcm, .{ .highpass = false, .echo = true });
    for (pcm) |v| try t_eq(@as(i16, 9000), v);
}

fn live_echo() i32 {
    return eco.live.load(.monotonic);
}

test "automático com motor: a probabilidade de voz decide junto com o nível" {
    try t_expect(isVoice(-20, -40, true, 0.9));
    try t_expect(!isVoice(-20, -40, true, 0.1));
    try t_expect(!isVoice(-50, -40, true, 0.9));
    // Sem estimativa (motor desligado ou em transição): só o nível.
    try t_expect(isVoice(-20, -40, true, null));
    // Limiar manual: a probabilidade não manda.
    try t_expect(isVoice(-20, -40, false, 0.1));
}

test "detecção de voz: rabo de 400 ms" {
    var t: Talk = .{};
    try t_expect(!t.update(1000, .{}));
    try t_expect(t.update(1020, .{ .voice = true }));
    try t_expect(t.update(1040, .{}));
    try t_expect(t.update(1419, .{}));
    try t_expect(!t.update(1420, .{}));
    // Mudo corta na hora e esquece o rabo.
    try t_expect(t.update(2000, .{ .voice = true }));
    try t_expect(!t.update(2020, .{ .voice = true, .blocked = true }));
    try t_expect(!t.update(2040, .{}));
}

test "fila de voz: ordem, perdas e folga" {
    var j: Jitter = .{};
    const f = frame_samples;
    // Começo de fala: folga inteira, sem contar perda nenhuma.
    var p = j.plan(1000, 0, true, 0);
    try t_eq(@as(u32, 60), p.pad_ms);
    try t_eq(@as(u16, 0), p.lost);
    // Em ordem, com fila normal: nada a fazer.
    p = j.plan(1001, f, false, 60);
    try t_eq(Jitter.Plan{}, p);
    // Um perdido: conta um.
    p = j.plan(1003, 3 * f, false, 60);
    try t_eq(@as(u16, 1), p.lost);
    try t_expect(!p.late and !p.paused);
    // O perdido chegou depois: não toca e não volta a sequência.
    p = j.plan(1002, 2 * f, false, 60);
    try t_expect(p.late);
    // O próximo em ordem não vira perda inventada.
    p = j.plan(1004, 4 * f, false, 60);
    try t_eq(@as(u16, 0), p.lost);
    // Repetido também é atrasado.
    try t_expect(j.plan(1004, 4 * f, false, 60).late);
    // Buraco grande: não inventa, e o que vem depois não continua de onde parou.
    p = j.plan(1020, 20 * f, false, 60);
    try t_eq(@as(u16, 0), p.lost);
    try t_expect(p.gap);
    // A sequência dá a volta sem contar como atraso.
    j.last_seq = 65535;
    j.last_ts = 0;
    p = j.plan(0, f, false, 60);
    try t_expect(!p.late);
    try t_eq(@as(u16, 0), p.lost);
    // O relógio também dá a volta sem parecer pausa.
    j.last_seq = 10;
    j.last_ts = 0xFFFF_FFFF - 100;
    p = j.plan(11, f - 101, false, 60);
    try t_expect(!p.paused);
    // Recomeçou lá atrás, sem pausa: aceita em vez de calar a pessoa.
    j.last_seq = 30000;
    try t_expect(!j.plan(100, 0, false, 60).late);
}

test "fila de voz: esvaziar aumenta a folga, atraso descarta" {
    const f = frame_samples;
    var j: Jitter = .{ .last_seq = 1, .last_ts = f };
    // Esvaziou: a folga cresce para a próxima fala, e nesta não entra silêncio.
    var p = j.plan(2, 2 * f, false, 0);
    try t_eq(@as(u32, 0), p.pad_ms);
    try t_eq(@as(u32, 80), j.cushion_ms);
    try t_expect(j.starved);
    // Até o teto.
    for (3..20) |i| _ = j.plan(@intCast(i), @intCast(i * f), false, 0);
    try t_eq(Jitter.cushion_max, j.cushion_ms);
    // A próxima fala teve engasgo antes: mantém a folga.
    p = j.plan(100, 100 * f, true, 0);
    try t_eq(Jitter.cushion_max, p.pad_ms);
    // Uma fala sem engasgo encolhe aos poucos, até o piso.
    p = j.plan(200, 200 * f, true, 0);
    try t_eq(Jitter.cushion_max - 20, p.pad_ms);
    j = .{ .last_seq = 1 };
    _ = j.plan(300, 300 * f, true, 0);
    try t_eq(Jitter.cushion_min, j.cushion_ms);
    // Fila ainda com áudio no começo da fala: só completa.
    try t_eq(@as(u32, 20), j.plan(400, 400 * f, true, 40).pad_ms);
    // Passou da folga: descarta o quadro, sem cortar a fila.
    j = .{ .last_seq = 1, .last_ts = f };
    p = j.plan(2, 2 * f, false, 200);
    try t_expect(p.skip and !p.clear);
    // Muito atrasada: recomeça.
    p = j.plan(3, 3 * f, false, 700);
    try t_expect(p.clear);
    try t_eq(Jitter.cushion_min, p.pad_ms);
    // Perda com a fila vazia: reconstrói o que perdeu, sem silêncio.
    j = .{ .last_seq = 1, .last_ts = f };
    p = j.plan(4, 4 * f, false, 0);
    try t_eq(@as(u16, 2), p.lost);
    try t_eq(@as(u32, 0), p.pad_ms);
}

test "fila de voz: pausa de quem fala não é culpa da rede" {
    const f = frame_samples;
    var j: Jitter = .{ .last_seq = 1, .last_ts = f };
    // A porta de ruído dele fechou por 100 ms: a sequência andou um, o relógio cinco.
    var p = j.plan(2, 6 * f, false, 0);
    try t_expect(p.paused and p.gap);
    try t_eq(@as(u32, 60), p.pad_ms);
    try t_expect(!j.starved);
    try t_eq(Jitter.cushion_min, j.cushion_ms);
    // Pausa curta, com áudio na fila: só completa a folga, dentro da pausa.
    p = j.plan(3, 8 * f, false, 25);
    try t_expect(p.paused);
    try t_eq(@as(u32, 35), p.pad_ms);
    // A mesma fila vazia com o relógio em dia é a rede engasgando.
    p = j.plan(4, 9 * f, false, 0);
    try t_expect(!p.paused);
    try t_expect(j.starved);
    try t_eq(@as(u32, 80), j.cushion_ms);
}

test "fila de voz: inventa antes de secar, e nunca depois do fim" {
    const f = frame_samples;
    var j: Jitter = .{};
    // Ninguém falou ainda.
    try t_eq(Jitter.Conceal.none, j.conceal(0));
    _ = j.plan(1, f, true, 0);
    // Com áudio de sobra, nada.
    try t_eq(Jitter.Conceal.none, j.conceal(60));
    // Vai secar: três quadros, o último termina em zero, e para.
    try t_eq(Jitter.Conceal.frame, j.conceal(10));
    try t_eq(Jitter.Conceal.frame, j.conceal(10));
    try t_eq(Jitter.Conceal.last, j.conceal(10));
    try t_eq(Jitter.Conceal.none, j.conceal(0));
    // O pacote atrasado chegou: não conta de novo o que já foi inventado, e a folga cresce.
    var p = j.plan(3, 3 * f, false, 30);
    try t_eq(@as(u16, 0), p.lost);
    try t_eq(@as(u32, 0), p.pad_ms);
    try t_expect(j.starved);
    try t_eq(@as(u32, 80), j.cushion_ms);
    // Dois perdidos, um já inventado: falta um.
    try t_eq(Jitter.Conceal.frame, j.conceal(0));
    p = j.plan(6, 6 * f, false, 30);
    try t_eq(@as(u16, 1), p.lost);
    // Quadro de silêncio: quem fala parou, não inventa, e a sequência não vira perda.
    _ = j.silenceFrame(7, 7 * f, 30);
    try t_eq(Jitter.Conceal.none, j.conceal(0));
    p = j.plan(8, 8 * f, false, 30);
    try t_eq(@as(u16, 0), p.lost);
}

test "fila de voz: volta logo depois dos quadros de silêncio" {
    const f = frame_samples;
    var j: Jitter = .{};
    _ = j.plan(1, f, true, 0);
    // O primeiro silêncio entra na fila mesmo com a folga cheia (é o fim da fala),
    // e não se inventa nada.
    try t_expect(j.silenceFrame(2, 2 * f, 70));
    try t_eq(Jitter.Conceal.none, j.conceal(0));
    // Os outros, só até a folga: o atraso que sobrou escoa no silêncio.
    try t_expect(!j.silenceFrame(3, 3 * f, 60));
    try t_expect(j.silenceFrame(4, 4 * f, 40));
    // Repetido ou fora de ordem, não entra.
    try t_expect(!j.silenceFrame(4, 4 * f, 0));
    // Voltou antes de 250 ms, com a sequência e o relógio seguidos: completa a
    // folga, sem chamar de perda nem culpar a rede.
    var p = j.plan(5, 5 * f, false, 20);
    try t_expect(p.resumed and p.gap and !p.paused and !p.fresh);
    try t_eq(@as(u32, 40), p.pad_ms);
    try t_eq(@as(u16, 0), p.lost);
    try t_expect(!j.starved);
    // Depois disso, o meio da fala segue como sempre.
    p = j.plan(6, 6 * f, false, 60);
    try t_expect(!p.resumed and !p.gap);
    try t_eq(@as(u32, 0), p.pad_ms);
    // Um pacote de antes do silêncio chegando tarde não abre fala nova.
    try t_expect(j.silenceFrame(7, 7 * f, 30));
    try t_expect(j.plan(6, 6 * f, false, 60).late);
    try t_expect(j.plan(8, 8 * f, false, 60).resumed);
    // Fila muito atrasada na volta: segue o caminho de sempre e descarta.
    _ = j.silenceFrame(9, 9 * f, 60);
    p = j.plan(10, 10 * f, false, 300);
    try t_expect(!p.resumed and p.skip);
}

test "fila de voz: dispositivo que puxa muito de uma vez pede mais folga" {
    var j: Jitter = .{ .pull_ms = 86 };
    const p = j.plan(1, 0, true, 0);
    try t_eq(@as(u32, 106), p.pad_ms);
    try t_eq(Jitter.Conceal.frame, j.conceal(80));
}

test "emenda: sem degrau depois de silêncio ou quadro perdido" {
    var s: Seam = .{};
    var pcm: [960 * 2]i16 = @splat(8000);
    // Em sequência, nada muda.
    s.apply(&pcm);
    try t_eq(@as(i16, 8000), pcm[0]);
    // Depois de silêncio, parte de zero e chega no valor certo.
    s.silence();
    pcm = @splat(8000);
    s.apply(&pcm);
    try t_expect(pcm[0] < 200 and pcm[0] > -200);
    try t_eq(@as(i16, 8000), pcm[1000]);
    // Quadro jogado fora: parte de onde parou.
    s.dropped();
    pcm = @splat(-8000);
    s.apply(&pcm);
    try t_expect(pcm[0] > 7000);
    try t_eq(@as(i16, -8000), pcm[1000]);
    // O último inventado termina em zero, e o próximo parte de zero.
    pcm = @splat(-8000);
    s.fadeOut(&pcm);
    try t_eq(@as(i16, 0), pcm[pcm.len - 1]);
    try t_expect(s.broken);
}

test "aperte para falar: tecla manda, voz não; folga ao soltar" {
    var t: Talk = .{};
    try t_expect(!t.update(1000, .{ .ptt = true, .voice = true }));
    try t_expect(t.update(1020, .{ .ptt = true, .key = true }));
    try t_expect(t.update(1040, .{ .ptt = true, .key = true }));
    try t_expect(t.update(1239, .{ .ptt = true }));
    try t_expect(!t.update(1240, .{ .ptt = true }));
    // Só fica ocioso depois da folga: o fim da fala ainda é tratado.
    try t_expect(!t.pttIdle(1239, true, false));
    try t_expect(t.pttIdle(1240, true, false));
    try t_expect(!t.pttIdle(1240, true, true));
    try t_expect(!t.pttIdle(1240, false, false));
    // Bloqueado (mudo pelo servidor) não transmite nem com a tecla.
    try t_expect(!t.update(1300, .{ .ptt = true, .key = true, .blocked = true }));
}

test "atalho: vai e volta como texto e como número" {
    var buf: [16]u8 = undefined;
    for ([_]Binding{ .{ .key = 44 }, .{ .key = 511 }, .{ .mouse = 4 } }) |b| {
        const s = b.format(&buf);
        try t_eq(b, Binding.parse(s));
        try t_eq(b, Binding.decode(b.encode()));
    }
    try t_eq(Binding.none, Binding.parse(""));
    try t_eq(Binding.none, Binding.parse("k:0"));
    try t_eq(Binding.none, Binding.parse("k:9999"));
    try t_eq(Binding.none, Binding.parse("m:99"));
    try t_eq(Binding.none, Binding.parse("x:4"));
    try t_eq(Binding.none, Binding.parse("k:abc"));
    try t_eq(Binding.none, Binding.decode(0));
    const none: Binding = .none;
    try t_eq(@as(usize, 0), none.format(&buf).len);
}

test "atalho: só a tecla certa muda o estado; perder o foco solta" {
    const b: Binding = .{ .key = 44 };
    try t_eq(@as(?bool, true), pttFromEvent(b, .{ .key = .{ .code = 44, .down = true } }));
    try t_eq(@as(?bool, false), pttFromEvent(b, .{ .key = .{ .code = 44, .down = false } }));
    try t_eq(@as(?bool, null), pttFromEvent(b, .{ .key = .{ .code = 45, .down = true } }));
    try t_eq(@as(?bool, null), pttFromEvent(b, .{ .mouse = .{ .button = 4, .down = true } }));
    try t_eq(@as(?bool, false), pttFromEvent(b, .focus_lost));
    const m: Binding = .{ .mouse = 4 };
    try t_eq(@as(?bool, true), pttFromEvent(m, .{ .mouse = .{ .button = 4, .down = true } }));
    try t_eq(@as(?bool, null), pttFromEvent(m, .{ .mouse = .{ .button = 5, .down = true } }));
    try t_eq(@as(?bool, null), pttFromEvent(.none, .{ .key = .{ .code = 44, .down = true } }));
}

test "atalho no Windows: código virtual fixo, do layout ou nenhum" {
    try t_eq(WinKey{ .vk = 0x20 }, winKey(.{ .key = 44 })); // espaço
    try t_eq(WinKey{ .vk = 0x70 }, winKey(.{ .key = 58 })); // F1
    try t_eq(WinKey{ .vk = 0x7B }, winKey(.{ .key = 69 })); // F12
    try t_eq(WinKey{ .vk = 0x7C }, winKey(.{ .key = 104 })); // F13
    try t_eq(WinKey{ .vk = 0x87 }, winKey(.{ .key = 115 })); // F24
    try t_eq(WinKey.none, winKey(.{ .key = 89 })); // 1 do numérico: só em foco
    try t_eq(WinKey.none, winKey(.{ .key = 88 })); // Enter do numérico: só em foco
    try t_eq(WinKey{ .vk = 0x0D }, winKey(.{ .key = 40 })); // Enter
    try t_eq(WinKey{ .vk = 0x6B }, winKey(.{ .key = 87 })); // + do numérico
    try t_eq(WinKey{ .vk = 0xA2 }, winKey(.{ .key = 224 })); // Ctrl esquerdo
    try t_eq(WinKey{ .vk = 0x5C }, winKey(.{ .key = 231 })); // Windows direito
    try t_eq(WinKey{ .vk = 0x05 }, winKey(.{ .mouse = 4 })); // botão lateral
    try t_eq(WinKey{ .vk = 0x06 }, winKey(.{ .mouse = 5 }));
    try t_eq(WinKey{ .scan = 0x1E }, winKey(.{ .key = 4 })); // A
    try t_eq(WinKey{ .scan = 0x10 }, winKey(.{ .key = 20 })); // Q
    try t_eq(WinKey{ .scan = 0x2C }, winKey(.{ .key = 29 })); // Z
    try t_eq(WinKey{ .scan = 0x02 }, winKey(.{ .key = 30 })); // 1
    try t_eq(WinKey{ .scan = 0x0B }, winKey(.{ .key = 39 })); // 0
    try t_eq(WinKey{ .scan = 0x27 }, winKey(.{ .key = 51 })); // Ç do ABNT2
    try t_eq(WinKey{ .scan = 0x35 }, winKey(.{ .key = 56 })); // /
    try t_eq(WinKey{ .scan = 0x56 }, winKey(.{ .key = 100 })); // a do ISO
    try t_eq(WinKey{ .scan = 0x73 }, winKey(.{ .key = 135 })); // "/?" do ABNT2, não o Q
    try t_eq(WinKey{ .scan = 0x7D }, winKey(.{ .key = 137 })); // ¥ do JIS
    try t_eq(WinKey.none, winKey(.{ .key = 129 })); // volume: não dá para ler
    try t_eq(WinKey.none, winKey(.{ .mouse = 9 }));
    try t_eq(WinKey.none, winKey(.none));
}

test "dispositivo salvo: acha pelo nome, volta ao padrão se sumiu" {
    const names = [_][]const u8{ "USB Mic", "Headset \"Pro\"", "Webcam" };
    try t_eq(@as(?usize, null), pickDevice("", &names));
    try t_eq(@as(?usize, 0), pickDevice("USB Mic", &names));
    try t_eq(@as(?usize, 2), pickDevice("Webcam", &names));
    // Sumiu: padrão do sistema.
    try t_eq(@as(?usize, null), pickDevice("Placa antiga", &names));
    // Nome com aspas: salvo sem elas, continua batendo.
    var buf: [max_name]u8 = undefined;
    try t_eq(@as(?usize, 1), pickDevice(cleanName(&buf, "Headset \"Pro\""), &names));
    try std.testing.expectEqualStrings("Headset Pro", cleanName(&buf, "Head\\set \"Pro\"\n"));
    // Nome enorme: corta igual nos dois lados.
    const long: [400]u8 = @splat('x');
    const saved = cleanName(&buf, &long);
    try t_eq(@as(usize, max_name), saved.len);
    try t_expect(sameName(saved, &long));
}

test "qualidade pelo ping" {
    try t_eq(Quality.unknown, qualityOf(0));
    try t_eq(Quality.good, qualityOf(40));
    try t_eq(Quality.fair, qualityOf(180));
    try t_eq(Quality.bad, qualityOf(600));
}

test "quem cala o microfone: o botão do app vale na hora, sem esperar o gateway" {
    // Nada: transmite e ouve.
    try std.testing.expect(!(Bloqueio{}).mic());
    try std.testing.expect(!(Bloqueio{}).saida());
    // Mudo apertado com o gateway reconectando: a conexão ainda não soube, o app já.
    try std.testing.expect((Bloqueio{ .app_mudo = true }).mic());
    try std.testing.expect(!(Bloqueio{ .app_mudo = true }).saida());
    try std.testing.expect((Bloqueio{ .app_surdo = true }).mic());
    try std.testing.expect((Bloqueio{ .app_surdo = true }).saida());
    // Desmutado no app com o gateway ainda fora: fica calado até o op 4 sair (a conexão
    // continua muda), nunca transmite antes de os outros verem.
    try std.testing.expect((Bloqueio{ .conexao_mudo = true }).mic());
    try std.testing.expect((Bloqueio{ .conexao_surdo = true }).saida());
    // O servidor manda de qualquer jeito.
    try std.testing.expect((Bloqueio{ .servidor_mudo = true }).mic());
    try std.testing.expect((Bloqueio{ .servidor_surdo = true }).saida());
    // A conexão de uma transmissão não segue os botões da call.
    try std.testing.expect(!(Bloqueio{ .app_mudo = true, .call = false }).mic());
    try std.testing.expect(!(Bloqueio{ .app_surdo = true, .call = false }).saida());
}

test "buraco grande pede o decodificador do zero, e um pequeno não" {
    const f: u32 = frame_samples;
    var j: Jitter = .{};
    _ = j.plan(1, f, true, 0);
    const small = j.plan(3, 3 * f, false, 60);
    try t_expect(!small.fresh and small.lost == 1);
    const big = j.plan(10, 10 * f, false, 60);
    try t_expect(big.fresh and big.lost == 0);
}
