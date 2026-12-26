// stops and steps the two cpus
const debug = @import("../debug.zig");
const trace = @import("trace.zig");
const breaks = @import("breaks.zig");
const Cpu = trace.Cpu;

pub const Reason = enum(u8) { none, user, step, breakpoint, watchpoint, alert };
// why the last frame ended early, the host pauses and sets it back to none
pub var stopped: Reason = .none;
// the same, kept until the console runs again
pub var why: Reason = .none;

pub const Step = enum(u8) { into, over, out, to, vint, hint, line };
const Goal = union(enum) {
    none,
    into,
    over: struct { depth: u32, lo: u32 = 1, hi: u32 = 0 }, // lo to hi is the loop to get out of
    out: u32, // depth of the calls to go under
    to: u32,
    vector: u8,
    line: u16,
};
var goal: Goal = .none;
var goal_cpu: Cpu = .m68k;
pub var by: Cpu = .m68k; // who stopped
// when each cpu was last stopped, its breakpoints are not checked again at that time
var held: [2]u64 = @splat(0);

pub fn wants() debug.Want {
    const busy = goal != .none;
    return .{ .exec = busy and goal_cpu == .m68k, .z80 = busy and goal_cpu == .z80 };
}

// asks both cpus to stop before their next instruction
pub fn stop(reason: Reason) void {
    _ = stopBy(.m68k, reason);
}

pub fn stopBy(cpu: Cpu, reason: Reason) bool {
    stopped = reason;
    why = reason;
    by = cpu;
    goal = .none;
    debug.want.exec = true;
    if (cpu == .z80) debug.want.z80 = true;
    return true;
}

// the host calls it while the console is paused
pub fn hold() void {
    goal = .none;
    held = .{ debug.md.clock, debug.md.sub.clock };
}

// what to do before the next stop, the host then lets the console run
pub fn go(cpu: Cpu, step: Step, addr: u32) void {
    hold();
    why = .none;
    const t = trace.follow(cpu);
    goal_cpu = cpu;
    goal = switch (step) {
        .into => .into,
        .over => over(cpu, t),
        .out => .{ .out = t.n },
        .to => .{ .to = addr },
        .vint => .{ .vector = if (cpu == .m68k) 30 else trace.z80_int },
        .hint => .{ .vector = 28 },
        .line => .{ .line = debug.md.vdp.vcounter },
    };
    debug.update();
}

// calls, traps and interrupts end when the stack is back, dbcc djnz ldir... when pc leaves the loop
fn over(cpu: Cpu, t: *const trace.Track) Goal {
    const pc = t.last.pc;
    var lo = pc;
    if (cpu == .m68k) {
        const op = debug.md.cpu.ird;
        if (op & 0xf0f8 != 0x50c8) return .{ .over = .{ .depth = t.n } };
        lo = pc +% 2 +% @as(u32, @bitCast(@as(i32, @as(i16, @bitCast(debug.md.cpu.irc))))) & 0xffffff;
    } else {
        const arg = trace.byte(@truncate(pc + 1));
        switch (trace.byte(@truncate(pc))) {
            0x10 => lo = pc +% 2 +% @as(u32, @bitCast(@as(i32, @as(i8, @bitCast(arg))))) & 0xffff,
            0xed => if (arg & 0xf4 != 0xb0) return .{ .over = .{ .depth = t.n } },
            else => return .{ .over = .{ .depth = t.n } },
        }
    }
    return .{ .over = .{ .depth = t.n, .lo = lo, .hi = pc } };
}

fn reached(cpu: Cpu, t: *const trace.Track, starts: bool) bool {
    if (goal_cpu != cpu) return false;
    const pc = t.last.pc;
    return switch (goal) {
        .none => false,
        .into => starts,
        .over => |g| starts and t.n <= g.depth and (pc < g.lo or pc > g.hi),
        // a return that matches no known call leaves a function entered before the calls were followed
        .out => |depth| t.left == .unknown and t.n == 1 or t.left != .no and t.n < depth,
        .to => |a| starts and pc == a,
        .vector => |v| t.entered == v,
        .line => |l| starts and debug.md.vdp.vcounter != l,
    };
}

