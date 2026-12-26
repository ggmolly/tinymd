// breakpoints on code and on every kind of memory
const std = @import("std");
const debug = @import("../debug.zig");
const run = @import("run.zig");
const trace = @import("trace.zig");

pub const Break = extern struct {
    lo: u32 = 0,
    hi: u32 = 0, // last address, included
    hits: u32 = 0,
    space: debug.Space = .m68k,
    kind: u8 = 1, // 1 executed, 2 read, 4 written
    on: bool = true,
    stops: bool = true, // false only logs the hit
    cond: [64]u8 = @splat(0), // expression ended by a 0, empty is always true
};

pub var list: [64]Break = undefined;
pub var n: u32 = 0;

pub const Hit = struct {
    i: u32,
    pc: u32,
    access: ?debug.Access,

    // like "Breakpoint 2, DMA wrote $0EEE to CRAM $10, pc $001234"
    pub fn text(h: Hit, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        h.print(&w) catch {};
        return w.buffered();
    }

    fn print(h: Hit, w: *std.Io.Writer) !void {
        try w.print("Breakpoint {d}", .{h.i + 1});
        const a = h.access orelse return w.print(" at ${X:0>4}", .{h.pc});
        const by = ([_][]const u8{ "68000", "Z80", "DMA", "VDP" })[@backingInt(a.by)];
        const space = ([_][]const u8{ "", "Z80 ", "VRAM ", "CRAM ", "VSRAM ", "register " })[@backingInt(a.space)];
        try w.print(", {s} {s} $", .{ by, if (a.write) "wrote" else "read" });
        try if (a.size == 1) w.print("{X:0>2}", .{a.value}) else w.print("{X:0>4}", .{a.value});
        try w.print(" {s} {s}${X}, pc ${X:0>4}", .{ if (a.write) "to" else "from", space, a.addr, h.pc });
    }
};
pub var last: Hit = undefined; // the latest that stopped

// false when the list is full
pub fn add(b: Break) bool {
    if (n == list.len) return false;
    list[n] = b;
    n += 1;
    changed();
    return true;
}

pub fn remove(i: u32) void {
    n -= 1;
    for (i..n) |k| list[k] = list[k + 1];
    debug.update();
}

// the list was edited
pub fn changed() void {
    for (list[0..n]) |*b| {
        b.lo = real(b.space, b.lo);
        b.hi = @max(b.lo, real(b.space, b.hi));
    }
    debug.update();
}

// the breakpoint made for the execution of this address alone
pub fn at(cpu: trace.Cpu, addr: u32) ?u32 {
    for (list[0..n], 0..) |b, i| {
        if (b.kind == 1 and @backingInt(b.space) == @backingInt(cpu) and b.lo == addr and b.hi == addr) return @intCast(i);
    }
    return null;
}

// both rams repeat over a larger area, a breakpoint sees every copy
pub fn real(space: debug.Space, a: u32) u32 {
    return switch (space) {
        .m68k => if (a & 0xe00000 == 0xe00000) a & 0xffff | 0xff0000 else a & 0xffffff,
        .z80 => if (a & 0xc000 == 0) a & 0x1fff else a & 0xffff,
        .vram => a & 0xffff,
        .cram, .vsram => a & 0x7f,
        .vdp_reg => a & 0x1f,
    };
}

pub fn wants() debug.Want {
    var w: debug.Want = .{};
    for (list[0..n]) |b| if (b.on) {
        if (b.kind & 6 != 0) w = .{ .mem = true, .exec = true, .z80 = true }; // so debug.pc is known
        if (b.kind & 1 != 0 and b.space == .m68k) w.exec = true;
        if (b.kind & 1 != 0 and b.space == .z80) w.z80 = true;
    };
    return w;
}

pub fn exec(cpu: trace.Cpu, pc: u32) bool {
    return check(@fromBackingInt(@backingInt(cpu)), 1, real(@fromBackingInt(@backingInt(cpu)), pc), 1, .{ .i = 0, .pc = pc, .access = null });
}

pub fn access(a: debug.Access) void {
    // a cpu reads its program at pc, and dbcc also reads its target when the loop ends
    if (!a.write) switch (a.by) {
        .m68k => if (a.addr == debug.md.cpu.pc & 0xffffff or debug.md.cpu.ird & 0xf0f8 == 0x50c8) return,
        .z80 => if (a.space == .z80 and a.addr == debug.md.sub.cpu.pc) return,
        else => {},
    };
    const cpu: trace.Cpu = if (a.by == .z80) .z80 else .m68k;
    const now = if (cpu == .z80) debug.pc.z80 else debug.pc.m68k & 0xffffff;
    // video memory is written some slots after the instruction
    const video = a.space == .vram or a.space == .cram or a.space == .vsram;
    const hit: Hit = .{ .i = 0, .pc = if (video) debug.events.writer() orelse now else now, .access = a };
    const kind: u8 = if (a.write) 4 else 2;
    var stops = check(a.space, kind, real(a.space, a.addr), a.size, hit);
    // the 68000 reaches the ram of the z80 at $A00000, a word only moves its first byte
    if (a.space == .m68k and a.addr >> 14 == 0xa00000 >> 14) stops = check(.z80, kind, a.addr & 0x1fff, 1, hit) or stops;
    if (stops) _ = run.stopBy(cpu, .watchpoint);
}

fn check(space: debug.Space, kind: u8, addr: u32, size: u32, hit: Hit) bool {
    var stops = false;
    for (list[0..n], 0..) |*b, i| {
        if (!b.on or b.kind & kind == 0 or b.space != space or addr > b.hi or addr + size <= b.lo) continue;
        const cond = std.mem.sliceTo(&b.cond, 0);
        if (cond.len != 0 and debug.expr.eval(cond) orelse 1 == 0) continue;
        b.hits +%= 1;
        var h = hit;
        h.i = @intCast(i);
        if (b.stops) {
            stops = true;
            last = h;
        } else {
            var buf: [96]u8 = undefined;
            debug.log.print("{s}", .{h.text(&buf)});
        }
    }
    return stops;
}
