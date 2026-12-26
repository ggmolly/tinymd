// what the cpus did: instruction history, call stack and time spent per function
const std = @import("std");
const debug = @import("../debug.zig");
const expr = @import("expr.zig");

pub const Cpu = enum(u8) { m68k, z80 };

// what the panels show, so what has to be followed
pub var show: packed struct { history: bool = false, calls: bool = false, profile: bool = false } = .{};

pub fn wants() debug.Want {
    // calls made while nothing followed a cpu are unknown, its stack is guessed again
    if (!debug.want.exec) tracks[0].live = false;
    if (!debug.want.z80) tracks[1].live = false;
    return .{ .exec = show.history or show.calls or show.profile, .z80 = show.history or show.calls };
}

pub fn word(a: u32) u16 {
    return @truncate(expr.peek(a, 2) orelse 0);
}

pub fn byte(a: u16) u8 {
    return expr.peekZ80(a) orelse 0;
}

// call stack

pub const z80_int = 1;
const interrupts = 24; // first 68000 vector of the interrupts

const Frame = struct {
    sp: u32, // where its return address is
    super: bool,
    vec: u8, // exception vector, 0 for a call
    from: u32, // the instruction that called, or that an exception hit
    entry: u32,
    func: *Func,
    outer: bool, // not called by itself, for the total time
    start: u64, // later by the length of each interrupt that came since
};

const State = struct {
    pc: u32,
    sp: u32,
    super: bool = false, // each mode has its stack
    clock: u64,
    kind: enum { other, call, ret } = .other, // what the instruction at pc is
};

pub var tracks: [2]Track = @splat(.{});