fn check(cpu: Cpu, clock: u64) bool {
    const t = trace.follow(cpu);
    const last = held[@backingInt(cpu)];
    held[@backingInt(cpu)] = 0;
    if (clock == last) return false;
    const starts = trace.starts(cpu);
    const reason: Reason = if (starts and breaks.exec(cpu, t.last.pc)) .breakpoint else if (reached(cpu, t, starts)) .step else return false;
    return stopBy(cpu, reason);
}

pub fn exec() bool {
    if (stopped == .none and !check(.m68k, debug.md.clock)) return false;
    held[0] = debug.md.clock;
    return true;
}

// the 68000 still ends its instruction, so when both go on the z80 is late by at most that long
// it catches up before the next access: only what it reads or shares in this gap can be skewed
pub fn execZ80() bool {
    const sub = &debug.md.sub;
    // when the 68000 stopped, the z80 still has to reach the same time
    if (!(stopped != .none and by == .z80) and !check(.z80, sub.clock)) return false;
    held[1] = sub.clock;
    return true;
}

// tests on a small console

const std = @import("std");
const Md = @import("../md.zig").Md;
const expectEqual = std.testing.expectEqual;
var test_md: Md = undefined;
var test_rom: [0x400]u8 = undefined;

fn testStart(words: []const struct { u32, []const u16 }) void {
    @memset(&test_rom, 0);
    for (words) |part| for (part[1], 0..) |w, i| std.mem.writeInt(u16, test_rom[part[0] + i * 2 ..][0..2], w, .big);
    test_md.init(&test_rom, .{});
    debug.md = &test_md;
    trace.tracks = @splat(.{});
    breaks.n = 0;
    hold();
    debug.update();
}

const test_program = .{
    .{ 0, &.{ 0x00ff, 0xff00, 0, 0x200 } },
    .{ 0x70, &.{ 0, 0x300, 0, 0x300, 0, 0x300 } }, // vectors 28 to 30
    .{ 0x200, &.{
        0x6100, 0x003e, // bsr $240
        0x7001, // moveq #1,d0
        0x33fc, 0x1234, 0x00ff, 0x0010, // move.w #$1234,$ff0010
        0x5241, // $20e: addq #1,d1
        0x60fc, // bra $20e
    } },
    .{ 0x240, &.{
        0x2f00, // move.l d0,-(sp)
        0x6100, 0x000c, // bsr $250
        0x201f, // move.l (sp)+,d0
        0x4e75, // rts
    } },
    .{ 0x250, &.{
        0x7405, // moveq #5,d2
        0x51ca, 0xfffe, // dbf d2,*
        0x4e75,
    } },
    .{ 0x300, &.{0x4e73} }, // rte
};

// lets the console run to the next stop
fn testRun() !Reason {
    for (0..100) |_| {
        test_md.runFrame();
        if (stopped == .none) continue;
        defer stopped = .none;
        return stopped;
    }
    return error.NeverStopped;
}

fn testStep(cpu: Cpu, step: Step, addr: u32) !u32 {
    go(cpu, step, addr);
    try expectEqual(Reason.step, try testRun());
    return if (cpu == .m68k) test_md.cpu.pc - 4 else test_md.sub.cpu.pc;
}

