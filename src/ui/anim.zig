//! Animações por id: cada valor se aproxima do alvo com easing exponencial (`to`) ou na
//! mola do tema (`glide`), e o que tem hora para começar e acabar anda na curva do tema
//! (`since`). `active` indica se algo ainda está se movendo, para o loop continuar
//! desenhando; quando tudo para, o app volta a dormir esperando eventos.
const std = @import("std");
/// A busca das Configurações lendo as páginas fora da tela (ui/coleta.zig): o que ela
/// pergunta sai do valor de agora, sem andar nem guardar nada.
const coleta = @import("coleta.zig");

var values: std.AutoHashMapUnmanaged(u32, f32) = .empty;

pub var dt: f32 = 1.0 / 60.0;
pub var active: bool = false;
/// "Reduzir movimento" (ou o tema com `motion-style=none`): tudo chega no alvo na hora.
pub var instant: bool = false;

/// Como o tema quer o movimento (`metrics motion-style=`, theme/theme.zig): `ease`
/// assenta sem passar do ponto; `spring` passa um tico (uns 3%) e volta, no que muda de
/// lugar ou de tamanho; `none` desliga tudo, como o "Reduzir movimento".
pub const Style = enum { ease, spring, none };
pub var style: Style = .spring;
/// `metrics motion-speed=` do tema vezes a velocidade das Configurações → Animações.
pub var speed_mul: f32 = 1;

/// O tema sozinho, com o "Reduzir movimento" (os testes; o app passa por `resolve`).
pub fn configure(reduce_motion: bool, st: Style, speed: f32) void {
    apply(resolve(.{ .on = !reduce_motion }, st, speed));
}

/// A velocidade do tema (0,5 a 2) vezes a da pessoa (0,5 a 2).
pub const min_speed: f32 = 0.25;
pub const max_speed: f32 = 4;

// --- Configurações → Animações --------------------------------------------------
// O interruptor geral é o "Reduzir movimento" da Acessibilidade, ao contrário (um campo
// só nos dois lugares). "Seguir o sistema" junta o que o GNOME, o KDE ou o Windows dizem;
// a velocidade multiplica a do tema e o estilo, fora de "Seguir o tema", passa por cima
// do `motion-style` dele. Cada grupo desliga um pedaço; tudo desligado é instantâneo.

/// Os grupos de animação, na ordem da página.
pub const Group = enum(u3) {
    /// Mensagem que chega, enviando → enviada, reações, imagens, esqueleto, "digitando",
    /// a linha apagada que fecha.
    conversa,
    /// Troca de canal, abas, painéis que abrem e fecham, Configurações, o realce do menu
    /// delas, a barra de novas mensagens e o "ir para o fim".
    navegacao,
    /// Abrir e fechar popups e menus.
    popups,
    /// Anel de quem fala, a grade da call, quem entra e sai, o painel da call, reações na call.
    voz,
    /// Botões, interruptores, caixinhas, a linha da mensagem, dicas, o ícone do servidor,
    /// o emoji sob o mouse.
    hover,
    /// Efeitos de perfil, plaquinhas e decorações animadas, faíscas da super reação.
    enfeites,
    /// Os fundos animados do tema.
    fundo,
};
pub const group_count = @typeInfo(Group).@"enum".field_names.len;

/// Os grupos desligados agora (Configurações → Animações).
var group_off: [group_count]bool = @splat(false);

/// O estilo que a pessoa escolheu: seguir o tema, suave (ease), mola ou nenhum.
pub const Choice = enum(u8) { tema, suave, mola, nenhum };

/// O que a pessoa escolheu nas Configurações (settings_state.zig) e o que o sistema diz.
pub const Prefs = struct {
    /// O interruptor "Animações" (o contrário do "Reduzir movimento").
    on: bool = true,
    /// "Seguir o sistema" ligado, e o sistema pedindo menos movimento.
    follow_system: bool = false,
    system_reduced: bool = false,
    /// 0,5 a 2, vezes a do tema.
    speed: f32 = 1,
    choice: Choice = .tema,
    groups: [group_count]bool = @splat(true),
};

/// O movimento que vale: o estilo, a velocidade, se tudo é instantâneo e os grupos desligados.
pub const Resolved = struct { instant: bool, style: Style, speed: f32, group_off: [group_count]bool };

/// Junta as Configurações, o sistema e o tema. Sem efeito colateral: o app passa o
/// resultado para `apply` a cada quadro.
pub fn resolve(p: Prefs, theme_style: Style, theme_speed: f32) Resolved {
    const st: Style = switch (p.choice) {
        .tema => theme_style,
        .suave => .ease,
        .mola => .spring,
        .nenhum => .none,
    };
    const user_speed = if (std.math.isFinite(p.speed)) std.math.clamp(p.speed, 0.5, 2) else 1;
    const th_speed = if (std.math.isFinite(theme_speed)) std.math.clamp(theme_speed, 0.5, 2) else 1;
    var off: [group_count]bool = undefined;
    for (&off, p.groups) |*o, g_on| o.* = !g_on;
    return .{
        .instant = !p.on or (p.follow_system and p.system_reduced) or st == .none,
        .style = st,
        .speed = std.math.clamp(th_speed * user_speed, min_speed, max_speed),
        .group_off = off,
    };
}

/// O que `resolve` decidiu passa a valer.
pub fn apply(r: Resolved) void {
    style = r.style;
    speed_mul = r.speed;
    instant = r.instant;
    group_off = r.group_off;
}

/// As animações do grupo `grp` estão valendo? (Desligado: chega no alvo na hora.)
pub fn on(grp: Group) bool {
    return !instant and !group_off[@intFromEnum(grp)];
}

/// O mesmo movimento de sempre (`to`, `glide`, `since`…), só que do grupo `grp`: com o
/// grupo desligado nas Configurações, tudo chega no alvo na hora. Uma linha em quem chama:
/// `anim.g(.hover).to(key, alvo, 18)`.
pub fn g(grp: Group) G {
    return .{ .off = group_off[@intFromEnum(grp)] };
}

const anim_mod = @This();