pub const Track = struct {
    frames: [256]Frame = undefined, // the first is the code nothing called
    n: u32 = 0,
    live: bool = false,
    last: State = undefined,
    vec: u8 = 0, // the exception that hits during this instruction
    entered: u8 = 0, // the one that hit during the last instruction
    left: enum { no, known, unknown } = .no, // the last instruction returned from a call

    // before each instruction, looks at what the previous one did to the stack
    fn step(t: *Track, now: State) void {
        if (!t.live) return t.begin(now);
        if (now.clock == t.last.clock) return;
        const last = t.last;
        const profile = show.profile and t == &tracks[0];
        if (profile) {
            const time = now.clock -| last.clock;
            t.top().func.now.own += time;
            for (ranges[0..ranges_n]) |*r| {
                const in = last.pc >= r.lo and last.pc <= r.hi;
                if (in) {
                    r.time += time;
                    r.steps += 1;
                    r.entries += @intFromBool(!r.inside);
                }
                r.inside = in;
            }
        }
        t.last = now;
        t.entered = t.vec;
        t.vec = 0;

        const depth = t.n;
        const returned = last.kind == .ret and t.entered == 0 and (now.sp != last.sp or now.super != last.super);
        if (returned and now.super != last.super) t.drop(last.super, last.sp + 1, now.clock);
        t.drop(now.super, now.sp, now.clock);
        t.left = if (!returned) .no else if (t.n < depth) .known else .unknown;
        const called = last.kind == .call and now.sp == last.sp -% @as(u32, if (t == &tracks[0]) 4 else 2);
        if (called or t.entered != 0) {
            t.push(.{ .pc = now.pc, .sp = now.sp, .super = now.super, .clock = now.clock }, t.entered, last.pc);
            t.top().func.now.calls += 1;
        }
        if (profile and debug.md.vdp.frame != profiled) t.endFrame(now.clock);
    }

    fn begin(t: *Track, now: State) void {
        t.* = .{ .last = now, .live = true };
        const main = t == &tracks[0];
        const entry = if (main) @as(u32, word(4)) << 16 | word(6) else 0;
        if (main) clearProfile();
        t.push(.{ .pc = entry, .sp = std.math.maxInt(u32), .clock = now.clock }, 0, entry);
        if (main) t.guess(now);
    }

    // the calls still open are the words of the stack that follow a call instruction
    fn guess(t: *Track, now: State) void {
        var sp = now.sp +% 0x400;
        while (sp != now.sp) {
            sp -%= 2;
            const ret = (@as(u32, word(sp)) << 16 | word(sp +% 2)) & 0xffffff;
            if (sp & 0xffffff < now.sp & 0xffffff or ret & 1 != 0) continue;
            for ([_]u32{ 2, 4, 6 }) |len| {
                var buf: [96]u8 = undefined;
                const ins = debug.dis68k.decode(word, ret -| len, &buf);
                if (ins.flow != .call or ins.len != len or ret < len) continue;
                t.push(.{ .pc = ins.target orelse 0, .sp = sp, .super = now.super, .clock = now.clock }, 0, ret - len);
                break;
            }
        }
    }

    fn top(t: *Track) *Frame {
        return &t.frames[t.n - 1];
    }

    fn push(t: *Track, at: State, vec: u8, from: u32) void {
        if (t.n == t.frames.len) {
            // endless recursion: forget the oldest call
            t.frames[1].func.open -= 1;
            std.mem.copyForwards(Frame, t.frames[1 .. t.n - 1], t.frames[2..t.n]);
            t.n -= 1;
        }
        const func = if (t == &tracks[0]) funcOf(at.pc) else &others;
        t.frames[t.n] = .{ .sp = at.sp, .super = at.super, .vec = vec, .from = from, .entry = at.pc, .func = func, .outer = func.open == 0, .start = at.clock };
        func.open += 1;
        t.n += 1;
    }

    // a frame ends when the stack is above its return address, whatever the way it got there
    fn drop(t: *Track, super: bool, sp: u32, clock: u64) void {
        // a stack that starts at 0 goes on from the top of memory
        const sign: u5 = if (t == &tracks[0]) 31 else 15;
        while (t.n > 1 and t.top().super == super and (t.top().sp -% sp) >> sign & 1 != 0) {
            const f = t.top();
            const time = clock -| f.start;
            f.func.open -= 1;
            if (f.outer) f.func.now.total += time;
            t.n -= 1;
            if (f.vec >= interrupts) for (t.frames[0..t.n]) |*g| {
                g.start += time;
            };
        }
    }

    // charges the time of the frame to the functions still open
    fn endFrame(t: *Track, clock: u64) void {
        var away: u64 = 0;
        var i = t.n;
        while (i > 0) {
            i -= 1;
            const f = &t.frames[i];
            const time = clock -| f.start -| away;
            if (f.outer) f.func.now.total += time;
            if (f.vec >= interrupts) away += time;
            f.start = clock;
        }
        profiled = debug.md.vdp.frame;
        profile_frames += 1;
        for (&funcs) |*f| f.roll();
        others.roll();
    }
};

// brings the stack of a cpu up to date
pub fn follow(cpu: Cpu) *Track {
    const t = &tracks[@backingInt(cpu)];
    t.step(switch (cpu) {
        .m68k => blk: {
            const c = &debug.md.cpu;
            const op = c.ird;
            break :blk .{
                .pc = c.pc -% 4 & 0xffffff,
                .sp = c.a[7],
                .super = c.sr & 0x2000 != 0,
                .clock = debug.md.clock,
                .kind = if (op >> 8 == 0x61 or op & 0xffc0 == 0x4e80) .call else if (op == 0x4e73 or op == 0x4e75 or op == 0x4e77) .ret else .other,
            };
        },
        .z80 => blk: {
            const c = &debug.md.sub.cpu;
            const op = byte(c.pc);
            break :blk .{
                .pc = c.pc,
                .sp = c.sp,
                .clock = debug.md.sub.clock,
                .kind = if (op == 0xcd or op & 0xc7 == 0xc4 or op & 0xc7 == 0xc7)
                    .call
                else if (op == 0xc9 or op & 0xc7 == 0xc0 or op == 0xed and byte(c.pc +% 1) & 0xc7 == 0x45) .ret else .other,
            };
        },
    });
    if (cpu == .z80 and z80Irq()) t.vec = z80_int;
    return t;
}