test "step into, over and out" {
    testStart(&test_program);
    try expectEqual(0x204, try testStep(.m68k, .over, 0));
    testStart(&test_program);
    try expectEqual(0x240, try testStep(.m68k, .into, 0));
    try expectEqual(0x242, try testStep(.m68k, .over, 0));
    try expectEqual(0x250, try testStep(.m68k, .into, 0));
    try expectEqual(3, trace.tracks[0].n);
    try expectEqual(0x242, trace.tracks[0].frames[2].from);
    try expectEqual(0x252, try testStep(.m68k, .into, 0));
    try expectEqual(0x252, try testStep(.m68k, .into, 0));
    try expectEqual(0x256, try testStep(.m68k, .over, 0));
    try expectEqual(0x246, try testStep(.m68k, .out, 0));
    try expectEqual(0x204, try testStep(.m68k, .out, 0));
    try expectEqual(0x20e, try testStep(.m68k, .to, 0x20e));
}

test "step out of a function entered before the calls were followed" {
    testStart(&test_program);
    for (0..4) |_| test_md.cpu.step(&test_md);
    try expectEqual(0x252, test_md.cpu.pc - 4);
    try expectEqual(0x246, try testStep(.m68k, .out, 0));
}

test "a function that drops its return address" {
    testStart(&.{
        .{ 0, &.{ 0x00ff, 0xff00, 0, 0x200 } },
        .{ 0x200, &.{ 0x6100, 0x000e, 0x7001, 0x60fe } }, // bsr $210, moveq, bra *
        .{ 0x210, &.{ 0x6100, 0x000e, 0x7002, 0x4e75 } }, // bsr $220, moveq, rts
        .{ 0x220, &.{ 0x588f, 0x4e75 } }, // addq.l #4,sp, rts goes back to $204
    });
    try expectEqual(0x210, try testStep(.m68k, .into, 0));
    try expectEqual(0x220, try testStep(.m68k, .into, 0));
    try expectEqual(0x204, try testStep(.m68k, .out, 0));
    try expectEqual(1, trace.tracks[0].n);
}

test "interrupts: run to one, and step over an instruction it hits" {
    testStart(&test_program);
    _ = try testStep(.m68k, .to, 0x20e);
    test_md.vdp.regs[1] = 0x20;
    test_md.cpu.sr = 0x2000;
    try expectEqual(0x300, try testStep(.m68k, .vint, 0));
    try expectEqual(0x100, test_md.vdp.vcounter & 0x100 | 0x100);
    try expectEqual(30, trace.tracks[0].frames[1].vec);
    // over a whole frame no step ever lands in the handler
    _ = try testStep(.m68k, .out, 0);
    const frame = test_md.vdp.frame;
    while (test_md.vdp.frame < frame + 2) if (try testStep(.m68k, .over, 0) >= 0x300) return error.InHandler;
    const line = test_md.vdp.vcounter;
    _ = try testStep(.m68k, .line, 0);
    try expectEqual(line + 1, test_md.vdp.vcounter);
}

test "breakpoints: resume, condition, count, log only" {
    testStart(&test_program);
    _ = breaks.add(.{ .lo = 0x20e, .hi = 0x20e });
    try expectEqual(Reason.breakpoint, try testRun());
    try expectEqual(0x20e, test_md.cpu.pc - 4);
    try expectEqual(0, test_md.cpu.d[1]);
    for (1..5) |i| {
        try expectEqual(Reason.breakpoint, try testRun());
        try expectEqual(i, test_md.cpu.d[1]);
    }
    try expectEqual(5, breaks.list[0].hits);
    breaks.list[0].stops = false;
    test_md.runFrame();
    try expectEqual(Reason.none, stopped);
    try std.testing.expect(breaks.list[0].hits > 1000);
}

test "a write watch sees a word that covers its odd byte, and nothing sees opcode fetches" {
    testStart(&test_program);
    _ = breaks.add(.{ .lo = 0x200, .hi = 0x3ff, .kind = 2 });
    _ = breaks.add(.{ .lo = 0xe00011, .hi = 0xe00011, .kind = 4 });
    try expectEqual(Reason.watchpoint, try testRun());
    try expectEqual(0x20e, test_md.cpu.pc - 4);
    var buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings("Breakpoint 2, 68000 wrote $1234 to $FF0010, pc $0206", breaks.last.text(&buf));
    breaks.list[1].on = false;
    test_md.runFrame();
    try expectEqual(0, breaks.list[0].hits);
}

