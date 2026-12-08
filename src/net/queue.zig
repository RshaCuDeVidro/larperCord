//! Fila protegida por mutex para trocar mensagens entre threads.
const std = @import("std");
const sys = @import("../platform/sys.zig");
const c = @import("c");

pub fn Queue(comptime T: type) type {
    return struct {
        const Self = @This();

        mutex: *c.SDL_Mutex,
        cond: *c.SDL_Condition,
        items: std.ArrayList(T) = .empty,
        gpa: std.mem.Allocator,
        /// Se >= 0, cada push escreve um byte aqui (acorda quem dorme num poll).
        wake_fd: sys.Socket = sys.no_socket,
        /// `stop` foi chamado: quem espera sem prazo acorda e volta sem item.
        stopped: bool = false,

        pub fn init(gpa: std.mem.Allocator) !Self {
            return .{
                .gpa = gpa,
                .mutex = c.SDL_CreateMutex() orelse return error.SdlMutex,
                .cond = c.SDL_CreateCondition() orelse return error.SdlCondition,
            };
        }

        pub fn deinit(q: *Self) void {
            q.items.deinit(q.gpa);
            c.SDL_DestroyCondition(q.cond);
            c.SDL_DestroyMutex(q.mutex);
        }

        pub fn push(q: *Self, item: T) void {
            _ = q.tryPush(item);
        }

        /// Como `push`, dizendo se entrou. false (sem memória): o item não entrou e
        /// continua sendo de quem chamou, que solta o que ele tem.
        pub fn tryPush(q: *Self, item: T) bool {
            c.SDL_LockMutex(q.mutex);
            defer c.SDL_UnlockMutex(q.mutex);
            q.items.append(q.gpa, item) catch return false;
            c.SDL_SignalCondition(q.cond);
            if (sys.valid(q.wake_fd)) sys.wakeSignal(q.wake_fd);
            return true;
        }

        /// Move tudo que está na fila para `out` (que deve estar vazio).
        pub fn drain(q: *Self, out: *std.ArrayList(T)) void {
            c.SDL_LockMutex(q.mutex);
            defer c.SDL_UnlockMutex(q.mutex);
            std.mem.swap(std.ArrayList(T), &q.items, out);
        }

        /// Espera até `timeout_ms` e tira o item mais novo (LIFO), ou null. Com
        /// `timeout_ms` negativo espera sem prazo, até chegar um item ou até `stop`
        /// (a thread parada não acorda à toa).
        pub fn waitPop(q: *Self, timeout_ms: i32) ?T {
            c.SDL_LockMutex(q.mutex);
            defer c.SDL_UnlockMutex(q.mutex);
            if (timeout_ms < 0) {
                // O `stopped` conferido sob a trava: o `stop` não se perde entre a
                // conferência e a espera.
                while (q.items.items.len == 0 and !q.stopped) c.SDL_WaitCondition(q.cond, q.mutex);
            } else if (q.items.items.len == 0 and timeout_ms > 0)
                _ = c.SDL_WaitConditionTimeout(q.cond, q.mutex, timeout_ms);
            return q.items.pop();
        }

        /// Acorda todo mundo que está esperando (para encerrar).
        pub fn wakeAll(q: *Self) void {
            c.SDL_LockMutex(q.mutex);
            defer c.SDL_UnlockMutex(q.mutex);
            c.SDL_BroadcastCondition(q.cond);
        }

        /// Para de vez: quem espera sem prazo acorda (e volta sem item com a fila vazia).
        pub fn stop(q: *Self) void {
            c.SDL_LockMutex(q.mutex);
            defer c.SDL_UnlockMutex(q.mutex);
            q.stopped = true;
            c.SDL_BroadcastCondition(q.cond);
        }

        /// Espera até `timeout_ms` por um item e drena a fila.
        pub fn waitDrain(q: *Self, out: *std.ArrayList(T), timeout_ms: i32) void {
            c.SDL_LockMutex(q.mutex);
            defer c.SDL_UnlockMutex(q.mutex);
            if (q.items.items.len == 0 and timeout_ms > 0)
                _ = c.SDL_WaitConditionTimeout(q.cond, q.mutex, timeout_ms);
            std.mem.swap(std.ArrayList(T), &q.items, out);
        }
    };
}