pub const G = struct {
    off: bool,

    fn enter(x: G) bool {
        const was = instant;
        if (x.off) instant = true;
        return was;
    }

    pub fn to(x: G, key: u32, target: f32, speed: f32) f32 {
        const was = x.enter();
        defer instant = was;
        return anim_mod.to(key, target, speed);
    }
    pub fn from(x: G, key: u32, start: f32, target: f32, speed: f32) f32 {
        const was = x.enter();
        defer instant = was;
        return anim_mod.from(key, start, target, speed);
    }
    pub fn glide(x: G, key: u32, target: f32, speed: f32) f32 {
        const was = x.enter();
        defer instant = was;
        return anim_mod.glide(key, target, speed);
    }
    pub fn since(x: G, t0_ms: i64, ms: f32) f32 {
        const was = x.enter();
        defer instant = was;
        return anim_mod.since(t0_ms, ms);
    }
    pub fn sinceLinear(x: G, t0_ms: i64, ms: f32) f32 {
        const was = x.enter();
        defer instant = was;
        return anim_mod.sinceLinear(t0_ms, ms);
    }
    pub fn changed(x: G, key: u32, value: i64, ms: f32) Change {
        const was = x.enter();
        defer instant = was;
        return anim_mod.changed(key, value, ms);
    }
    /// Este grupo está valendo agora?
    pub fn live(x: G) bool {
        return !x.off and !instant;
    }
};
/// Relógio do quadro (ms), atualizado pelo app.
pub var now_ms: i64 = 0;
/// Próximo redesenho pedido por algo que anda devagar (pontinhos de
/// "digitando", esqueletos de carregamento): o app dorme até lá em vez de
/// desenhar a 60 quadros por segundo. Zerado a cada quadro.
pub var next_wake_ms: i64 = std.math.maxInt(i64);

/// Redesenho marcado num ponto do relógio (o tempo das calls na lista de canais,
/// ui/voice_timer.zig, que muda na virada do segundo ou do minuto): o app dorme
/// direto até lá, sem acordar a cada segundo como em `next_wake_ms`. Um pulo do
/// relógio maior que isso muda o minuto, e o tique do minuto acorda o app de
/// qualquer jeito. Zerado a cada quadro.
pub var clock_wake_ms: i64 = std.math.maxInt(i64);

pub fn atClock(t: i64) void {
    clock_wake_ms = @min(clock_wake_ms, t);
}

/// A espera do SDL conta no relógio dele, e o prazo é do relógio de parede: acordando
/// 1 ms antes da virada, o laço daria mais uma volta só para esperar esse 1 ms. Uns
/// milissegundos depois da virada não aparecem num texto que muda de segundo em segundo.
pub const clock_slack_ms: i64 = 3;

/// Quanto dormir com os dois prazos: `wait_ms` até o próximo de `next_wake_ms` e
/// dos outros (com o teto de `sleepFor`) e `clock_wait_ms` até o de `clock_wake_ms`,
/// de uma vez (com a folga de `clock_slack_ms`). null = sem prazo (espera um evento).
pub fn napFor(wait_ms: ?i64, clock_wait_ms: ?i64) ?i64 {
    const a: ?i64 = if (wait_ms) |w| sleepFor(w) else null;
    const b: ?i64 = if (clock_wait_ms) |w| @min(w + clock_slack_ms, std.math.maxInt(i32)) else null;
    if (a == null) return b;
    if (b == null) return a;
    return @min(a.?, b.?);
}

/// Redesenha a cada `period_ms` enquanto quem chama continuar na tela.
pub fn every(period_ms: i64) void {
    at(now_ms - @mod(now_ms, period_ms) + period_ms);
}

/// Redesenha em `t` (ms).
pub fn at(t: i64) void {
    next_wake_ms = @min(next_wake_ms, t);
}

/// Quanto o app dorme esperando um redesenho pedido para daqui a `wait_ms`. Perto, no
/// máximo 1 s por vez: o relógio do sistema pode pular, e o prazo não atrasa mais que
/// isso. Longe (status personalizado que expira em horas, castigo de dias), até 1 min
/// antes dele, de uma vez: um pulo do relógio maior que isso muda o minuto, e o tique do
/// minuto acorda o app de qualquer jeito.
pub fn sleepFor(wait_ms: i64) i64 {
    if (wait_ms <= 60_000) return @min(wait_ms, 1000);
    return @min(wait_ms - 60_000, std.math.maxInt(i32));
}

pub fn id(comptime tag: []const u8, n: u64) u32 {
    return @truncate(std.hash.Wyhash.hash(n, tag));
}

/// Esquece as animações quando o mapa cresce demais (uma chave por membro,
/// mensagem, canal… acumula numa sessão longa). Só com tudo parado: quem
/// voltar começa já no alvo, sem pulo visível.
pub fn trim() void {
    if (active) return;
    if (values.count() > 4096) values.clearRetainingCapacity();
    if (springs.count() > 1024) springs.clearRetainingCapacity();
    if (marks.count() > 4096) marks.clearRetainingCapacity();
}

/// Aproxima o valor `key` de `target`. `speed` maior = mais rápido.
pub fn to(key: u32, target: f32, speed: f32) f32 {
    if (coleta.ativa) return values.get(key) orelse target;
    trim();
    const gop = values.getOrPut(std.heap.c_allocator, key) catch return target;
    if (!gop.found_existing) {
        gop.value_ptr.* = target;
        return target;
    }
    gop.value_ptr.* = step(gop.value_ptr.*, target, speed);
    return gop.value_ptr.*;
}

/// Mesmo easing de `to`, para valores guardados fora do mapa.
pub fn step(value: f32, target: f32, speed: f32) f32 {
    // Já no alvo (quase sempre: cada hover da tela passa aqui a cada quadro): sem
    // o `@exp`, que é a parte cara. O resultado é o mesmo do caminho de baixo.
    if (instant or value == target) return target;
    const k = 1.0 - @exp(-speed * speed_mul * dt);
    const v = value + (target - value) * k;
    // `v == value`: o passo ficou menor que a precisão do f32 (rolagem alta com
    // muitos quadros por segundo). Sem isso, nunca chega e o app não dorme mais.
    if (@abs(target - v) < 0.01 or v == value) return target;
    active = true;
    return v;
}

/// Como `to`, mas na primeira vez o valor parte de `start` (não do alvo): o realce do que
/// o mouse acabou de achar cresce já no primeiro quadro. Parado em `start` nem fica no
/// mapa: uma grade inteira de emoji sem o mouse em cima não guarda nada.
pub fn from(key: u32, start: f32, target: f32, speed: f32) f32 {
    if (coleta.ativa) return values.get(key) orelse start;
    if (target == start and !values.contains(key)) return target;
    trim();
    const gop = values.getOrPut(std.heap.c_allocator, key) catch return target;
    if (!gop.found_existing) gop.value_ptr.* = start;
    const v = step(gop.value_ptr.*, target, speed);
    if (v == start and target == start) {
        _ = values.remove(key);
    } else gop.value_ptr.* = v;
    return v;
}

