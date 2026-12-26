// the console of the session: loads, restores, runs and measures it
const std = @import("std");
const core = @import("md");
const main = @import("main.zig");
const look = @import("look.zig");
const debug = core.debug;
const breaks = debug.breaks;
const trace = debug.trace;
const log = debug.log;
const Reply = main.Reply;
const Error = main.Error;
const Expr = main.Expr;

pub var io: std.Io = undefined;
pub var gpa = std.heap.page_allocator; // for roms and whole consoles, all of them big

pub var md: core.Md = undefined;
pub var loaded = false;
pub var mid = false; // stopped inside a frame

const max_file = 32 << 20;
var file: []u8 = &.{}; // holds the rom, after a header when it is an smd
var rom: []const u8 = &.{};
var cfg: core.Config = .{};

const Slot = struct {
    name: [32]u8,
    len: u8,
    mid: bool,
    md: *core.Md,

    fn text(s: *const Slot) []const u8 {
        return s.name[0..s.len];
    }
};
var slots: [16]Slot = undefined;
var slots_n: usize = 0;

pub fn need(r: *Reply) Error!void {
    if (!loaded) return r.fail("no ROM loaded: call load first", .{});
}

pub fn where(r: *Reply) Error!void {
    try r.print("at frame={d} line={d} mclk={d} hash={x:0>16}\n", .{ md.vdp.frame, md.vdp.vcounter, md.clock, hash() });
}

// a state holds pointers, so only what the game can see is hashed
pub fn hash() u64 {
    var h = std.hash.Fnv1a_64.init();
    inline for (.{
        &md.ram,   &md.sub.ram, &md.vdp.vram, &md.vdp.cram, &md.vdp.vsram, &md.vdp.regs,
        &md.cpu.d, &md.cpu.a,   &md.cpu.pc,   &md.cpu.sr,   &md.clock,
    }) |part| h.update(std.mem.asBytes(part));
    return h.final();
}

pub fn save(r: *Reply, path: []const u8, bytes: []const u8) Error!void {
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes }) catch |e| return r.fail("can't write {s}: {s}", .{ path, @errorName(e) });
}

fn read(r: *Reply, path: []const u8, a: std.mem.Allocator) Error![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(max_file + 1)) catch |e| r.fail("can't read {s}: {s}", .{ path, @errorName(e) });
}

fn power() void {
    md.init(rom, cfg);
    debug.md = &md;
    trace.show = .{ .history = true, .calls = true };
    log.on = true;
    log.started();
    restored(false);
}

// time jumped: what the debugger followed is no longer the past of this console
fn restored(m: bool) void {
    trace.tracks = @splat(.{});
    trace.m68k.n = 0;
    trace.z80.n = 0;
    log.clear();
    debug.run.hold();
    debug.update();
    mid = m;
}

pub const LoadArgs = struct { rom: []const u8, region: core.Region = .auto, pad6: bool = false, symbols: ?[]const u8 = null };

pub fn load(a: LoadArgs, r: *Reply) Error!void {
    const new = try read(r, a.rom, gpa);
    forget();
    gpa.free(file);
    file = new;
    rom = core.smd.decode(file);
    cfg = .{ .region = a.region, .ports = @splat(if (a.pad6) .pad6 else .pad3) };
    power();
    loaded = true;

    debug.symbols.clear();
    var named = true;
    if (a.symbols) |path| {
        const text: []u8 = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 28)) catch &.{};
        defer gpa.free(text);
        named = debug.symbols.load(text);
    }

    try r.print("loaded \"{s}\" size=${X} {s} entry=${X:0>4}{X:0>4} sp=${X:0>4}{X:0>4} symbols={d}", .{
        if (rom.len < 0x180) "" else std.mem.trim(u8, rom[0x150..0x180], " \x00"), rom.len, if (md.pal) "pal" else "ntsc", trace.word(4), trace.word(6), trace.word(0), trace.word(2), debug.symbols.list.len,
    });
    if (!named) try r.print(" (no symbols in {s})", .{a.symbols.?});
    try r.print("\n", .{});
    try where(r);
}

