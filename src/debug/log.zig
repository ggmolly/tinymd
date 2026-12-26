// messages for homebrew developers: mistakes seen on the bus and text the game prints
const std = @import("std");
const debug = @import("../debug.zig");

pub const Message = struct {
    kind: ?debug.Alert, // null is text
    z80: bool,
    count: u32 = 1,
    frame: u32, // of the first one, like the address
    pc: u32,
    addr: u32,
    len: u8 = 0,
    text: [160]u8 = undefined,

    // its bit in the masks of kinds
    pub fn bit(m: *const Message) u4 {
        return if (m.kind) |k| @intCast(@backingInt(k) + 1) else 0;
    }
};

// what the host sets up
pub var on = false;
pub var unset = false; // look for ram read before it is written
pub var pause: u16 = 0; // kinds that stop the game the first time an instruction causes them

pub var list: [1024]Message = undefined; // message i is at i % list.len
pub var n: u32 = 0; // since the last clear

var seen: [1024]u32 = @splat(0); // last message by hash of its cause
var line: [160]u8 = undefined;
var line_len: u8 = 0;
var timer: u64 = 0;

pub fn wants() debug.Want {
    return .{ .log = on, .exec = on, .z80 = on, .mem = on and unset };
}

pub fn clear() void {
    n = 0;
}

// the oldest message still there
pub fn first() u32 {
    return n -| @as(u32, list.len);
}

fn put(m: Message) *Message {
    defer n += 1;
    list[n % list.len] = m;
    return &list[n % list.len];
}

fn message(kind: ?debug.Alert, addr: u32) Message {
    const pc = debug.pc;
    return .{ .kind = kind, .z80 = pc.in_z80, .frame = debug.md.vdp.frame, .pc = if (pc.in_z80) pc.z80 else pc.m68k & 0xffffff, .addr = addr };
}

pub fn alert(kind: debug.Alert, addr: u32) void {
    const m = message(kind, addr);
    const last = &seen[(m.pc >> 1 ^ @as(u32, @backingInt(kind)) << 6) % seen.len];
    if (last.* < n and last.* >= first()) {
        const old = &list[last.* % list.len];
        if (old.kind == kind and old.pc == m.pc and old.z80 == m.z80) {
            old.count +|= 1;
            return;
        }
    }
    last.* = n;
    if (pause >> put(m).bit() & 1 != 0) debug.run.stop(.alert);
}

fn text(s: []const u8) void {
    var m = message(null, 0);
    if (n != 0) {
        const old = &list[(n - 1) % list.len];
        if (old.kind == null and std.mem.eql(u8, old.text[0..old.len], s)) {
            old.count +|= 1;
            return;
        }
    }
    m.len = @intCast(s.len);
    @memcpy(m.text[0..s.len], s);
    _ = put(m);
}

// a line of text from another part of the debugger, cut when it is too long
pub fn print(comptime fmt: []const u8, args: anytype) void {
    var buf: [160]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print(fmt, args) catch {};
    text(w.buffered());
}

// a write to vdp register 24 to 31, gens kmod gave a meaning to the last three
pub fn reg(r: u5, value: u8) void {
    switch (r) {
        29 => if (value == 0) {
            print("Halted by the game", .{});
            debug.run.stop(.alert);
        },
        30 => {
            if (value != 0) {
                line[line_len] = @max(value, ' ');
                line_len += 1;
            }
            if (line_len == line.len or (value == 0 and line_len != 0)) {
                text(line[0..line_len]);
                line_len = 0;
            }
        },
        31 => {
            // an older save state can take the clock back
            if (value & 0x80 == 0) print("Timer: {d} cycles", .{(debug.md.clock -| timer) / 7});
            if (value & 0xc0 != 0) timer = debug.md.clock;
        },
        else => {},
    }
}

// the source counter has 16 bits of words, so it wraps inside its 128 KB
pub fn dma(src: u32, words: u16) void {
    if (src >= 0xa00000 and src < 0xe00000) alert(.dma_source, src);
    if ((src & 0x1ffff) + (@as(u32, words -% 1) + 1) * 2 > 0x20000) alert(.dma_wrap, src);
}

var blank: [0x10000]bool = @splat(false); // bytes of ram nobody wrote yet
var last_clock: u64 = 0;

// a game starts: nothing is in ram yet
pub fn started() void {
    clear();
    blank = @splat(true);
    last_clock = debug.md.clock;
    line_len = 0;
}

pub fn access(a: debug.Access) void {
    if (!on or !unset) return;
    // time jumps when a save state is loaded or while this is off, then all of ram counts as written
    const now = debug.md.clock;
    if (@max(now, last_clock) - @min(now, last_clock) > 10 * 3420 * 313) blank = @splat(false);
    last_clock = now;
    if (a.space != .m68k or a.addr < 0xe00000) return;
    const bytes = blank[a.addr & 0xffff ..][0..a.size];
    const unknown = std.mem.indexOfScalar(bool, bytes, true) != null;
    @memset(bytes, false);
    if (unknown and !a.write and !(a.by == .m68k and discards(a.addr))) alert(.unset_ram, a.addr);
}

// reads whose value the 68000 doesn't use: prefetch, clr, scc, move from sr, and the word after a movem
fn discards(addr: u32) bool {
    const cpu = &debug.md.cpu;
    const op = cpu.ird;
    return addr == cpu.pc & 0xffffff or op & 0xff00 == 0x4200 or op & 0xf0c0 == 0x50c0 or op & 0xffc0 == 0x40c0 or op & 0xfb80 == 0x4880;
}

