//! A câmera do computador, igual para os dois sistemas: a lista (V4L2 no Linux, Media
//! Foundation no Windows), abrir a escolhida no modo mais perto do pedido e ler quadros.
//! E a câmera de mentira (o padrão de teste de core/camera_formato.zig), que a
//! demonstração, o QA e os prints usam: com `so_teste` ligado, nenhum aparelho é aberto
//! nem listado, nunca.
const std = @import("std");
const builtin = @import("builtin");
const fmt = @import("../core/camera_formato.zig");
const v4l2 = @import("camera_v4l2.zig");
const mf = if (builtin.os.tag == .windows) @import("camera_mf.zig") else struct {};

/// Demonstração, QA, janela fora da tela: só a câmera de teste (o app liga ao abrir).
pub var so_teste: std.atomic.Value(bool) = .init(false);

pub const tem_aparelho = builtin.os.tag == .linux or builtin.os.tag == .windows;

/// O id da câmera de teste na lista.
pub const id_teste = "teste";

pub const Item = struct {
    /// /dev/videoN no Linux, o link simbólico no Windows.
    id: [256]u8 = @splat(0),
    nome: [96]u8 = @splat(0),

    pub fn idSlice(i: *const Item) []const u8 {
        return std.mem.sliceTo(&i.id, 0);
    }
    pub fn nomeSlice(i: *const Item) []const u8 {
        return std.mem.sliceTo(&i.nome, 0);
    }

    fn de(id: []const u8, nome: []const u8) Item {
        var it: Item = .{};
        const a = @min(id.len, it.id.len - 1);
        @memcpy(it.id[0..a], id[0..a]);
        const b = @min(nome.len, it.nome.len - 1);
        @memcpy(it.nome[0..b], nome[0..b]);
        return it;
    }
};

/// As câmeras ligadas ao computador (abre cada uma só o tempo de perguntar o nome; não
/// liga nenhuma). Com `so_teste`, só a de teste.
pub fn lista(out: []Item) usize {
    if (out.len == 0) return 0;
    if (so_teste.load(.acquire)) {
        out[0] = Item.de(id_teste, "larperCord test pattern");
        return 1;
    }
    switch (builtin.os.tag) {
        .linux => {
            var itens: [16]v4l2.Item = undefined;
            const n = v4l2.lista(v4l2.Sistema{}, itens[0..@min(out.len, itens.len)]);
            for (itens[0..n], 0..) |*x, i| out[i] = Item.de(x.caminhoZ(), x.nomeSlice());
            return n;
        },
        .windows => {
            var itens: [16]mf.Item = undefined;
            const n = mf.lista(itens[0..@min(out.len, itens.len)]);
            for (itens[0..n], 0..) |*x, i| out[i] = Item.de(x.idSlice(), x.nomeSlice());
            return n;
        },
        else => return 0,
    }
}

pub const Erro = error{ SemCamera, NaoAbriu, SemModo, NaoConfigurou, Leitura };

/// Um quadro como a câmera mandou (o buffer vale até o próximo `quadro`).
pub const Bruto = struct {
    formato: fmt.Formato,
    dados: []const u8,
    /// Bytes por linha do primeiro plano (o NV12 tem o UV logo depois das `h` linhas).
    passo: u32,
};

/// A câmera de teste: o padrão, no ritmo pedido, sem aparelho.
pub const Teste = struct {
    w: u16,
    h: u16,
    fps: u8,
    n: u32 = 0,
    proximo_ms: i64 = 0,
};

const Impl = union(enum) {
    v4l2: if (builtin.os.tag == .linux) v4l2.Camera(v4l2.Sistema) else void,
    mf: if (builtin.os.tag == .windows) mf.Camera else void,
    teste: Teste,
};

pub const Captura = struct {
    impl: Impl,
    /// O formato dos quadros que saem e o modo da câmera.
    modo: fmt.Modo,

    /// Abre a câmera `id` (vazio: a primeira) no modo mais perto de `alvo`.
    pub fn abre(id: []const u8, alvo: fmt.Alvo) Erro!Captura {
        if (so_teste.load(.acquire) or std.mem.eql(u8, id, id_teste)) {
            if (!so_teste.load(.acquire)) return error.SemCamera;
            return .{ .impl = .{ .teste = .{ .w = alvo.w, .h = alvo.h, .fps = alvo.fps } }, .modo = .{ .formato = .nv12, .w = alvo.w, .h = alvo.h, .fps = alvo.fps } };
        }
        switch (builtin.os.tag) {
            .linux => {
                var caminho: [:0]const u8 = "/dev/video0";
                var b: [256]u8 = @splat(0);
                if (id.len > 0 and id.len < b.len) {
                    @memcpy(b[0..id.len], id);
                    caminho = b[0..id.len :0];
                } else if (id.len == 0) {
                    // A primeira que captura.
                    var itens: [1]v4l2.Item = undefined;
                    if (v4l2.lista(v4l2.Sistema{}, &itens) == 0) return error.SemCamera;
                    @memcpy(b[0..itens[0].caminho.len], &itens[0].caminho);
                    caminho = b[0..std.mem.indexOfScalar(u8, &b, 0).? :0];
                }
                var c = v4l2.Camera(v4l2.Sistema).abre(.{}, caminho) catch |e| return switch (e) {
                    error.NaoAbriu => error.SemCamera,
                    else => error.NaoAbriu,
                };
                errdefer c.fecha();
                c.listaModos();
                const m = fmt.escolhe(c.modosSlice(), alvo) orelse return error.SemModo;
                c.inicia(m) catch return error.NaoConfigurou;
                return .{ .impl = .{ .v4l2 = c }, .modo = c.modo };
            },
            .windows => {
                var c = mf.Camera.abre(id) catch |e| return switch (e) {
                    error.SemCamera, error.SemMediaFoundation => error.SemCamera,
                    else => error.NaoAbriu,
                };
                errdefer c.fecha();
                const m = fmt.escolhe(c.modosSlice(), alvo) orelse return error.SemModo;
                c.inicia(m) catch return error.NaoConfigurou;
                return .{ .impl = .{ .mf = c }, .modo = c.modo };
            },
            else => return error.SemCamera,
        }
    }

    pub fn teste(c: *Captura) ?*Teste {
        return switch (c.impl) {
            .teste => |*x| x,
            else => null,
        };
    }

    /// O próximo quadro da câmera de verdade (null: nada em `espera_ms`). A de teste não
    /// passa por aqui (quem chama desenha o padrão).
    pub fn quadro(c: *Captura, espera_ms: i32) Erro!?Bruto {
        switch (c.impl) {
            .v4l2 => |*x| if (comptime builtin.os.tag == .linux) {
                const q = (x.quadro(espera_ms) catch return error.Leitura) orelse return null;
                return .{ .formato = x.modo.formato, .dados = q.dados, .passo = x.bytesperline };
            } else unreachable,
            .mf => |*x| if (comptime builtin.os.tag == .windows) {
                const d = (x.quadro() catch return error.Leitura) orelse return null;
                return .{ .formato = x.modo.formato, .dados = d, .passo = x.passo };
            } else unreachable,
            .teste => return null,
        }
    }

    pub fn fecha(c: *Captura) void {
        switch (c.impl) {
            .v4l2 => |*x| if (comptime builtin.os.tag == .linux) x.fecha(),
            .mf => |*x| if (comptime builtin.os.tag == .windows) x.fecha(),
            .teste => {},
        }
    }
};