// --- Molas e curvas -----------------------------------------------------------
// O que muda de lugar ou de tamanho (o indicador da aba, a pílula do servidor, o pulinho
// da reação) anda na mola do tema; o que só aparece e some (esmaecer) anda reto. Tudo
// pede quadro só enquanto anda e para sozinho: nada aqui fica ligado com o app parado.

/// Uma mola: a posição e a velocidade (por segundo).
pub const Spring = struct { x: f32, v: f32 = 0 };

var springs: std.AutoHashMapUnmanaged(u32, Spring) = .empty;

/// Amortecimento das molas: 0,75 passa uns 3% do alvo e assenta logo, sem quicar.
pub const damping: f32 = 0.75;
/// Frequência da mola para um `speed` do `to`: assenta mais ou menos no mesmo tempo.
const spring_per_speed: f32 = 1.35;
/// Frequência da `springCurve`: com ela, a curva assenta em t = 1.
const curve_omega: f32 = 8;

/// Um passo exato da mola até `target` (a solução fechada do oscilador amortecido, sem
/// integrar): estável com qualquer `h`, também no quadro longo depois de o app dormir.
/// `omega` é a frequência natural (rad/s). Devolve se ela ainda anda.
pub fn springStep(s: *Spring, target: f32, omega: f32, h: f32) bool {
    const x0 = s.x - target;
    const v0 = s.v;
    const a = damping * omega;
    const b = omega * @sqrt(1 - damping * damping);
    const e = @exp(-a * h);
    const cb = @cos(b * h);
    const sb = @sin(b * h);
    const x = e * (x0 * cb + (v0 + a * x0) / b * sb);
    const v = e * (v0 * cb - (a * v0 + omega * omega * x0) / b * sb);
    // Perto e devagar: no alvo. (`x == x0`: o passo sumiu na precisão do f32.)
    if ((@abs(x) < 0.01 and @abs(v) < 0.5) or (x == x0 and v == v0)) {
        s.* = .{ .x = target };
        return false;
    }
    s.* = .{ .x = target + x, .v = v };
    return true;
}

/// Como `to`, na mola do tema (`spring`); com `ease` é o próprio `to`. `speed` é a mesma
/// régua do `to` (maior = mais rápido).
pub fn glide(key: u32, target: f32, speed: f32) f32 {
    if (style != .spring or instant) return to(key, target, speed);
    if (coleta.ativa) return if (springs.get(key)) |sp| sp.x else target;
    trim();
    const gop = springs.getOrPut(std.heap.c_allocator, key) catch return target;
    if (!gop.found_existing) {
        gop.value_ptr.* = .{ .x = target };
        return target;
    }
    const s = gop.value_ptr;
    if (s.x == target and s.v == 0) return target;
    if (springStep(s, target, speed * spring_per_speed * speed_mul, dt)) active = true;
    return s.x;
}

/// Curva de saída (rápido no começo, assenta no fim).
pub fn easeOut(t: f32) f32 {
    const u = 1 - std.math.clamp(t, 0, 1);
    return 1 - u * u * u;
}

/// Começa devagar e acelera: o que vai embora.
pub fn easeIn(t: f32) f32 {
    const u = std.math.clamp(t, 0, 1);
    return u * u;
}

/// A resposta da mola (`damping`) a um degrau, no tempo esticado para assentar em t = 1:
/// sobe tão rápido quanto `easeOut`, passa uns 3% perto de t = 0,6 e volta. Em t = 1 está
/// a menos de 0,5% do fim, e dali em diante é 1.
pub fn springCurve(t: f32) f32 {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    const a = damping * curve_omega;
    const b = curve_omega * @sqrt(1 - damping * damping);
    return 1 - @exp(-a * t) * (@cos(b * t) + a / b * @sin(b * t));
}

/// A curva do tema para t em 0..1.
pub fn curve(t: f32) f32 {
    return if (style == .spring) springCurve(t) else easeOut(t);
}

/// Uma duração (ms) com a velocidade do tema.
pub fn duration(ms: f32) f32 {
    return ms / speed_mul;
}

/// Fração (0..1, linear) de `total_ms` depois de `elapsed_ms`. O relógio que voltou conta
/// como terminado: nada fica pedindo quadro para sempre.
pub fn fraction(elapsed_ms: i64, total_ms: f32) f32 {
    if (elapsed_ms < 0 or total_ms <= 0) return 1;
    return @min(1, @as(f32, @floatFromInt(elapsed_ms)) / total_ms);
}

/// Progresso, na curva do tema, do que começou em `t0_ms` e dura `ms` (antes da velocidade
/// do tema). Pede quadro só enquanto anda; com "reduzir movimento", 1 na hora.
pub fn since(t0_ms: i64, ms: f32) f32 {
    const t = sinceLinear(t0_ms, ms);
    return if (t >= 1) 1 else curve(t);
}

/// O mesmo, reto (para esmaecer).
pub fn sinceLinear(t0_ms: i64, ms: f32) f32 {
    if (instant) return 1;
    const t = fraction(now_ms - t0_ms, duration(ms));
    if (t < 1) active = true;
    return t;
}

/// Um pulinho de escala ao longo de t (0..1): 1, sobe até 1 + `amount` logo no começo e
/// volta a 1 no fim.
pub fn pop(t: f32, amount: f32) f32 {
    if (t <= 0 or t >= 1) return 1;
    const u = 1 - (1 - t) * (1 - t);
    return 1 + amount * @sin(std.math.pi * u);
}

/// Uma partícula de um estouro (a super reação que chega ao vivo, ui/super_reacao.zig) no
/// momento `t` (0..1): o deslocamento a partir do centro, em unidades do raio do estouro
/// (com um tico de queda no fim), o tamanho (1 = o normal) e a opacidade. As `n` partículas
/// saem espalhadas em volta, cada uma num ângulo e num alcance sorteados por `seed`: o
/// mesmo `seed` dá sempre o mesmo desenho, e nada fica guardado entre os quadros.
pub const Particle = struct { dx: f32, dy: f32, size: f32, alpha: f32 };

pub fn particle(seed: u64, i: u32, n: u32, t_in: f32) Particle {
    const t = std.math.clamp(t_in, 0, 1);
    var prng = std.Random.DefaultPrng.init(seed ^ (@as(u64, i) *% 0x9E3779B97F4A7C15));
    const r = prng.random();
    const slot = (@as(f32, @floatFromInt(i % @max(n, 1))) + 0.5) / @as(f32, @floatFromInt(@max(n, 1)));
    const ang = std.math.tau * slot + (r.float(f32) - 0.5) * 0.7;
    const reach = 0.65 + r.float(f32) * 0.55;
    const k = easeOut(t) * reach;
    return .{
        .dx = @cos(ang) * k,
        .dy = @sin(ang) * k + 0.3 * t * t,
        .size = (1 - t) * (0.55 + r.float(f32) * 0.7),
        .alpha = 1 - t * t,
    };
}

