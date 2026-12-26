// what the processor panels read and control
const app = @import("app.zig");
const c = app.c;
const md = &app.md;
const debug = app.core.debug;

// called before each frame of the interface
pub fn update() void {}

// true when the key was used
pub fn keyDown(k: c.SDL_Keycode, mod: c.SDL_Keymod) bool {
    _ = .{ k, mod };
    return false;
}

export fn cpu_regs() c.Regs {
    return .{ .d = &md.cpu.d, .a = &md.cpu.a, .pc = md.cpu.pc -% 4, .sr = md.cpu.sr };
}

export fn break_add(space: c_int, kind: c_int, lo: u32, hi: u32) bool {
    return debug.breaks.add(.{ .space = @fromBackingInt(@intCast(space)), .kind = @intCast(kind), .lo = lo, .hi = hi });
}