pub const StateArgs = struct { action: enum { save, load, list, drop, reset }, name: ?[]const u8 = null, path: ?[]const u8 = null };

pub fn state(a: StateArgs, r: *Reply) Error!void {
    try need(r);
    switch (a.action) {
        .save, .load => {
            if ((a.name == null) == (a.path == null)) return r.fail("{t} needs either name or path", .{a.action});
            const saves = a.action == .save;
            if (a.name) |name| {
                if (saves) try keep(name, r) else {
                    const s = &slots[try known(name, r)];
                    _ = md.loadState(s.md.saveState());
                    restored(s.mid);
                }
            } else if (saves) try save(r, a.path.?, md.saveState()) else {
                if (!md.loadState(try read(r, a.path.?, r.arena))) return r.fail("{s} is not a state of this build of tinymd", .{a.path.?});
                restored(false);
            }
            try r.print("{s} {s}\n", .{ if (saves) "saved" else "loaded", a.name orelse a.path.? });
        },
        .list => {
            for (slots[0..slots_n]) |*s| try r.print("{s} frame={d} mclk={d}\n", .{ s.text(), s.md.vdp.frame, s.md.clock });
            if (slots_n == 0) try r.print("no states\n", .{});
            return;
        },
        .drop => {
            const name = a.name orelse return r.fail("drop needs name", .{});
            const i = try known(name, r);
            gpa.destroy(slots[i].md);
            slots_n -= 1;
            slots[i] = slots[slots_n];
            return r.print("dropped {s}\n", .{name});
        },
        .reset => {
            power();
            try r.print("reset\n", .{});
        },
    }
    try where(r);
}

fn find(name: []const u8) ?usize {
    for (slots[0..slots_n], 0..) |*s, i| if (std.mem.eql(u8, s.text(), name)) return i;
    return null;
}

const Names = struct {
    pub fn format(_: Names, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (slots[0..slots_n]) |*s| try w.print(" {s}", .{s.text()});
        if (slots_n == 0) try w.writeAll(" none");
    }
};

fn known(name: []const u8, r: *Reply) Error!usize {
    return find(name) orelse r.fail("no state named {s}, known:{f}", .{ name, Names{} });
}

fn keep(name: []const u8, r: *Reply) Error!void {
    if (name.len < 1 or name.len > 32) return r.fail("name must be 1 to 32 characters", .{});
    const i = find(name) orelse new: {
        if (slots_n == slots.len) return r.fail("16 slots are full, drop one", .{});
        const s = &slots[slots_n];
        s.md = try gpa.create(core.Md);
        s.len = @intCast(name.len);
        @memcpy(s.name[0..name.len], name);
        slots_n += 1;
        break :new slots_n - 1;
    };
    slots[i].md.* = md;
    slots[i].mid = mid;
}

fn forget() void {
    for (slots[0..slots_n]) |s| gpa.destroy(s.md);
    slots_n = 0;
}

// runs with the pad scripts until something stops the console, gives the reason
fn play(frames: u32, pad: []const u8, pad2: []const u8) debug.run.Reason {
    for (0..frames) |i| {
        md.input.pads[0] = core.port.macroAt(pad, @intCast(i)) orelse 0;
        md.input.pads[4] = core.port.macroAt(pad2, @intCast(i)) orelse 0;
        const frame = md.vdp.frame;
        md.runFrame();
        mid = md.vdp.frame == frame;
        if (debug.run.stopped != .none) break;
    }
    defer debug.run.stopped = .none;
    // forgets a step that was not reached, and lets the next run leave this address
    debug.run.hold();
    return debug.run.stopped;
}