test "estouro: parte do centro, se espalha e some; o mesmo seed repete o desenho" {
    const n: u32 = 10;
    var right: u32 = 0;
    var left: u32 = 0;
    for (0..n) |k| {
        const i: u32 = @intCast(k);
        const p0 = particle(42, i, n, 0);
        try std.testing.expectEqual(@as(f32, 0), p0.dx);
        try std.testing.expectEqual(@as(f32, 0), p0.dy);
        try std.testing.expectEqual(@as(f32, 1), p0.alpha);
        const mid = particle(42, i, n, 0.5);
        try std.testing.expect(mid.alpha > 0 and mid.alpha < 1);
        const end = particle(42, i, n, 1);
        try std.testing.expectEqual(@as(f32, 0), end.alpha);
        try std.testing.expectEqual(@as(f32, 0), end.size);
        // No fim, longe do centro (sem passar muito do raio).
        const dist = @sqrt(end.dx * end.dx + (end.dy - 0.3) * (end.dy - 0.3));
        try std.testing.expect(dist >= 0.6 and dist <= 1.25);
        if (end.dx > 0.2) right += 1;
        if (end.dx < -0.2) left += 1;
        // Determinístico: o desenho não depende de nada guardado.
        try std.testing.expectEqual(mid, particle(42, i, n, 0.5));
        // Fora de 0..1, preso nas pontas.
        try std.testing.expectEqual(end, particle(42, i, n, 3));
    }
    // Espalhadas em volta, não todas para um lado.
    try std.testing.expect(right >= 2 and left >= 2);
    // Outro seed, outro desenho.
    try std.testing.expect(particle(1, 0, n, 0.5).dx != particle(2, 0, n, 0.5).dx);
}

/// Uma mudança de um valor (a contagem de uma reação, o número de menções de um servidor).
pub const Change = struct {
    /// O valor de antes da última mudança.
    prev: i64,
    /// 0 = acabou de mudar … 1 = parado (reto: quem chama põe a curva).
    t: f32,
};

const Mark = struct { value: i64, prev: i64, t0: ?i64 = null };
var marks: std.AutoHashMapUnmanaged(u32, Mark) = .empty;

/// O valor `key` mudou há menos de `ms`? A primeira vez que ele aparece não conta: o que
/// já estava lá quando a mensagem ou o servidor apareceu na tela não anima.
pub fn changed(key: u32, value: i64, ms: f32) Change {
    if (coleta.ativa) return .{ .prev = value, .t = 1 };
    const gop = marks.getOrPut(std.heap.c_allocator, key) catch return .{ .prev = value, .t = 1 };
    if (!gop.found_existing) {
        gop.value_ptr.* = .{ .value = value, .prev = value };
        return .{ .prev = value, .t = 1 };
    }
    const m = gop.value_ptr;
    if (m.value != value) {
        // (O valor velho antes: `m.* = .{ … .prev = m.value }` leria o novo já escrito.)
        const old = m.value;
        m.* = .{ .value = value, .prev = old, .t0 = now_ms };
    }
    const t0 = m.t0 orelse return .{ .prev = m.prev, .t = 1 };
    return .{ .prev = m.prev, .t = sinceLinear(t0, ms) };
}

/// Uma mensagem entra animada só se chegou ao vivo com a conversa já na tela: `arrived_ms`
/// é quando o Store a recebeu do gateway ou da caixa de texto (0 = veio do histórico, de um
/// pulo, de uma página nova ou do cache) e `shown_ms`, desde quando o painel mostra este
/// canal. Devolve a fração reta da entrada (0..1) enquanto ela dura, ou null.
pub fn entering(arrived_ms: i64, shown_ms: i64, now: i64, total_ms: f32) ?f32 {
    if (arrived_ms <= 0 or arrived_ms < shown_ms) return null;
    // Chegou um tico depois do relógio deste quadro (o evento foi tratado depois de o quadro
    // ler a hora): começa do zero agora, senão apareceria inteira e piscaria no próximo.
    if (now < arrived_ms) return if (arrived_ms - now <= late_ms) 0 else null;
    const t = fraction(now - arrived_ms, total_ms);
    return if (t >= 1) null else t;
}

/// Quanto algo pode chegar "no futuro" do relógio do quadro e ainda contar como agora.
/// Mais que isso é o relógio que voltou: acabou, nada fica pedindo quadro.
pub const late_ms: i64 = 250;

/// O que fecha (um popup) continua na tela por `total_ms`, desfazendo a abertura: devolve
/// quanto ainda resta (1 = acabou de fechar … perto de 0 = sumindo) ou null quando acabou.
/// O relógio que voltou também acaba: nada fica preso pedindo quadro.
pub fn closing(t0_ms: i64, now: i64, total_ms: f32) ?f32 {
    const el = now - t0_ms;
    if (el < 0 or total_ms <= 0) return null;
    const t = @as(f32, @floatFromInt(el)) / total_ms;
    if (t >= 1) return null;
    return 1 - t;
}

// --- Lugares que mudam (FLIP), o aperto e a imagem que sai da miniatura ----------

const Rect = @import("../theme/layout.zig").Rect;

/// O retângulo a `k` do caminho de `a` até `b` (k fora de 0..1 passa um tico: a mola).
pub fn lerpRect(a: Rect, b: Rect, k: f32) Rect {
    return .{ .x = a.x + (b.x - a.x) * k, .y = a.y + (b.y - a.y) * k, .w = a.w + (b.w - a.w) * k, .h = a.h + (b.h - a.h) * k };
}

fn sameRect(a: Rect, b: Rect) bool {
    return @abs(a.x - b.x) < 0.5 and @abs(a.y - b.y) < 0.5 and @abs(a.w - b.w) < 0.5 and @abs(a.h - b.h) < 0.5;
}

const Flip = struct { from: Rect, to: Rect, t0: i64 };
var flips: std.AutoHashMapUnmanaged(u32, Flip) = .empty;