test "watches name the instruction, not what runs when the write arrives" {
    testStart(&.{
        .{ 0, &.{ 0x00ff, 0xff00, 0, 0x200 } },
        .{ 0x200, &.{ 0x33fc, 0x8104, 0x00c0, 4 } }, // move.w #$8104,$c00004
        .{ 0x208, &.{ 0x23fc, 0xc002, 0, 0x00c0, 4 } }, // move.l #$c0020000,$c00004
        .{ 0x212, &.{ 0x33fc, 0x0eee, 0x00c0, 0 } }, // move.w #$eee,$c00000
        .{ 0x21a, &.{ 0x13fc, 0x003e, 0x00a0, 2, 0x60fe } }, // move.b #$3e,$a00002, bra *
    });
    _ = breaks.add(.{ .space = .cram, .lo = 2, .hi = 3, .kind = 4 });
    _ = breaks.add(.{ .space = .z80, .lo = 2, .hi = 2, .kind = 4 });
    try expectEqual(Reason.watchpoint, try testRun());
    try expectEqual(0x21a, breaks.last.pc);
    // the vdp runs later than the 68000
    try expectEqual(Reason.watchpoint, try testRun());
    try expectEqual(0x212, breaks.last.pc);
}

test "a stack that starts at 0" {
    testStart(&.{
        .{ 0, &.{ 0, 0, 0, 0x200 } },
        .{ 0x200, &.{ 0x6100, 0x000e, 0x7001, 0x60fe } }, // bsr $210, moveq, bra *
        .{ 0x210, &.{ 0x7002, 0x4e75 } }, // moveq, rts
    });
    try expectEqual(0x204, try testStep(.m68k, .over, 0));
    try expectEqual(1, trace.tracks[0].n);
}

test "stops change nothing for the console" {
    testStart(&test_program);
    for (0..3) |_| test_md.runFrame();
    const clock = test_md.clock;
    const cpu = test_md.cpu;
    testStart(&test_program);
    _ = breaks.add(.{ .lo = 0x210, .hi = 0x210 });
    while (test_md.vdp.frame < 3) {
        test_md.runFrame();
        stopped = .none;
    }
    try expectEqual(clock, test_md.clock);
    try expectEqual(cpu.d, test_md.cpu.d);
    try expectEqual(cpu.pc, test_md.cpu.pc);
}

test "z80 steps" {
    testStart(&test_program);
    const code = [_]u8{
        0x31, 0x00, 0x20, // ld sp,$2000
        0x06, 0x03, // 3: ld b,3
        0x10, 0xfe, // 5: djnz 5
        0xcd, 0x10, 0x00, // 7: call $10
        0xed, 0xb0, // $a: ldir
        0x18, 0xfe, // $c: jr $c
    };
    @memcpy(test_md.sub.ram[0..code.len], &code);
    @memcpy(test_md.sub.ram[0x10..0x12], &[_]u8{ 0x04, 0xc9 }); // inc b, ret
    test_md.sub.reset = false;
    test_md.sub.cpu.r = .{ 0, 5, 0, 0x40, 0, 0x50, 0, 0, 0, 0, 0, 0 };
    try expectEqual(3, try testStep(.z80, .into, 0));
    try expectEqual(5, try testStep(.z80, .into, 0));
    try expectEqual(7, try testStep(.z80, .over, 0));
    try expectEqual(0x10, try testStep(.z80, .into, 0));
    try expectEqual(0xa, try testStep(.z80, .out, 0));
    try expectEqual(0xa, try testStep(.z80, .into, 0));
    try expectEqual(0xc, try testStep(.z80, .over, 0));
    _ = breaks.add(.{ .space = .z80, .lo = 0xc, .hi = 0xc });
    try expectEqual(Reason.breakpoint, try testRun());
    try expectEqual(1, breaks.list[0].hits);
}
