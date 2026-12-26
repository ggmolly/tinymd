// lockstep test of src/ym2612.zig against the gate level core of Nuked-MD, plus speed and output range
// usage: test-ym                fixed sweeps
//        test-ym fuzz [seed]    random writes only
// each part runs once as a ym2612 and once as a ym3438
const std = @import("std");
const core = @import("md");
const c = @import("c");

const channels = [_]u8{ 0, 1, 2, 4, 5, 6 };

const Rig = struct {
    ym: core.Ym2612 = .{},
    cfg: @FieldType(core.mixer.Config, "ym") = .{},
    ref: c.fm_t = std.mem.zeroInit(c.fm_t, .{ .flags = c.fm_flags_ym2612 }),
    // the reference pins lead ours by one clock
    pins: [2]c_int = .{ 0, 0 },
    clocks: u64 = 0,

    fn phases(r: *Rig) void {
        const gain: c_int = if (r.cfg.ym3438) 1 else 3;
        r.pins = .{ r.ref.out_l * gain, r.ref.out_r * gain };
        c.FM_Clock2(&r.ref, 1, 0);
        c.FM_Clock2(&r.ref, 0, 1);
    }

    // hold is in clocks. ours clears at once, a sounding chip needs 21 and up to two samples to go silent
    fn reset(r: *Rig, hold: usize) void {
        r.ref.input.ic = 1;
        r.ref.input.i_fsm_reset = 1;
        for (0..3) |_| r.phases();
        r.ref.input.i_fsm_reset = 0;
        r.ym.reset();
        for (0..hold) |_| {
            r.phases();
            _ = r.ym.clock(r.cfg);
        }
        r.ref.input.ic = 0;
        r.ym.release();
        // a reset does not clear the phases on the chip, a key on does
        @memset(std.mem.asBytes(&r.ref.pg_phase), 0);
    }

    fn write(r: *Rig, port: u2, v: u8) void {
        r.ym.write(port, v);
        const in = &r.ref.input;
        in.address = port;
        in.data = v;
        for ([_]c_int{ 1, 0 }) |on| {
            in.cs = on;
            in.wr = on;
            c.FM_Clock2(&r.ref, 0, 0);
        }
    }

    fn run(r: *Rig, n: usize) !void {
        for (0..n) |_| {
            const cyc = r.ym.cycles;
            const out = r.ym.clock(r.cfg);
            r.phases();
            r.clocks += 1;
            try r.expect("left pin", out[0], r.pins[0]);
            try r.expect("right pin", out[1], r.pins[1]);
            const op: u14 = @truncate(@as(c_uint, @bitCast(r.ref.op_output[1])));
            try r.expect("operator", r.ym.s[(cyc + 19) % 24].fm_out, @as(i14, @bitCast(op)));
            try r.expect("envelope", r.ym.s[(cyc + 23) % 24].eg_out, r.ref.eg_out_total);
            r.ref.input.cs = 1;
            r.ref.input.rd = 1;
            const status = c.FM_ReadStatus(&r.ref);
            r.ref.input.cs = 0;
            r.ref.input.rd = 0;
            try r.expect("status", r.ym.read(if (r.cfg.ym3438) @truncate(r.clocks) else 0, r.cfg), status);
        }
    }

    fn expect(r: *Rig, what: []const u8, got: c_int, want: c_int) !void {
        if (got == want) return;
        std.debug.print("clock {d}: {s} is {d}, expected {d}\n", .{ r.clocks, what, got, want });
        return error.Mismatch;
    }

    fn poke(r: *Rig, reg: u16, v: u8, gap: usize, after: usize) !void {
        const bank: u2 = @intCast(reg >> 8 << 1);
        r.write(bank, @truncate(reg));
        try r.run(gap);
        r.write(bank | 1, v);
        try r.run(after);
    }

    // six different voices with every operator sounding
    fn voices(r: *Rig, alg: u8, ssg: u8) !void {
        for (0..6) |i| {
            const ch: u8 = @intCast(i);
            const o = chan(ch);
            for (0..4) |j| {
                const op: u8 = @intCast(j);
                for ([_]u8{ 0x31 + op * 0x21, 0x10, 0x5c, 0x8c, 0x08, 0x37, ssg }, 3..) |v, reg|
                    try r.poke(o + op * 4 + @as(u16, @intCast(reg)) * 0x10, v, 4, 36);
            }
            for ([_]u16{ 0xb0, 0xb4, 0xa4, 0xa0 }, [_]u8{ 0x20 | (alg + ch) % 8, 0xe3, 0x22 + ch, 0x69 }) |reg, v|
                try r.poke(o + reg, v, 4, 36);
        }
        try r.poke(0x22, 0x0b, 4, 36);
        for (channels) |ch| try r.poke(0x28, 0xf0 | ch, 4, 36);
        try r.run(24 * 20);
    }
};