/// FLIP: o quadro da call (ou qualquer coisa que muda de lugar quando a lista muda) anda
/// do lugar de antes até o novo em vez de pular. A primeira vez que `key` aparece, já está
/// no lugar; mudou de lugar no meio do caminho, parte de onde está agora. `live` falso (o
/// grupo desligado): vai direto, e a próxima mudança também começa do lugar certo.
pub fn flip(key: u32, target: Rect, ms: f32, live: bool) Rect {
    if (flips.count() > 512 and !active) flips.clearRetainingCapacity();
    const gop = flips.getOrPut(std.heap.c_allocator, key) catch return target;
    if (!gop.found_existing or !live or instant) {
        gop.value_ptr.* = .{ .from = target, .to = target, .t0 = 0 };
        return target;
    }
    const f = gop.value_ptr;
    if (!sameRect(f.to, target)) {
        const here = flipAt(f.*, now_ms, ms);
        f.* = .{ .from = here, .to = target, .t0 = now_ms };
    }
    if (f.t0 == 0) return f.to;
    const t = sinceLinear(f.t0, ms);
    if (t >= 1) {
        f.t0 = 0;
        return f.to;
    }
    return lerpRect(f.from, f.to, curve(t));
}

/// Onde a animação `f` está em `now` (sem pedir quadro).
fn flipAt(f: Flip, now: i64, ms: f32) Rect {
    if (f.t0 == 0) return f.to;
    const t = fraction(now - f.t0, duration(ms));
    return if (t >= 1) f.to else lerpRect(f.from, f.to, curve(t));
}

/// Quanto o botão encolhe apertado (k = 1): uns 4%, o "aperto" do clique.
pub const press_squish: f32 = 0.04;

/// A escala do botão com o aperto em `k` (0 solto … 1 apertado).
pub fn pressScale(k: f32) f32 {
    return 1 - press_squish * std.math.clamp(k, 0, 1);
}

/// A imagem aberta sai da miniatura dela: o lugar de partida, se a miniatura ainda está
/// pelo menos metade dentro de `win` (senão, null: a imagem só esmaece).
pub fn heroFrom(thumb: ?Rect, win: Rect) ?Rect {
    const t = thumb orelse return null;
    if (t.w < 1 or t.h < 1) return null;
    const ix = @max(0, @min(t.right(), win.right()) - @max(t.x, win.x));
    const iy = @max(0, @min(t.bottom(), win.bottom()) - @max(t.y, win.y));
    if (ix * iy < t.w * t.h * 0.5) return null;
    return t;
}

/// O retângulo da imagem no caminho da miniatura `thumb` até o lugar dela aberta `open`
/// (k = 0 na miniatura, 1 aberta). Sem a miniatura, fica no lugar e quem chama esmaece.
pub fn heroRect(thumb: ?Rect, open: Rect, k: f32) Rect {
    const a = thumb orelse return open;
    return lerpRect(a, open, k);
}

/// A largura de cada painel da tela dividida enquanto um entra ou sai: cada um quer
/// `want[i]` e está a `k[i]` do caminho (0 = fora, 1 = inteiro); o que falta é dividido
/// entre os outros na proporção deles, e a soma é sempre `total`. Em pixels inteiros.
pub fn shareWidths(total: f32, want: []const f32, k: []const f32, out: []f32) void {
    var sum: f32 = 0;
    for (want, k) |w, kk| sum += w * std.math.clamp(kk, 0, 1);
    if (sum <= 0) {
        for (out) |*o| o.* = 0;
        if (out.len > 0) out[0] = total;
        return;
    }
    var used: f32 = 0;
    var big: usize = 0;
    for (out, want, k, 0..) |*o, w, kk, i| {
        o.* = @round(total * w * std.math.clamp(kk, 0, 1) / sum);
        used += o.*;
        if (o.* > out[big]) big = i;
    }
    // O arredondamento fica com o maior (nunca com o que está saindo, quase zero).
    out[big] += total - used;
}

test "prazo longe não acorda o app a cada segundo" {
    try std.testing.expectEqual(@as(i64, 250), sleepFor(250));
    try std.testing.expectEqual(@as(i64, 1000), sleepFor(30_000));
    try std.testing.expectEqual(@as(i64, 1000), sleepFor(60_000));
    // Status que expira em 3 h: uma espera só até faltar 1 min, depois de segundo em segundo.
    const three_h: i64 = 3 * 3_600_000;
    try std.testing.expectEqual(three_h - 60_000, sleepFor(three_h));
    var left = three_h;
    var wakes: usize = 0;
    while (left > 0) : (wakes += 1) left -= sleepFor(left);
    try std.testing.expect(wakes <= 62);
    // Castigo de semanas: cabe no inteiro que o SDL recebe.
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i32)), sleepFor(40 * 86_400_000));
}

test "prazo do relógio: dorme de uma vez até ele, sem o teto de 1 s" {
    const k = clock_slack_ms;
    // Só o cronômetro de minutos: um sono só até o minuto cheio (e a folga).
    try std.testing.expectEqual(@as(?i64, 59_000 + k), napFor(null, 59_000));
    // De hora em hora: também de uma vez.
    try std.testing.expectEqual(@as(?i64, 3_540_000 + k), napFor(null, 3_540_000));
    // Com um prazo comum perto, o teto dele vale.
    try std.testing.expectEqual(@as(?i64, 1000), napFor(30_000, 59_000));
    try std.testing.expectEqual(@as(?i64, 250), napFor(250, 59_000));
    // O do relógio antes do teto do outro.
    try std.testing.expectEqual(@as(?i64, 400 + k), napFor(30_000, 400));
    // Prazo comum longe (status que vence em 3 h) e o do relógio daqui a 1 min.
    try std.testing.expectEqual(@as(?i64, 60_000 + k), napFor(3 * 3_600_000, 60_000));
    // Nenhum dos dois: espera evento. Muito longe: cabe no inteiro do SDL.
    try std.testing.expectEqual(@as(?i64, null), napFor(null, null));
    try std.testing.expectEqual(@as(?i64, 1000), napFor(1000, null));
    try std.testing.expectEqual(@as(?i64, std.math.maxInt(i32)), napFor(null, 40 * 86_400_000));
}

test "passo menor que a precisão do f32 termina" {
    instant = false;
    dt = 0.001;
    active = false;
    try std.testing.expectEqual(@as(f32, 15847.22), step(15847.197, 15847.22, 18));
    try std.testing.expect(!active);
}

test "já no alvo: devolve o alvo sem marcar animação" {
    instant = false;
    dt = 1.0 / 60.0;
    active = false;
    try std.testing.expectEqual(@as(f32, 42), step(42, 42, 18));
    try std.testing.expect(!active);
    // Fora do alvo continua andando (e pedindo quadro).
    const v = step(0, 42, 18);
    try std.testing.expect(v > 0 and v < 42);
    try std.testing.expect(active);
}

/// Os testes de movimento mexem nos globais: cada um começa do mesmo lugar.
fn resetMotion() void {
    instant = false;
    style = .spring;
    speed_mul = 1;
    dt = 1.0 / 60.0;
    active = false;
    now_ms = 1_000_000;
}