const Watch = struct {
    mode: enum { r, w, rw },
    addr: Expr,
    end: ?Expr = null,
    space: debug.Space = .m68k,

    fn at(w: Watch, r: *Reply) Error!breaks.Break {
        const lo = try w.addr.get(r, "addr");
        return .{
            .space = w.space,
            .lo = lo,
            .hi = if (w.end) |e| try e.get(r, "end") else lo,
            .kind = switch (w.mode) {
                .r => 2,
                .w => 4,
                .rw => 6,
            },
        };
    }
};

pub const RunArgs = struct {
    frames: u32,
    cpu: trace.Cpu = .m68k,
    pc: ?Expr = null,
    watch: ?Watch = null,
    when: []const u8 = "",
    step: ?enum { into, over, out, vint, hint, line } = null,
    log: []const Watch = &.{},
    alert: bool = false,
    pad: []const u8 = "",
    pad2: []const u8 = "",
};

pub fn run(a: RunArgs, r: *Reply) Error!void {
    try need(r);
    if (a.frames < 1 or a.frames > 20000) return r.fail("frames must be 1 to 20000: run in several calls", .{});
    if (a.step != null and (a.pc != null or a.watch != null or a.when.len != 0)) return r.fail("step can't be combined with pc, watch or when", .{});
    if (a.log.len > 8) return r.fail("log takes 8 watches at most", .{});
    var cond: [64]u8 = @splat(0);
    if (a.when.len >= cond.len) return r.fail("when is limited to 63 characters", .{});
    @memcpy(cond[0..a.when.len], a.when);

    defer {
        breaks.n = 0;
        breaks.changed();
        log.pause = 0;
    }
    const code: debug.Space = if (a.cpu == .z80) .z80 else .m68k;
    if (a.pc) |pc| {
        const at = try pc.get(r, "pc");
        _ = breaks.add(.{ .space = code, .lo = at, .hi = at, .cond = cond });
    }
    if (a.watch) |w| {
        var b = try w.at(r);
        b.cond = cond;
        _ = breaks.add(b);
    }
    if (a.when.len != 0 and a.pc == null and a.watch == null) _ = breaks.add(.{ .space = code, .hi = if (a.cpu == .z80) 0xffff else 0xffffff, .cond = cond });
    for (a.log) |w| {
        var b = try w.at(r);
        b.stops = false;
        _ = breaks.add(b);
    }
    if (a.alert) log.pause = 0xfffe; // all but text
    if (a.step) |s| debug.run.go(a.cpu, std.meta.stringToEnum(debug.run.Step, @tagName(s)).?, 0);

    const frame = md.vdp.frame;
    const clock = md.clock;
    const logged = log.n;
    const reason = play(a.frames, a.pad, a.pad2);

    var buf: [96]u8 = undefined;
    switch (reason) {
        .none => {
            try r.print("stop=frames", .{});
            if (a.pc != null or a.watch != null or a.when.len != 0 or a.step != null or a.alert) try r.print(" (condition not met in {d} frames)", .{a.frames});
        },
        .breakpoint => try r.print("stop=breakpoint: {s}", .{breaks.last.text(&buf)}),
        .watchpoint => try r.print("stop=watch: {s}", .{breaks.last.text(&buf)}),
        .step => try r.print("stop=step", .{}),
        .alert => try r.print("stop=alert: {s}", .{log.describe(&log.list[(log.n - 1) % log.list.len], &buf)}),
        .user => unreachable,
    }
    const time = md.clock - clock;
    try r.print("\nran frames={d} mclk={d} cycles={d}\n", .{ md.vdp.frame - frame, time, time / 7 });
    try where(r);
    try look.cpuBlock(r, a.cpu == .z80 or reason != .none and debug.run.by == .z80);
    if (log.n == logged) return;
    try r.print("log +{d} (inspect what=log for all):\n", .{log.n - logged});
    const first = @max(logged, log.first());
    for (first..@min(first + 12, log.n)) |i| try look.logLine(r, i);
}

const Sort = enum { own, total, calls };