fn z80Irq() bool {
    const sub = &debug.md.sub;
    return !sub.cpu.ei and sub.cpu.iff1 and debug.md.vdp.z80Int(sub.clock);
}

// false when the cpu waits or is about to take an interrupt, the instruction at pc runs after it
pub fn starts(cpu: Cpu) bool {
    const c = &debug.md.cpu;
    return switch (cpu) {
        .m68k => c.state == .run and !c.trace and c.ipl <= (c.sr >> 8 & 7),
        .z80 => !debug.md.sub.cpu.halted and !z80Irq(),
    };
}

pub fn exception(vec: u8) void {
    tracks[0].vec = vec;
}

// profiler of the 68000, in master clocks

pub const Time = struct { calls: u64 = 0, own: u64 = 0, total: u64 = 0 };
pub const Func = struct {
    addr: u32 = 0,
    used: bool = false,
    open: u32 = 0, // calls of it on the stack
    now: Time = .{},
    last: Time = .{}, // the last whole frame
    sum: Time = .{}, // every whole frame

    fn roll(f: *Func) void {
        if (!f.used) return;
        f.last = f.now;
        inline for (.{ "calls", "own", "total" }) |k| @field(f.sum, k) += @field(f.now, k);
        f.now = .{};
    }
};

pub var funcs: [1024]Func = @splat(.{}); // hash table by address
pub var others: Func = .{ .used = true }; // when it is full
// time spent between two addresses whatever called them, for code no call enters (run from ram)
pub const Range = struct { lo: u32, hi: u32, time: u64 = 0, steps: u64 = 0, entries: u64 = 0, inside: bool = false };
pub var ranges: [64]Range = undefined;
pub var ranges_n: u32 = 0;
pub var profile_frames: u64 = 0;
var profiled: u32 = 0;

fn funcOf(addr: u32) *Func {
    const h = addr *% 0x9e3779b1 >> 22;
    for (0..64) |i| {
        const f = &funcs[(h + i) % funcs.len];
        if (!f.used) f.* = .{ .addr = addr, .used = true };
        if (f.addr == addr) return f;
    }
    return &others;
}

// the stack is guessed again too, its frames point to the functions
pub fn restartProfile() void {
    tracks[0].live = false;
}

fn clearProfile() void {
    @memset(&funcs, .{});
    others = .{ .used = true };
    for (ranges[0..ranges_n]) |*r| r.* = .{ .lo = r.lo, .hi = r.hi };
    profile_frames = 0;
    profiled = debug.md.vdp.frame;
}

// history

pub const M68kStep = struct { pc: u32, sr: u16, code: [5]u16, d: [8]u32, a: [8]u32 };
pub const Z80Step = struct { pc: u16, sp: u16, code: [4]u8, r: [12]u8 };

fn Ring(T: type) type {
    return struct {
        items: [4096]T = undefined,
        n: u32 = 0, // since the start

        fn add(r: *@This()) *T {
            defer r.n +%= 1;
            return &r.items[r.n % r.items.len];
        }
        pub fn len(r: *const @This()) u32 {
            return @min(r.n, r.items.len);
        }
        // 0 is the oldest
        pub fn at(r: *const @This(), i: u32) *const T {
            return &r.items[(r.n - r.len() + i) % r.items.len];
        }
    };
}

pub var m68k: Ring(M68kStep) = .{};
pub var z80: Ring(Z80Step) = .{};

pub fn exec() void {
    if (!show.history or !starts(.m68k)) return;
    const c = &debug.md.cpu;
    const pc = c.pc -% 4 & 0xffffff;
    m68k.add().* = .{ .pc = pc, .sr = c.sr, .d = c.d, .a = c.a, .code = .{ c.ird, c.irc, word(pc +% 4), word(pc +% 6), word(pc +% 8) } };
}