test "movimento: curva da mola sai do 0, passa pouco do fim e assenta em 1" {
    resetMotion();
    try std.testing.expectEqual(@as(f32, 0), springCurve(0));
    try std.testing.expectEqual(@as(f32, 1), springCurve(1));
    try std.testing.expectEqual(@as(f32, 1), springCurve(3));
    // Sobe rápido como a de saída (metade antes de um terço do tempo)…
    try std.testing.expect(springCurve(0.3) > 0.5);
    // …passa do fim pouco (entre 2% e 5%) e está a menos de 0,5% dele logo antes de t = 1.
    var peak: f32 = 0;
    var t: f32 = 0;
    while (t < 1) : (t += 0.005) peak = @max(peak, springCurve(t));
    try std.testing.expect(peak > 1.02 and peak < 1.05);
    try std.testing.expect(@abs(springCurve(0.999) - 1) < 0.005);
    // A de saída nunca passa do fim e cresce sempre.
    var prev: f32 = 0;
    t = 0;
    while (t <= 1) : (t += 0.01) {
        const e = easeOut(t);
        try std.testing.expect(e >= prev and e <= 1);
        prev = e;
    }
    // A curva do tema: `ease` é a de saída.
    style = .ease;
    try std.testing.expectEqual(easeOut(0.4), curve(0.4));
    style = .spring;
    try std.testing.expectEqual(springCurve(0.4), curve(0.4));
}

test "movimento: passo da mola chega, para e não explode com quadro longo" {
    resetMotion();
    var s: Spring = .{ .x = 0 };
    var steps: usize = 0;
    var max_x: f32 = 0;
    while (springStep(&s, 100, 18 * spring_per_speed, 1.0 / 60.0)) : (steps += 1) {
        max_x = @max(max_x, s.x);
        try std.testing.expect(steps < 120);
    }
    try std.testing.expectEqual(@as(f32, 100), s.x);
    try std.testing.expectEqual(@as(f32, 0), s.v);
    // Passa pouco do alvo (até ~4%) e assenta (a 0,01 de 100) em menos de 0,7 s.
    try std.testing.expect(max_x > 100 and max_x < 104);
    try std.testing.expect(steps < 42);
    // Frequência alta com o quadro mais longo que o app usa (1/30 s): sem explodir.
    s = .{ .x = 0 };
    steps = 0;
    while (springStep(&s, 1, 2 * 40 * spring_per_speed, 1.0 / 30.0)) : (steps += 1) {
        try std.testing.expect(@abs(s.x) < 2);
        try std.testing.expect(steps < 60);
    }
    try std.testing.expectEqual(@as(f32, 1), s.x);
    // O app dormiu muito (um passo de 5 s): chega de uma vez.
    s = .{ .x = 0, .v = 300 };
    try std.testing.expect(!springStep(&s, 50, 20, 5));
    try std.testing.expectEqual(@as(f32, 50), s.x);
}

test "movimento: glide anda na mola do tema e para sozinho" {
    resetMotion();
    const key = id("teste-glide", 1);
    // Primeira vez: já no alvo, sem pedir quadro.
    try std.testing.expectEqual(@as(f32, 10), glide(key, 10, 20));
    try std.testing.expect(!active);
    var v = glide(key, 50, 20);
    try std.testing.expect(v > 10 and v < 50);
    try std.testing.expect(active);
    var n: usize = 0;
    while (true) : (n += 1) {
        active = false;
        v = glide(key, 50, 20);
        if (!active) break;
        try std.testing.expect(n < 200);
    }
    try std.testing.expectEqual(@as(f32, 50), v);
    // Parado no alvo: nada de quadro.
    active = false;
    _ = glide(key, 50, 20);
    try std.testing.expect(!active);
    // "Reduzir movimento": vai direto.
    instant = true;
    try std.testing.expectEqual(@as(f32, 5), glide(key, 5, 20));
    try std.testing.expect(!active);
}

test "movimento: from parte do começo e não guarda o que está parado" {
    resetMotion();
    const key = id("teste-from", 7);
    try std.testing.expectEqual(@as(f32, 0), from(key, 0, 0, 20));
    try std.testing.expect(!values.contains(key));
    const v = from(key, 0, 1, 20);
    try std.testing.expect(v > 0 and v < 1);
    var n: usize = 0;
    while (from(key, 0, 0, 20) != 0) : (n += 1) try std.testing.expect(n < 200);
    try std.testing.expect(!values.contains(key));
}

test "movimento: estilo none e reduzir movimento desligam; velocidade dentro da faixa" {
    resetMotion();
    configure(false, .none, 1);
    try std.testing.expect(instant);
    configure(true, .spring, 1);
    try std.testing.expect(instant);
    configure(false, .ease, 9);
    try std.testing.expect(!instant);
    try std.testing.expectEqual(@as(f32, 2), speed_mul);
    configure(false, .spring, 0.1);
    try std.testing.expectEqual(@as(f32, 0.5), speed_mul);
    // Velocidade 2: a mesma animação acaba na metade do tempo.
    configure(false, .spring, 2);
    now_ms = 1_000_000 + 60;
    try std.testing.expectEqual(@as(f32, 1), sinceLinear(1_000_000, 120));
    configure(false, .spring, 1);
    try std.testing.expectEqual(@as(f32, 0.5), sinceLinear(1_000_000, 120));
    resetMotion();
}

test "movimento: tempo que passou, relógio que volta e reduzir movimento" {
    resetMotion();
    try std.testing.expectEqual(@as(f32, 0.5), fraction(50, 100));
    try std.testing.expectEqual(@as(f32, 1), fraction(500, 100));
    try std.testing.expectEqual(@as(f32, 1), fraction(-5, 100));
    try std.testing.expectEqual(@as(f32, 1), fraction(5, 0));
    // Andando: pede quadro.
    try std.testing.expect(since(now_ms - 30, 120) < 1);
    try std.testing.expect(active);
    // Acabou: não pede.
    active = false;
    try std.testing.expectEqual(@as(f32, 1), since(now_ms - 500, 120));
    try std.testing.expect(!active);
    // O relógio voltou (começou "no futuro"): acabou, sem ficar pedindo quadro.
    try std.testing.expectEqual(@as(f32, 1), since(now_ms + 3_600_000, 120));
    try std.testing.expect(!active);
    instant = true;
    try std.testing.expectEqual(@as(f32, 1), sinceLinear(now_ms - 10, 120));
    try std.testing.expect(!active);
}

