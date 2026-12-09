//! O cancelamento de eco da call (core/eco.zig) com o SDL. A referência é o que a saída da
//! call acabou de misturar: o callback depois da mistura (SDL_SetAudioPostmixCallback) roda
//! na thread de áudio do SDL e põe esse som no anel; a thread de voz lê um quadro do anel
//! para cada quadro do microfone. Fica de fora o que toca por outro dispositivo lógico (os
//! sons de aviso e o toque de chamada, de net/voz_audio.zig).
//!
//! O mesmo callback conta as amostras que estouraram a mistura (LARPER_VOICE_DEBUG=1) e, numa
//! call de verdade, anota uma vez a thread de saída para ela ganhar prioridade
//! (platform/prioridade.zig). Na demonstração, com o eco desligado e sem a depuração, nem
//! callback nem anel: custo zero.
const std = @import("std");
const c = @import("c");
const eco = @import("../core/eco.zig");
const prioridade = @import("../platform/prioridade.zig");

const alloc = std.heap.c_allocator;

/// Amostras da mistura final fora de -1..1 (o SDL corta seco): a soma das vozes estourou.
pub var mix_over: std.atomic.Value(u32) = .init(0);

pub const Eco = struct {
    /// O anel, criado na primeira vez que o eco liga numa call e solto no fim dela.
    ref: ?*eco.Referencia = null,
    /// O dispositivo com o callback (0: nenhum) e o que estava valendo quando ele entrou.
    dev: c.SDL_AudioDeviceID = 0,
    ligado: bool = false,
    depurar: bool = false,
    /// O que o callback faz, lido na thread de áudio.
    escrevendo: std.atomic.Value(bool) = .init(false),
    contando: std.atomic.Value(bool) = .init(false),
    /// Call de verdade: o callback anota a thread de saída (fica o mesmo a call inteira).
    prioridade: bool = false,

    /// O callback em `dev` conforme o eco e a depuração. A thread de voz chama a cada
    /// quadro e quando a saída troca: sem mudança, só compara.
    pub fn sync(e: *Eco, dev: c.SDL_AudioDeviceID, ligado: bool, depurar: bool) void {
        const quer = dev != 0 and (ligado or depurar or e.prioridade);
        if (e.dev == (if (quer) dev else 0) and e.ligado == ligado and e.depurar == depurar) return;
        // Tira antes de mexer: com a trava do dispositivo, ao voltar o callback não está
        // rodando, e o anel pode recomeçar sem ninguém escrevendo nele.
        if (e.dev != 0) _ = c.SDL_SetAudioPostmixCallback(e.dev, null, null);
        e.dev = 0;
        e.ligado = ligado;
        e.depurar = depurar;
        if (!quer) return;
        if (ligado) {
            if (e.ref == null) {
                const r = alloc.create(eco.Referencia) catch return;
                r.* = .{};
                e.ref = r;
            }
            e.ref.?.zerar();
        }
        e.escrevendo.store(ligado and e.ref != null, .release);
        e.contando.store(depurar, .release);
        if (c.SDL_SetAudioPostmixCallback(dev, postmix, e)) e.dev = dev;
    }

    /// O quadro de referência para o quadro do microfone que acabou de ser lido (`out`, uma
    /// amostra mono por amostra de canal). Nulo com o eco desligado ou sem saída.
    pub fn far(e: *Eco, out: []i16) ?[]const i16 {
        if (!e.ligado or e.dev == 0) return null;
        const r = e.ref orelse return null;
        r.ler(out);
        return out;
    }

    /// Fim da call, depois de fechar a saída (sem callback rodando).
    pub fn deinit(e: *Eco) void {
        if (e.dev != 0) _ = c.SDL_SetAudioPostmixCallback(e.dev, null, null);
        if (e.ref) |r| alloc.destroy(r);
        e.* = .{};
    }
};

fn postmix(ud: ?*anyopaque, spec: [*c]const c.SDL_AudioSpec, buffer: [*c]f32, buflen: c_int) callconv(.c) void {
    const e: *Eco = @ptrCast(@alignCast(ud orelse return));
    if (e.prioridade) prioridade.notaSaida();
    const n: usize = @intCast(@divTrunc(@max(buflen, 0), @sizeOf(f32)));
    const data = buffer[0..n];
    if (e.contando.load(.acquire)) {
        var over: u32 = 0;
        for (data) |v| {
            if (@abs(v) > 1) over += 1;
        }
        if (over > 0) _ = mix_over.fetchAdd(over, .monotonic);
    }
    if (e.escrevendo.load(.acquire)) if (e.ref) |r| {
        r.escreverF32(data, @intCast(@max(spec.*.channels, 0)), @intCast(@max(spec.*.freq, 0)));
    };
}