pub fn execZ80() void {
    if (!show.history or !starts(.z80)) return;
    const c = &debug.md.sub.cpu;
    z80.add().* = .{ .pc = c.pc, .sp = c.sp, .r = c.r, .code = .{ byte(c.pc), byte(c.pc +% 1), byte(c.pc +% 2), byte(c.pc +% 3) } };
}

// a block of up to 16 instructions run several times in a row is listed once
// then a row with `repeats` stands for the `len` lines above it
pub const Row = struct { step: u16, repeats: u16 = 0, len: u8 = 0 };

pub fn fold(ring: anytype, rows: []Row) usize {
    const n = ring.len();
    var out: usize = 0;
    var i: u32 = 0;
    while (i < n) {
        var len: u32 = 1;
        const times = while (len <= 16) : (len += 1) {
            var k: u32 = 0;
            while (i + k + len < n and ring.at(i + k).pc == ring.at(i + k + len).pc) k += 1;
            if (k >= 2 * len) break k / len;
        } else 0;
        if (times == 0) len = 1;
        for (0..len) |k| rows[out + k] = .{ .step = @intCast(i + k) };
        out += len;
        if (times != 0) {
            rows[out] = .{ .step = @intCast(i), .repeats = @intCast(times), .len = @intCast(len) };
            out += 1;
        }
        i += len * (times + 1);
    }
    return out;
}

var code: []const u8 = &.{}; // the bytes of the instruction being decoded, it may have changed since
var code_at: u32 = 0;

fn codeByte(a: u16) u8 {
    const i = a -% @as(u16, @truncate(code_at));
    return if (i < code.len) code[i] else 0;
}

fn codeWord(a: u32) u16 {
    const i = (a -% code_at) / 2;
    return if (i < 5) std.mem.bytesAsSlice(u16, code)[i] else 0;
}

// the instruction of a step, 0 is the oldest
pub fn text(cpu: Cpu, i: u32, buf: *[96]u8) []const u8 {
    if (cpu == .m68k) {
        const s = m68k.at(i);
        code = std.mem.asBytes(&s.code);
        code_at = s.pc;
        return debug.dis68k.decode(codeWord, s.pc, buf).text;
    }
    const s = z80.at(i);
    code = &s.code;
    code_at = s.pc;
    return debug.disz80.decode(codeByte, s.pc, buf).text;
}

const z80_names = [_][]const u8{ "BC", "DE", "HL", "AF", "IX", "IY" };

// the registers a step changed
pub fn changes(cpu: Cpu, i: u32, w: *std.Io.Writer) void {
    if (cpu == .m68k) {
        const s = m68k.at(i);
        const more = i + 1 < m68k.len();
        const d, const a = if (more) .{ &m68k.at(i + 1).d, &m68k.at(i + 1).a } else .{ &debug.md.cpu.d, &debug.md.cpu.a };
        for (s.d, d, 0..) |old, new, r| if (old != new) w.print("D{d}={X:0>8} ", .{ r, new }) catch {};
        for (s.a, a, 0..) |old, new, r| if (old != new) w.print("A{d}={X:0>8} ", .{ r, new }) catch {};
        return;
    }
    const s = z80.at(i);
    const new = if (i + 1 < z80.len()) &z80.at(i + 1).r else &debug.md.sub.cpu.r;
    for (z80_names, 0..) |name, r| {
        const k = r * 2;
        if (s.r[k] == new[k] and s.r[k + 1] == new[k + 1]) continue;
        // a comes after the flags
        const hi, const lo = if (r == 3) .{ new[7], new[6] } else .{ new[k], new[k + 1] };
        w.print("{s}={X:0>2}{X:0>2} ", .{ name, hi, lo }) catch {};
    }
}