pub const ProfileArgs = struct {
    frames: u32,
    pad: []const u8 = "",
    pad2: []const u8 = "",
    top: u32 = 15,
    sort: Sort = .own,
    ranges: []const struct { lo: Expr, hi: Expr, split: u32 = 1 } = &.{},
};

pub fn profile(a: ProfileArgs, r: *Reply) Error!void {
    try need(r);
    if (a.frames < 1 or a.frames > 3600) return r.fail("frames must be 1 to 3600: profile in several calls", .{});
    if (a.top < 1 or a.top > 50) return r.fail("top must be 1 to 50", .{});
    defer {
        trace.show.profile = false;
        trace.ranges_n = 0;
        debug.update();
    }
    for (a.ranges) |g| {
        const lo = breaks.real(.m68k, try g.lo.get(r, "lo"));
        const hi = breaks.real(.m68k, try g.hi.get(r, "hi"));
        if (hi < lo) return r.fail("range hi is below lo", .{});
        if (g.split < 1 or g.split > 32) return r.fail("split must be 1 to 32", .{});
        const parts = @min(g.split, hi - lo + 1);
        if (trace.ranges_n + parts > trace.ranges.len) return r.fail("64 ranges at most, split less", .{});
        const size = (hi - lo + 1) / parts;
        for (0..parts) |i| {
            const start = lo + @as(u32, @intCast(i)) * size;
            trace.ranges[trace.ranges_n] = .{ .lo = start, .hi = if (i == parts - 1) hi else start + size - 1 };
            trace.ranges_n += 1;
        }
    }

    if (mid) {
        _ = play(1, "", "");
        try r.print("finished the open frame first\n", .{});
    }
    trace.show.profile = true;
    trace.restartProfile();
    debug.update();
    const clock = md.clock;
    const reason = play(a.frames, a.pad, a.pad2);
    _ = trace.follow(.m68k);
    const time = md.clock - clock;
    const frames = trace.profile_frames;
    if (reason != .none) try r.print("stopped by the game after {d} frames\n", .{frames});
    const lines: u32 = if (md.pal) 313 else 262;
    try r.print("profile frames={d} mclk={d} frame={d} cycles ({s})\n", .{ frames, time, lines * 3420 / 7, if (md.pal) "pal" else "ntsc" });
    try functions(a, r, time, @max(frames, 1));
    if (a.ranges.len != 0) try ranges(r, time, @max(frames, 1));
}

fn functions(a: ProfileArgs, r: *Reply, time: u64, frames: u64) Error!void {
    var list: [trace.funcs.len + 1]*const trace.Func = undefined;
    var n: usize = 0;
    for (&trace.funcs) |*f| if (f.sum.own | f.sum.total != 0) {
        list[n] = f;
        n += 1;
    };
    if (trace.others.sum.own | trace.others.sum.total != 0) {
        list[n] = &trace.others;
        n += 1;
    }
    std.mem.sortUnstable(*const trace.Func, list[0..n], a.sort, above);

    try r.print("functions by {t}, 68000 cycles per frame:\n   own%    own   total  calls  addr     name\n", .{a.sort});
    const shown = @min(n, a.top);
    for (list[0..shown]) |f| {
        try r.print("{d:>7.1}{d:>7}{d:>8}{d:>7.1}  ", .{ percent(f.sum.own, time), f.sum.own / frames / 7, f.sum.total / frames / 7, ratio(f.sum.calls, frames) });
        if (f == &trace.others) {
            try r.print("-        others\n", .{});
            continue;
        }
        var name: [64]u8 = undefined;
        trace.nameOf(.m68k, f.addr, &name);
        try r.print("${X:0>6}  {s}\n", .{ f.addr, std.mem.sliceTo(&name, 0) });
    }
    if (n == shown) return;
    var own: u64 = 0;
    for (list[shown..n]) |f| own += f.sum.own;
    try r.print("{d} more functions, {d:.1}% own\n", .{ n - shown, percent(own, time) });
}