fn chan(i: u16) u16 {
    return i % 3 + i / 3 * 0x100;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const r = try init.gpa.create(Rig);
    for ([_]bool{ false, true }) |late| {
        r.* = .{ .cfg = .{ .ym3438 = late } };
        if (late) r.ref.flags = 0;
        std.debug.print("{s}: ", .{if (late) "ym3438" else "ym2612"});
        if (args.len > 1 and std.mem.eql(u8, args[1], "fuzz")) {
            try fuzz(r, if (args.len > 2) try std.fmt.parseInt(u64, args[2], 0) else 0x2612);
            continue;
        }
        try registers(r);
        try ssgEg(r);
        try timers(r);
        try resets(r);
        try testRegisters(r);
        std.debug.print("{d} clocks identical to the gate level core\n", .{r.clocks});
    }
    if (args.len > 1) return;
    ranges();
    speed(init.io);
}

// each register written at each of the 24 frame positions while all voices play
fn registers(r: *Rig) !void {
    const Kind = struct { reg: u16, n: u16, v: u8, flip: u8 };
    for ([_]Kind{
        .{ .reg = 0x22, .n = 1, .v = 0x0f, .flip = 7 },     .{ .reg = 0x27, .n = 1, .v = 0x4f, .flip = 0xc0 },
        .{ .reg = 0x28, .n = 6, .v = 0, .flip = 0xf0 },     .{ .reg = 0x2a, .n = 1, .v = 0x31, .flip = 0xc4 },
        .{ .reg = 0x2b, .n = 1, .v = 0, .flip = 0x80 },     .{ .reg = 0x30, .n = 24, .v = 0x54, .flip = 0x33 },
        .{ .reg = 0x40, .n = 24, .v = 0x22, .flip = 0x33 }, .{ .reg = 0x50, .n = 24, .v = 0x91, .flip = 0xcf },
        .{ .reg = 0x60, .n = 24, .v = 0x1f, .flip = 0x93 }, .{ .reg = 0x70, .n = 24, .v = 0x1f, .flip = 0x13 },
        .{ .reg = 0x80, .n = 24, .v = 0xf2, .flip = 0xe5 }, .{ .reg = 0x90, .n = 24, .v = 0x0a, .flip = 0x0d },
        .{ .reg = 0xa0, .n = 6, .v = 0x31, .flip = 0xff },  .{ .reg = 0xa8, .n = 6, .v = 0x31, .flip = 0xff },
        .{ .reg = 0xb0, .n = 6, .v = 0x0c, .flip = 0x3b },  .{ .reg = 0xb4, .n = 6, .v = 0xf6, .flip = 0xf5 },
    }) |k| for (0..k.n) |j| {
        const i: u16 = @intCast(j);
        r.reset(96);
        try r.voices(2, 0);
        // dac and channel 3 registers need their mode on to be heard
        if (k.reg == 0x2a) try r.poke(0x2b, 0x80, 4, 36);
        if (k.reg == 0xa8) try r.poke(0x27, 0x40, 4, 36);
        const reg = k.reg + if (k.n == 1 or k.reg == 0x28) 0 else chan(i % 6) + i / 6 * 4;
        for (0..24) |pos| {
            try r.run((24 + pos - r.ym.cycles) % 24);
            const v = if (pos % 2 == 0) k.v else k.v ^ k.flip;
            try r.poke(reg, if (k.reg == 0x28) v | channels[i] else v, 1 + pos % 4, 24 * 12);
        }
    };
}

fn ssgEg(r: *Rig) !void {
    for (0..64) |i| {
        r.reset(96);
        try r.voices(@intCast(i % 8), @intCast(8 | i / 8));
        try r.run(24 * 400);
        for (channels) |ch| try r.poke(0x28, ch, 4, 36);
        try r.run(24 * 100);
    }
}

fn timers(r: *Rig) !void {
    // restart both at every clock of the timer b prescaler, from a stopped counter that was about to overflow
    for (0..384) |pos| {
        r.reset(96);
        for ([_]u16{ 0x24, 0x25, 0x26 }) |reg| try r.poke(reg, 0xff, 4, 36);
        try r.poke(0x27, 0x0f, 4, 500 + pos);
        try r.poke(0x27, 0x30, 4, 60);
        for ([_]u16{ 0x24, 0x26 }) |reg| try r.poke(reg, 0, 4, 36);
        try r.poke(0x27, 0x0f, 4, 800);
    }
    // csm keys channel 3 on at each timer a overflow
    r.reset(96);
    try r.voices(4, 0);
    try r.poke(0x28, 2, 4, 36);
    try r.poke(0x24, 0xfa, 4, 36);
    try r.poke(0x27, 0x85, 4, 24 * 600);
}

fn resets(r: *Rig) !void {
    // a second reset right after the first, as boot code does
    for (1..96) |hold| {
        r.reset(96 + hold % 24);
        r.reset(hold);
        // an address write in the first clock after the release is lost, later ones are not
        try r.run(hold % 4);
        try r.poke(0x26, 0xff, 4, 36);
        try r.poke(0x27, 0x0a, 4, 400);
        try r.voices(4, 0);
    }
}

