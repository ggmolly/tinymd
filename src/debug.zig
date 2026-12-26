// the hooks the chips call for the debugger, they compile to nothing in builds without it
// each part of src/debug keeps its own state and says in update() which hooks it needs
const Md = @import("md.zig").Md;
pub const on = @import("options").debug;

pub const run = @import("debug/run.zig");
pub const breaks = @import("debug/breaks.zig");
pub const trace = @import("debug/trace.zig");
pub const events = @import("debug/events.zig");
pub const origin = @import("debug/origin.zig");
pub const log = @import("debug/log.zig");
pub const scope = @import("debug/scope.zig");
pub const expr = @import("debug/expr.zig");
pub const symbols = @import("debug/symbols.zig");
pub const dis68k = @import("debug/dis68k.zig");
pub const disz80 = @import("debug/disz80.zig");

pub const Want = packed struct(u8) {
    exec: bool = false, // before every 68000 instruction
    z80: bool = false, // before every z80 instruction
    mem: bool = false, // every access to a memory
    events: bool = false, // what the vdp and the sound chips see
    log: bool = false, // mistakes and messages of the game
    scope: bool = false, // the output of each sound channel
    _: u2 = 0,
};
pub const Space = enum(u8) { m68k, z80, vram, cram, vsram, vdp_reg };
pub const Source = enum(u8) { m68k, z80, dma, vdp };
pub const Access = struct { space: Space, addr: u32, value: u32, size: u8, write: bool, by: Source };
pub const Event = enum(u8) { reg, vram, cram, vsram, dma, fill, copy, dma_end, read, status, hv, hint, vint, iack, ym, psg, busreq, z80_reset };
pub const Alert = enum(u8) { unmapped_read, unmapped_write, rom_write, unset_ram, z80_bus, z80_bank, vdp_port, vdp_busy, dma_source, dma_wrap, exception };

// the console being debugged, set by the host
pub var md: *Md = undefined;
// what is hooked right now: clear it around frames the player never sees (run-ahead, rewind)
pub var want: Want = .{};
// the instruction each cpu is running, known while its hook is on
pub var pc: struct { m68k: u32 = 0, z80: u16 = 0, in_z80: bool = false } = .{};
// layers left out of the picture: 1 plane a, 2 plane b, 4 window, 8 sprites
pub var hide: u8 = 0;

pub fn update() void {
    var w: u8 = 0;
    inline for (.{ run, breaks, trace, events, origin, log, scope }) |part| w |= @bitCast(@as(Want, part.wants()));
    want = @bitCast(w);
}

// true stops the frame before the next 68000 instruction
pub inline fn exec() bool {
    return on and want.exec and execSlow();
}

fn execSlow() bool {
    @branchHint(.unlikely);
    pc.m68k = md.cpu.pc -% 4;
    if (run.exec()) return true;
    trace.exec();
    return false;
}

pub inline fn exception(vec: u8) void {
    if (on and want.exec) trace.exception(vec);
    if (on and want.log and vec < 24) log.alert(.exception, @as(u32, vec) << 24 | (md.cpu.fault_addr & 0xffffff));
}

// true leaves the z80 where it is, run.zig then stops the 68000 too
pub inline fn execZ80() bool {
    return on and want.z80 and execZ80Slow();
}

fn execZ80Slow() bool {
    @branchHint(.unlikely);
    pc.z80 = md.sub.cpu.pc;
    pc.in_z80 = true;
    if (run.execZ80()) return true;
    trace.execZ80();
    return false;
}

// the 68000 goes on
pub inline fn leaveZ80() void {
    if (on and want.z80) pc.in_z80 = false;
}

pub inline fn access(space: Space, addr: u32, value: u32, size: u8, write: bool, by: Source) void {
    if (on and want.mem) accessSlow(.{ .space = space, .addr = addr, .value = value, .size = size, .write = write, .by = by });
}

fn accessSlow(a: Access) void {
    @branchHint(.unlikely);
    breaks.access(a);
    origin.access(a);
    log.access(a);
}

pub inline fn event(kind: Event, addr: u32, value: u32) void {
    if (on and want.events) events.add(kind, addr, value);
}

// a word enters the vdp fifo, it is written some slots later
pub inline fn queued() void {
    if (on and (want.events or want.mem)) events.queued();
}

pub inline fn alert(kind: Alert, addr: u32) void {
    if (on and want.log) log.alert(kind, addr);
}

// a 68000 bus dma starts, a length of 0 is 64 kwords
pub inline fn dma(src: u32, words: u16) void {
    if (on and want.log) log.dma(src, words);
}

// registers 24 to 31 don't exist, homebrew writes messages to them for emulators (gens kmod)
pub inline fn vdpReg(r: u5, value: u8) void {
    access(.vdp_reg, r, value, 1, true, .m68k);
    event(.reg, r, value);
    if (on and want.log and r >= 24) log.reg(r, value);
}

test {
    _ = .{ run, breaks, trace, events, origin, log, scope, expr, symbols, dis68k, disz80 };
}