test "movimento: mudança de valor anima só depois da primeira vez" {
    resetMotion();
    const key = id("teste-muda", 3);
    // A primeira vez é o que já estava lá.
    var ch = changed(key, 4, 200);
    try std.testing.expectEqual(@as(f32, 1), ch.t);
    try std.testing.expect(!active);
    // Igual: parado.
    ch = changed(key, 4, 200);
    try std.testing.expectEqual(@as(f32, 1), ch.t);
    // Mudou agora: começa, com o valor de antes.
    ch = changed(key, 5, 200);
    try std.testing.expectEqual(@as(f32, 0), ch.t);
    try std.testing.expectEqual(@as(i64, 4), ch.prev);
    try std.testing.expect(active);
    now_ms += 100;
    ch = changed(key, 5, 200);
    try std.testing.expectEqual(@as(f32, 0.5), ch.t);
    now_ms += 200;
    active = false;
    ch = changed(key, 5, 200);
    try std.testing.expectEqual(@as(f32, 1), ch.t);
    try std.testing.expect(!active);
    // O pulinho: 1 nas pontas, maior no meio.
    try std.testing.expectEqual(@as(f32, 1), pop(0, 0.2));
    try std.testing.expectEqual(@as(f32, 1), pop(1, 0.2));
    try std.testing.expect(pop(0.3, 0.2) > 1.15);
}

test "movimento: só a mensagem que chega ao vivo entra animada" {
    // Veio do histórico, de um pulo ou do cache (sem hora de chegada): nunca.
    try std.testing.expectEqual(@as(?f32, null), entering(0, 1000, 1010, 180));
    // Chegou antes de o canal aparecer no painel (trocou de canal logo depois): não.
    try std.testing.expectEqual(@as(?f32, null), entering(990, 1000, 1010, 180));
    // Chegou com a conversa na tela: entra, do começo até o fim.
    try std.testing.expectEqual(@as(?f32, 0), entering(1000, 1000, 1000, 180));
    try std.testing.expectEqual(@as(?f32, 0.5), entering(1100, 1000, 1190, 180));
    // Acabou (ou a janela ficou escondida e a mensagem é velha quando volta): não.
    try std.testing.expectEqual(@as(?f32, null), entering(1100, 1000, 1280, 180));
    try std.testing.expectEqual(@as(?f32, null), entering(1100, 1000, 600_000, 180));
    // O relógio voltou: não fica animando.
    try std.testing.expectEqual(@as(?f32, null), entering(5000, 1000, 4000, 180));
    // Chegou uns milissegundos depois da hora deste quadro: começa do zero, sem piscar.
    try std.testing.expectEqual(@as(?f32, 0), entering(1005, 1000, 1000, 180));
}

test "movimento: o popup que fecha some no tempo certo e solta a cópia" {
    try std.testing.expectEqual(@as(?f32, 1), closing(1000, 1000, 100));
    try std.testing.expectEqual(@as(?f32, 0.5), closing(1000, 1050, 100));
    try std.testing.expectEqual(@as(?f32, null), closing(1000, 1100, 100));
    try std.testing.expectEqual(@as(?f32, null), closing(1000, 9000, 100));
    // Relógio para trás ou sem duração ("reduzir movimento" nem começa): acabou.
    try std.testing.expectEqual(@as(?f32, null), closing(1000, 900, 100));
    try std.testing.expectEqual(@as(?f32, null), closing(1000, 1000, 0));
}

test "animacoes: o interruptor geral, o sistema e o estilo nenhum deixam tudo instantâneo" {
    // Tudo ligado, seguindo o tema.
    var r = resolve(.{}, .spring, 1);
    try std.testing.expect(!r.instant);
    try std.testing.expectEqual(Style.spring, r.style);
    // O interruptor "Animações" desligado (o "Reduzir movimento" ligado).
    r = resolve(.{ .on = false }, .spring, 1);
    try std.testing.expect(r.instant);
    // O sistema pede menos movimento: só vale com "Seguir o sistema".
    r = resolve(.{ .system_reduced = true }, .spring, 1);
    try std.testing.expect(!r.instant);
    r = resolve(.{ .follow_system = true, .system_reduced = true }, .spring, 1);
    try std.testing.expect(r.instant);
    r = resolve(.{ .follow_system = true, .system_reduced = false }, .ease, 1);
    try std.testing.expect(!r.instant);
    // O tema com `motion-style=none`, seguindo o tema.
    r = resolve(.{}, .none, 1);
    try std.testing.expect(r.instant);
}

test "animacoes: o estilo escolhido passa por cima do tema; seguir o tema usa o dele" {
    try std.testing.expectEqual(Style.ease, resolve(.{ .choice = .tema }, .ease, 1).style);
    try std.testing.expectEqual(Style.ease, resolve(.{ .choice = .suave }, .spring, 1).style);
    try std.testing.expectEqual(Style.spring, resolve(.{ .choice = .mola }, .ease, 1).style);
    // Mola escolhida num tema com `none`: a escolha vale, e anima.
    const r = resolve(.{ .choice = .mola }, .none, 1);
    try std.testing.expectEqual(Style.spring, r.style);
    try std.testing.expect(!r.instant);
    // Nenhum escolhido num tema com mola: instantâneo.
    try std.testing.expect(resolve(.{ .choice = .nenhum }, .spring, 1).instant);
}

test "animacoes: a velocidade da pessoa multiplica a do tema, dentro da faixa" {
    try std.testing.expectEqual(@as(f32, 1), resolve(.{}, .spring, 1).speed);
    try std.testing.expectEqual(@as(f32, 3), resolve(.{ .speed = 2 }, .spring, 1.5).speed);
    try std.testing.expectEqual(@as(f32, 0.25), resolve(.{ .speed = 0.5 }, .spring, 0.5).speed);
    try std.testing.expectEqual(@as(f32, 4), resolve(.{ .speed = 2 }, .spring, 2).speed);
    // Valores de um arquivo editado à mão ficam dentro da faixa.
    try std.testing.expectEqual(@as(f32, 2), resolve(.{ .speed = 50 }, .spring, 1).speed);
    try std.testing.expectEqual(@as(f32, 1), resolve(.{ .speed = std.math.nan(f32) }, .spring, 1).speed);
}