fn testRegisters(r: *Rig) !void {
    for ([_]u16{ 0x21, 0x2c }) |reg| for ([_]u8{ 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0xc0, 0x41, 0xc1, 0x50, 0xff }) |v| {
        r.reset(96);
        try r.voices(3, 0);
        // read back through the status port so the debug outputs are compared too
        if (reg == 0x2c) try r.poke(0x21, 0x40, 4, 36);
        for (0..24) |pos| {
            try r.run((24 + pos - r.ym.cycles) % 24);
            try r.poke(reg, if (pos % 2 == 0) v else if (reg == 0x21) 0x40 else 0, 4, 24 * 8);
        }
    };
}

fn fuzz(r: *Rig, seed: u64) !void {
    errdefer std.debug.print("fuzz seed {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    for (0..24) |seg| {
        r.reset(96);
        // half of the segments start with every voice playing, some of them with ssg-eg
        if (seg >= 12) try r.voices(rnd.int(u3), rnd.int(u4));
        const gap: u32 = @as(u32, 2) << @intCast(seg % 12);
        var data_port: ?u2 = null;
        for (0..1 << 18) |_| {
            if (rnd.uintLessThan(u32, gap) == 0) {
                const port, const v = if (data_port) |p| .{ p, value(rnd) } else addr(rnd);
                data_port = if (data_port == null) port | 1 else null;
                r.write(port, v);
            }
            try r.run(1);
        }
    }
    std.debug.print("fuzz seed {d}, {d} clocks identical\n", .{ seed, r.clocks });
}

// mostly meaningful registers, sometimes test registers or anything
fn addr(r: std.Random) struct { u2, u8 } {
    const bank: u2 = if (r.boolean()) 0 else 2;
    const reg: u8 = switch (r.uintLessThan(u8, 100)) {
        0 => 0x21,
        1 => 0x2c,
        2...6 => 0x27,
        7...9 => 0x22,
        10...14 => 0x24 + r.uintLessThan(u8, 3),
        15...34 => 0x28,
        35...44 => 0x2a,
        45...47 => 0x2b,
        48...79 => 0x30 + r.uintLessThan(u8, 0x70),
        80...97 => 0xa0 + r.uintLessThan(u8, 0x18),
        else => r.int(u8),
    };
    return .{ bank, reg };
}

fn value(r: std.Random) u8 {
    // test registers are dangerous, keep them mostly cleared
    return if (r.uintLessThan(u8, 4) == 0) 0 else r.int(u8);
}

// peak levels of both chips, md.zig scales them into 16 bits
fn ranges() void {
    var ym: core.Ym2612 = .{};
    ym.reset();
    ym.release();
    for (0..6) |i| {
        const o = chan(@intCast(i));
        for ([_]u8{ 0x30, 0x40, 0x50, 0x80 }, [_]u8{ 0x01, 0x00, 0x1f, 0x0f }) |reg, v| for (0..4) |op| set(&ym, o + reg + @as(u16, @intCast(op)) * 4, v);
        for ([_]u8{ 0xb0, 0xb4, 0xa4, 0xa0 }, [_]u8{ 0x07, 0xc0, 0x22, 0x69 }) |reg, v| set(&ym, o + reg, v);
    }
    for (channels) |ch| set(&ym, 0x28, 0xf0 | ch);
    var lo: i32 = 0;
    var hi: i32 = 0;
    for (0..200_000) |_| {
        var sum: i32 = 0;
        for (0..24) |_| sum += ym.clock(.{})[0];
        lo = @min(lo, sum);
        hi = @max(hi, sum);
    }
    std.debug.print("full volume 24-cycle sum range: {d}..{d}\n", .{ lo, hi });

    var psg: core.Psg = .{};
    for ([_]u8{ 0x80, 0x00, 0x90, 0xa0, 0x00, 0xb0, 0xc0, 0x00, 0xd0, 0xe7, 0xf0 }) |v| psg.write(v);
    lo = 0;
    hi = 0;
    for (0..100_000) |_| {
        const s = psg.tick(0);
        lo = @min(lo, s);
        hi = @max(hi, s);
    }
    std.debug.print("psg full volume range: {d}..{d}\n", .{ lo, hi });
}

fn set(ym: *core.Ym2612, reg: u16, v: u8) void {
    const bank: u2 = @intCast(reg >> 8 << 1);
    for ([2]u2{ bank, bank | 1 }, [2]u8{ @truncate(reg), v }) |port, x| {
        ym.write(port, x);
        for (0..32) |_| _ = ym.clock(.{});
    }
}

fn speed(io: std.Io) void {
    var ym: core.Ym2612 = .{};
    ym.reset();
    ym.release();
    const n = 50_000_000;
    var acc: i32 = 0;
    const t = std.Io.Timestamp.now(io, .awake);
    for (0..n) |_| acc +%= ym.clock(.{})[0];
    const ns = t.untilNow(io, .awake).toNanoseconds();
    std.debug.print("speed: {d} Mclk/s ({d})\n", .{ @divTrunc(n * 1000, ns), acc });
}
