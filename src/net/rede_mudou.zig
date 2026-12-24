//! A rede do computador mudou (VPN ligada, desligada ou trocada, do Wi-Fi para o cabo)? As
//! conexões abertas pela rede de antes ficam mudas sem erro nenhum, e o app só descobria no
//! segundo heartbeat sem resposta, mais de um minuto depois. Aqui: de que endereço deste
//! computador o sistema mandaria um pacote para o Discord. Mudou o endereço, mudou a rede.
//! Nada é mandado: `connect` num socket UDP só escolhe a rota. Quem usa: net/discord.zig (o
//! gateway) e net/voice.zig (a call), cada um com o seu `Vigia`.
//! Trocar de servidor numa VPN que mantém o mesmo endereço não aparece aqui: quem pega é o
//! heartbeat sem resposta e o keepalive do TCP.
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");

pub const Que = enum {
    nada,
    /// Outra rede: o que estava aberto pela de antes não serve mais.
    mudou,
    /// Estava sem rota nenhuma e voltou pela mesma rede: vale tentar já.
    voltou,
};

pub const intervalo_ms: i64 = 1000;

/// Sobe quando as conexões guardadas morreram com a rede: quem reaproveita as suas (as
/// imagens, ui/images.zig) abre outras em vez de esperar 20 s em cada uma.
pub var geracao: std.atomic.Value(usize) = .init(0);

pub const Vigia = struct {
    /// O endereço da rede em uso (0 = ainda não se sabe).
    atual: u32 = 0,
    /// Um endereço novo visto uma vez: só vale na segunda (a VPN passa por estados no meio).
    novo: u32 = 0,
    sem_rota: bool = false,
    proximo_ms: i64 = 0,

    /// Olha a rota, no máximo uma vez por `intervalo_ms`.
    pub fn passo(v: *Vigia, agora: i64) Que {
        // (O relógio que anda para trás não deixa a vigia parada.)
        if (agora < v.proximo_ms and v.proximo_ms - agora <= intervalo_ms) return .nada;
        v.proximo_ms = agora + intervalo_ms;
        return v.olha(origem() orelse 0);
    }

    fn olha(v: *Vigia, ip: u32) Que {
        if (ip == 0) {
            v.sem_rota = true;
            v.novo = 0;
            return .nada;
        }
        if (v.atual == 0 or ip == v.atual) {
            const voltou = v.sem_rota;
            v.* = .{ .atual = ip, .proximo_ms = v.proximo_ms };
            return if (voltou) .voltou else .nada;
        }
        if (ip != v.novo) {
            v.novo = ip;
            return .nada;
        }
        v.* = .{ .atual = ip, .proximo_ms = v.proximo_ms };
        return .mudou;
    }
};

/// O endereço de saída para o Discord (null = sem rota).
fn origem() ?u32 {
    if (sys.web) return null;
    const s = sys.udpSocket() orelse return null;
    defer sys.closeSocket(s);
    const para = sys.ipv4("162.159.128.233", 443) orelse return null;
    if (c.connect(s, @ptrCast(&para), @sizeOf(sys.SockAddrIn)) != 0) return null;
    var de = std.mem.zeroes(sys.SockAddrIn);
    var len: if (sys.windows) c_int else c.socklen_t = @sizeOf(sys.SockAddrIn);
    if (c.getsockname(s, @ptrCast(&de), &len) != 0) return null;
    return std.mem.readInt(u32, std.mem.asBytes(&de.sin_addr)[0..4], .big);
}

/// A call que caiu por causa da rede pede o canal de novo em vez de sair: até `max` vezes
/// numa janela, para uma call que o Discord recusa sempre não ficar pedindo para sempre.
pub const Volta = struct {
    ate_ms: i64 = 0,
    restam: u8 = 0,

    pub const janela_ms: i64 = 3 * 60_000;
    pub const max: u8 = 3;

    pub fn caiu(v: *Volta, agora: i64) void {
        if (agora < v.ate_ms) return;
        v.* = .{ .ate_ms = agora + janela_ms, .restam = max };
    }

    pub fn pede(v: *Volta, agora: i64) bool {
        if (v.restam == 0 or agora >= v.ate_ms) return false;
        v.restam -= 1;
        return true;
    }
};

const t = std.testing;

test "rede: o endereço novo vale na segunda vez que aparece" {
    var v: Vigia = .{};
    try t.expectEqual(Que.nada, v.olha(10));
    try t.expectEqual(Que.nada, v.olha(10));
    try t.expectEqual(Que.nada, v.olha(20));
    try t.expectEqual(Que.mudou, v.olha(20));
    try t.expectEqual(Que.nada, v.olha(20));
    // De volta à de antes (a VPN desligou): também é troca.
    try t.expectEqual(Que.nada, v.olha(10));
    try t.expectEqual(Que.mudou, v.olha(10));
}

test "rede: um endereço que pisca no meio da troca não conta" {
    var v: Vigia = .{};
    _ = v.olha(10);
    try t.expectEqual(Que.nada, v.olha(20));
    try t.expectEqual(Que.nada, v.olha(10));
    try t.expectEqual(Que.nada, v.olha(20));
    try t.expectEqual(Que.nada, v.olha(30));
    try t.expectEqual(Que.mudou, v.olha(30));
}

test "rede: sem rota e de volta" {
    var v: Vigia = .{};
    _ = v.olha(10);
    try t.expectEqual(Que.nada, v.olha(0));
    try t.expectEqual(Que.voltou, v.olha(10));
    try t.expectEqual(Que.nada, v.olha(10));
    // Caiu e voltou por outra rede.
    try t.expectEqual(Que.nada, v.olha(0));
    try t.expectEqual(Que.nada, v.olha(20));
    try t.expectEqual(Que.mudou, v.olha(20));
    // O app abriu sem internet.
    var w: Vigia = .{};
    try t.expectEqual(Que.nada, w.olha(0));
    try t.expectEqual(Que.voltou, w.olha(10));
}

test "rede: a call pede o canal de novo até o limite da janela" {
    var v: Volta = .{};
    try t.expect(!v.pede(1000));
    v.caiu(1000);
    for (0..Volta.max) |_| {
        try t.expect(v.pede(2000));
        v.caiu(2000);
    }
    try t.expect(!v.pede(3000));
    const depois = 1000 + Volta.janela_ms;
    v.caiu(depois);
    try t.expect(v.pede(depois));
}