// what an alert says
pub fn describe(m: *const Message, buf: []u8) []const u8 {
    const a = m.addr & 0xffffff;
    const kind = m.kind orelse return m.text[0..m.len];
    return switch (kind) {
        .unmapped_read => std.fmt.bufPrint(buf, "Read at ${X:0>6}, where nothing answers", .{a}),
        .unmapped_write => std.fmt.bufPrint(buf, "Write at ${X:0>6}, where nothing answers", .{a}),
        .rom_write => std.fmt.bufPrint(buf, "Write to ROM at ${X:0>6}", .{a}),
        .unset_ram => std.fmt.bufPrint(buf, "RAM at ${X:0>6} read before it is written", .{a}),
        .z80_bus => std.fmt.bufPrint(buf, "${X:0>6} used without the Z80 bus", .{a}),
        .z80_bank => std.fmt.bufPrint(buf, "The Z80 can't reach ${X:0>6}", .{a}),
        .vdp_port => std.fmt.bufPrint(buf, "No VDP port at ${X:0>6}", .{a}),
        .vdp_busy => std.fmt.bufPrint(buf, "VDP written during a fill or a copy, at ${X:0>4}", .{a}),
        .dma_source => std.fmt.bufPrint(buf, "DMA from ${X:0>6}, not in ROM or RAM", .{a}),
        .dma_wrap => std.fmt.bufPrint(buf, "DMA from ${X:0>6} crosses a 128 KB border", .{a}),
        .exception => switch (m.addr >> 24) {
            3 => std.fmt.bufPrint(buf, "Address error at ${X:0>6}", .{a}),
            4 => "Illegal instruction",
            5 => "Division by zero",
            6 => "CHK out of bounds",
            7 => "TRAPV on overflow",
            8 => "Privilege violation",
            9 => "Trace exception",
            10 => "Line A instruction",
            11 => "Line F instruction",
            else => unreachable, // the 68000 has no other below the interrupts
        },
    } catch unreachable;
}

const t = std.testing;

fn testGame() !*@import("../md.zig").Md {
    const md = try t.allocator.create(@import("../md.zig").Md);
    const rom = comptime blk: {
        var r: [0x400]u8 = @splat(0);
        r[1] = 0xff; // stack at $ff0000
        r[6] = 2; // start at $200
        break :blk r;
    };
    md.init(&rom, .{});
    debug.md = md;
    on = true;
    started();
    return md;
}

fn testEnd() void {
    t.allocator.destroy(debug.md);
    on = false;
    unset = false;
    pause = 0;
    debug.run.stopped = .none;
    clear();
    debug.update();
}

test "kmod registers print, time and halt" {
    const md = try testGame();
    defer testEnd();
    for ("Hi") |ch| reg(30, ch);
    try t.expectEqual(0, n);
    reg(30, 0);
    reg(30, 0);
    try t.expectEqualStrings("Hi", list[0].text[0..list[0].len]);
    for (0..200) |_| reg(30, 'x');
    reg(30, 0);
    try t.expectEqual(3, n);
    try t.expectEqual(40, list[2].len);
    // $9f80 starts the timer, $9f40 prints it
    reg(31, 0x80);
    md.clock += 700;
    reg(31, 0x40);
    try t.expectEqualStrings("Timer: 100 cycles", list[3].text[0..list[3].len]);
    md.clock = 0;
    reg(31, 0x40);
    try t.expectEqualStrings("Timer: 0 cycles", list[4].text[0..list[4].len]);
    for ("a\nb\x00") |ch| reg(30, ch);
    try t.expectEqualStrings("a b", list[5].text[0..list[5].len]);
    try t.expectEqual(.none, debug.run.stopped);
    reg(29, 0);
    try t.expectEqual(.alert, debug.run.stopped);
}

test "repeats are counted and the ring forgets the oldest" {
    _ = try testGame();
    defer testEnd();
    pause = 1 << @backingInt(debug.Alert.rom_write) + 1;
    debug.pc.m68k = 0x1234;
    for (0..500) |i| alert(.rom_write, @intCast(i));
    alert(.vdp_port, 0xc00018);
    try t.expectEqual(2, n);
    try t.expectEqual(500, list[0].count);
    try t.expectEqual(.alert, debug.run.stopped);
    // a known mistake doesn't stop the game again
    debug.run.stopped = .none;
    alert(.rom_write, 0);
    try t.expectEqual(.none, debug.run.stopped);
    for (0..list.len) |i| print("{d}", .{i});
    try t.expectEqual(2, first());
    alert(.rom_write, 0);
    try t.expectEqual(1, list[(n - 1) % list.len].count);
}

test "dma limits" {
    _ = try testGame();
    defer testEnd();
    dma(0x1fffe, 1);
    dma(0x20000, 0);
    dma(0xff0000, 0x8000);
    try t.expectEqual(0, n);
    dma(0x1fffe, 2);
    try t.expectEqual(.dma_wrap, list[0].kind);
    dma(0xa04000, 1);
    try t.expectEqual(.dma_source, list[1].kind);
}

test "ram read before it is written" {
    const md = try testGame();
    defer testEnd();
    unset = true;
    md.cpu.ird = 0x3010; // move.w (a0),d0
    const rd: debug.Access = .{ .space = .m68k, .addr = 0xff1000, .value = 0, .size = 2, .write = false, .by = .m68k };
    var wr = rd;
    wr.write = true;
    access(wr);
    access(rd);
    try t.expectEqual(0, n);
    var next = rd;
    next.addr += 2;
    access(next);
    try t.expectEqual(1, n);
    next.addr += 2;
    md.cpu.ird = 0x4250; // clr.w (a0) reads before it writes
    access(next);
    try t.expectEqual(1, list[0].count);
    // a save state from much later fills ram
    md.clock += 1 << 32;
    md.cpu.ird = 0x3010;
    next.addr += 2;
    access(next);
    try t.expectEqual(1, list[0].count);
}