// a step with every register, on one line
pub fn print(cpu: Cpu, i: u32, w: *std.Io.Writer) !void {
    var buf: [96]u8 = undefined;
    const ins = text(cpu, i, &buf);
    if (cpu == .m68k) {
        const s = m68k.at(i);
        try w.print("{X:0>6}  {s:<36}", .{ s.pc, ins });
        for (s.d, 0..) |v, r| try w.print(" D{d}={X:0>8}", .{ r, v });
        for (s.a, 0..) |v, r| try w.print(" A{d}={X:0>8}", .{ r, v });
        return w.print(" SR={X:0>4}\n", .{s.sr});
    }
    const s = z80.at(i);
    try w.print("{X:0>4}  {s:<24}", .{ s.pc, ins });
    for (z80_names, 0..) |name, r| {
        const hi, const lo = if (r == 3) .{ s.r[7], s.r[6] } else .{ s.r[r * 2], s.r[r * 2 + 1] };
        try w.print(" {s}={X:0>2}{X:0>2}", .{ name, hi, lo });
    }
    try w.print(" SP={X:0>4}\n", .{s.sp});
}

// `name+$12`, or the address when no symbol is close, ends with a 0
pub fn nameOf(cpu: Cpu, addr: u32, out: []u8) void {
    var w: std.Io.Writer = .fixed(out[0 .. out.len - 1]);
    const s = if (cpu == .m68k) debug.symbols.nameOf(addr) else null;
    (if (s) |n| (if (n.offset == 0) w.writeAll(n.text) else w.print("{s}+${X}", .{ n.text, n.offset })) else if (cpu == .z80) w.print("${X:0>4}", .{addr}) else w.print("${X:0>6}", .{addr})) catch {};
    out[w.end] = 0;
}

// what an exception vector is for, nothing for a call
pub fn cause(cpu: Cpu, vec: u8, w: *std.Io.Writer) !void {
    if (vec == 0) return;
    if (cpu == .z80) return w.writeAll("interrupt");
    return switch (vec) {
        24...31 => w.print("interrupt {d}", .{vec - 24}),
        32...47 => w.print("trap {d}", .{vec - 32}),
        2...11 => w.writeAll(([_][]const u8{ "bus error", "address error", "illegal instruction", "division by zero", "chk", "trapv", "privilege violation", "trace", "line A", "line F" })[vec - 2]),
        else => w.print("exception {d}", .{vec}),
    };
}

test "a range counts the time of code in ram that nothing called" {
    const gpa = std.testing.allocator;
    const md = try gpa.create(@import("../md.zig").Md);
    defer gpa.destroy(md);
    var rom: [0x400]u8 = @splat(0);
    rom[0..8].* = .{ 0, 0xff, 0xff, 0, 0, 0, 2, 0 };
    rom[0x200..0x206].* = .{ 0x4e, 0xf9, 0, 0xff, 1, 0 }; // jmp $ff0100
    md.init(&rom, .{});
    md.ram[0x100..0x104].* = .{ 0x52, 0x40, 0x60, 0xfc }; // addq #1,d0, bra $ff0100
    debug.md = md;
    debug.breaks.n = 0;
    debug.run.hold();
    tracks = @splat(.{});
    ranges[0..2].* = .{ .{ .lo = 0x200, .hi = 0x205 }, .{ .lo = 0xff0100, .hi = 0xff0103 } };
    ranges_n = 2;
    show = .{ .profile = true };
    defer {
        show = .{};
        ranges_n = 0;
        debug.update();
    }
    debug.update();
    const start = md.clock;
    for (0..2) |_| md.runFrame();
    _ = follow(.m68k);
    try std.testing.expectEqual(1, ranges[1].entries);
    try std.testing.expect(ranges[1].steps > 1000);
    try std.testing.expectEqual(md.clock - start, ranges[0].time + ranges[1].time);
}