fn above(by: Sort, a: *const trace.Func, b: *const trace.Func) bool {
    const x, const y = switch (by) {
        inline else => |k| .{ @field(a.sum, @tagName(k)), @field(b.sum, @tagName(k)) },
    };
    return if (x == y) a.addr < b.addr else x > y;
}

fn ranges(r: *Reply, time: u64, frames: u64) Error!void {
    try r.print("ranges:\n", .{});
    var empty: u32 = 0;
    for (trace.ranges[0..trace.ranges_n]) |g| {
        if (g.steps == 0) {
            empty += 1;
            continue;
        }
        try r.print("${X:0>6}-${X:0>6}  {d:.1}%  {d} cycles  {d} steps  {d:.1} entries per frame\n", .{
            g.lo, g.hi, percent(g.time, time), g.time / frames / 7, g.steps / frames, ratio(g.entries, frames),
        });
    }
    if (empty != 0) try r.print("{d} empty ranges left out\n", .{empty});
}

fn ratio(a: u64, b: u64) f64 {
    return @as(f64, @floatFromInt(a)) / @as(f64, @floatFromInt(b));
}

fn percent(part: u64, whole: u64) f64 {
    return 100 * ratio(part, @max(whole, 1));
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

var test_rom: [0x400]u8 = undefined;

fn testStart() void {
    @memset(&test_rom, 0);
    for ([_]struct { u32, []const u16 }{
        .{ 0, &.{ 0x00ff, 0xff00, 0, 0x200 } },
        .{
            0x200,
            &.{
                0x6100, 0x003e, // bsr $240
                0x7001, // moveq #1,d0
                0x33fc, 0x1234, 0x00ff, 0x0010, // move.w #$1234,$ff0010
                0xd239, 0x00a1, 0x0003, // $20e: add.b $a10003,d1 reads pad 1
                0x60f8, // bra $20e
            },
        },
        .{ 0x240, &.{0x4e75} }, // rts
    }) |part| for (part[1], 0..) |w, i| std.mem.writeInt(u16, test_rom[part[0] + i * 2 ..][0..2], w, .big);
    gpa = std.testing.allocator;
    rom = &test_rom;
    cfg = .{};
    power();
    loaded = true;
}

fn testEnd() void {
    forget();
    loaded = false;
    trace.show = .{};
    log.on = false;
    debug.update();
}

fn testReply(arena: *std.heap.ArenaAllocator) Reply {
    const a = arena.allocator();
    return .{ .text = .init(a), .arena = a };
}

test "the same state and pad script give the same clock and hash, with or without a stop on the way" {
    testStart();
    defer testEnd();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r = testReply(&arena);
    const script = "1U 1 1D";

    try state(.{ .action = .save, .name = "a" }, &r);
    const start = md.vdp.frame;
    try run(.{ .frames = 3 }, &r);
    const idle = hash();
    try state(.{ .action = .load, .name = "a" }, &r);
    try run(.{ .frames = 3, .pad = script }, &r);
    const clock = md.clock;
    const end = hash();
    try expect(end != idle);

    try state(.{ .action = .load, .name = "a" }, &r);
    try run(.{ .frames = 3, .pad = script, .pc = .{ .int = 0x20e } }, &r);
    try expect(mid);
    try expectEqual(start, md.vdp.frame);
    try expectEqual(0x20e, md.cpu.pc - 4);
    try run(.{ .frames = 3, .pad = script }, &r);
    try expect(!mid);
    try expectEqual(start + 3, md.vdp.frame);
    try expectEqual(clock, md.clock);
    try expectEqual(end, hash());
}

test "a run never passes its frames" {
    testStart();
    defer testEnd();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r = testReply(&arena);

    const start = md.vdp.frame;
    try run(.{ .frames = 2, .when = "0" }, &r);
    try expectEqual(start + 2, md.vdp.frame);
    try expect(std.mem.startsWith(u8, r.text.written(), "stop=frames (condition not met"));
    try std.testing.expectError(error.Fail, run(.{ .frames = 20001 }, &r));
}