test "animacoes: um grupo desligado chega no alvo na hora, os outros continuam" {
    resetMotion();
    var groups: [group_count]bool = @splat(true);
    groups[@intFromEnum(Group.hover)] = false;
    apply(resolve(.{ .groups = groups }, .spring, 1));
    defer apply(resolve(.{}, .spring, 1));
    try std.testing.expect(!on(.hover));
    try std.testing.expect(on(.conversa));
    const kh = id("teste-grupo-hover", 1);
    const kc = id("teste-grupo-conversa", 1);
    _ = g(.hover).to(kh, 0, 20);
    _ = g(.conversa).to(kc, 0, 20);
    active = false;
    try std.testing.expectEqual(@as(f32, 1), g(.hover).to(kh, 1, 20));
    try std.testing.expect(!active);
    const v = g(.conversa).to(kc, 1, 20);
    try std.testing.expect(v > 0 and v < 1);
    try std.testing.expect(active);
    // O desligado não mexe no instantâneo dos outros (o `instant` volta como estava).
    try std.testing.expect(!instant);
    try std.testing.expectEqual(@as(f32, 1), g(.hover).since(now_ms - 1, 500));
    try std.testing.expect(g(.conversa).since(now_ms - 1, 500) < 1);
    // O interruptor geral desliga até os grupos ligados.
    apply(resolve(.{ .on = false }, .spring, 1));
    try std.testing.expect(!on(.conversa));
    try std.testing.expect(!g(.conversa).live());
}

test "animacoes: FLIP anda do lugar de antes até o novo e para" {
    resetMotion();
    // Na curva sem passar do ponto, para o meio do caminho ficar entre as pontas.
    style = .ease;
    defer style = .spring;
    const key = id("teste-flip", 1);
    const a: Rect = .{ .x = 0, .y = 0, .w = 100, .h = 50 };
    const b: Rect = .{ .x = 200, .y = 40, .w = 50, .h = 50 };
    // Primeira vez: já no lugar, sem pedir quadro.
    try std.testing.expectEqual(a, flip(key, a, 200, true));
    try std.testing.expect(!active);
    // Mudou: começa onde estava.
    var r = flip(key, b, 200, true);
    try std.testing.expectEqual(a.x, r.x);
    try std.testing.expect(active);
    now_ms += 100;
    r = flip(key, b, 200, true);
    try std.testing.expect(r.x > 50 and r.x < 200);
    try std.testing.expect(r.w < 100 and r.w > 50);
    // Mudou de novo no meio do caminho: parte de onde está agora, sem pular.
    const mid = r;
    r = flip(key, a, 200, true);
    try std.testing.expectEqual(mid.x, r.x);
    now_ms += 400;
    active = false;
    try std.testing.expectEqual(a, flip(key, a, 200, true));
    try std.testing.expect(!active);
    // Grupo desligado: direto.
    try std.testing.expectEqual(b, flip(key, b, 200, false));
    try std.testing.expect(!active);
    // E a próxima mudança parte do lugar certo.
    r = flip(key, a, 200, true);
    try std.testing.expectEqual(b.x, r.x);
}

test "animacoes: o aperto encolhe uns 4% e volta" {
    resetMotion();
    try std.testing.expectEqual(@as(f32, 1), pressScale(0));
    try std.testing.expectEqual(@as(f32, 0.96), pressScale(1));
    try std.testing.expectEqual(@as(f32, 0.96), pressScale(5));
    // Apertado: vai a 1 em poucos quadros; solto, volta e some do mapa.
    const key = id("teste-aperto", 1);
    try std.testing.expectEqual(@as(f32, 0), from(key, 0, 0, 40));
    var k: f32 = 0;
    var n: usize = 0;
    while (k < 1) : (n += 1) {
        k = from(key, 0, 1, 40);
        try std.testing.expect(n < 60);
    }
    try std.testing.expect(n < 20);
    n = 0;
    while (k > 0) : (n += 1) {
        k = from(key, 0, 0, 40);
        try std.testing.expect(n < 60);
    }
    try std.testing.expect(!values.contains(key));
}

test "animacoes: a imagem sai da miniatura, ou só esmaece com ela fora da tela" {
    const win: Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 800 };
    const thumb: Rect = .{ .x = 100, .y = 600, .w = 200, .h = 100 };
    const full: Rect = .{ .x = 200, .y = 100, .w = 600, .h = 300 };
    try std.testing.expectEqual(thumb, heroFrom(thumb, win).?);
    // Mais da metade fora (rolou para longe): só esmaece.
    try std.testing.expectEqual(@as(?Rect, null), heroFrom(.{ .x = 100, .y = 760, .w = 200, .h = 100 }, win));
    try std.testing.expectEqual(@as(?Rect, null), heroFrom(.{ .x = 100, .y = -500, .w = 200, .h = 100 }, win));
    try std.testing.expectEqual(@as(?Rect, null), heroFrom(null, win));
    // Do lugar da miniatura (k = 0) até o aberto (k = 1).
    try std.testing.expectEqual(thumb, heroRect(thumb, full, 0));
    try std.testing.expectEqual(full, heroRect(thumb, full, 1));
    const mid = heroRect(thumb, full, 0.5);
    try std.testing.expectEqual(@as(f32, 150), mid.x);
    try std.testing.expectEqual(@as(f32, 400), mid.w);
    // Sem a miniatura, fica no lugar.
    try std.testing.expectEqual(full, heroRect(null, full, 0.3));
}

test "animacoes: a tela dividida reparte a largura com quem entra e quem sai" {
    var out: [3]f32 = undefined;
    // Todos inteiros: cada um com o que quer.
    shareWidths(1000, &.{ 500, 500 }, &.{ 1, 1 }, out[0..2]);
    try std.testing.expectEqual(@as(f32, 500), out[0]);
    try std.testing.expectEqual(@as(f32, 500), out[1]);
    // O novo entrando: começa em 0, o outro com tudo.
    shareWidths(1000, &.{ 500, 500 }, &.{ 1, 0 }, out[0..2]);
    try std.testing.expectEqual(@as(f32, 1000), out[0]);
    try std.testing.expectEqual(@as(f32, 0), out[1]);
    // No meio: o de 500 a meio caminho fica com um terço; somam sempre o total.
    shareWidths(1000, &.{ 500, 500 }, &.{ 1, 0.5 }, out[0..2]);
    try std.testing.expectEqual(@as(f32, 667), out[0]);
    try std.testing.expectEqual(@as(f32, 333), out[1]);
    // Três, o do meio saindo: os outros dois dividem o que ele deixa.
    shareWidths(1201, &.{ 400, 400, 400 }, &.{ 1, 0.25, 1 }, &out);
    try std.testing.expectEqual(@as(f32, 1201), out[0] + out[1] + out[2]);
    try std.testing.expect(out[1] < out[0] and @abs(out[0] - out[2]) <= 1);
    // Nada inteiro (não acontece, mas não divide por zero).
    shareWidths(800, &.{ 400, 400 }, &.{ 0, 0 }, out[0..2]);
    try std.testing.expectEqual(@as(f32, 800), out[0] + out[1]);
}
