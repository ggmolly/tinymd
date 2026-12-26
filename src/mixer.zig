// runs the two sound chips and mixes them into 16-bit stereo samples
const std = @import("std");
const debug = @import("debug.zig");
const ym2612 = @import("ym2612.zig");
const Ym2612 = ym2612.Ym2612;
const Psg = @import("psg.zig").Psg;

pub const unity = 256;

pub const Config = struct {
    ym: ym2612.Config = .{},
    psg_mute: u4 = 0, // tones 1 to 3 then the noise
    fm: i32 = unity, // volumes
    psg: i32 = unity,
    lowpass: bool = false, // the filter of the first model
    eq: [3]f32 = .{ 1, 1, 1 }, // gain of the low, middle and high band
};

const ym_cycle = 42;
const psg_cycle = 240;
const max_samples = 1200;
pub const divider = 24 * ym_cycle; // master clocks per sample

// first order filter measured on model 1 boards va0 to va2, blastem has the same value
// https://www.sega-16.com/forum/showthread.php?7796
const lowpass = Pole.at(3390);
// where the bands of the equaliser meet
const band = [2]f32{ Pole.at(400), Pole.at(4000) };

// one resistor and one capacitor
const Pole = struct {
    v: f32 = 0,

    fn at(comptime hz: f64) f32 {
        return @floatCast(1 - @exp(-2 * std.math.pi * hz * divider / 53_693_175.0));
    }

    fn run(p: *Pole, x: f32, k: f32) f32 {
        p.v += (x - p.v) * k;
        return p.v;
    }
};

const Filter = struct {
    lowpass: Pole = .{},
    band: [2]Pole = @splat(.{}),

    // the three bands add up to the input, so equal gains change nothing but the volume
    fn run(f: *Filter, cfg: *const Config, in: i32) i32 {
        var x: f32 = @floatFromInt(in);
        if (cfg.lowpass) x = f.lowpass.run(x, lowpass);
        const low = f.band[0].run(x, band[0]);
        const below = f.band[1].run(x, band[1]);
        return @round(low * cfg.eq[0] + (below - low) * cfg.eq[1] + (x - below) * cfg.eq[2]);
    }
};

pub const Mixer = struct {
    clock: u64 = 0,
    psg_clock: u64 = 0,
    ym_phase: u8 = 0,
    ym_acc: [2]i32 = .{ 0, 0 },
    psg_acc: i32 = 0,
    psg_n: i32 = 0,
    psg_dc: i32 = 0,
    filter: [2]Filter = @splat(.{}),
    samples: [max_samples][2]i16 = undefined,
    n: usize = 0,

    pub fn run(m: *Mixer, ym: *Ym2612, psg: *Psg, cfg: *const Config, until: u64) void {
        const ym_cfg = cfg.ym;
        while (m.clock + ym_cycle <= until) {
            const out = ym.clock(ym_cfg);
            m.ym_acc[0] += out[0];
            m.ym_acc[1] += out[1];
            m.clock += ym_cycle;
            while (m.psg_clock + psg_cycle <= m.clock) {
                m.psg_acc += psg.tick(cfg.psg_mute);
                if (debug.on and debug.want.scope) debug.scope.psg(psg);
                m.psg_n += 1;
                m.psg_clock += psg_cycle;
            }
            m.ym_phase += 1;
            if (m.ym_phase < 24) continue;
            // levels match blastem's fm/psg balance, the psg is unipolar so its dc is tracked and removed
            const level = @divTrunc(m.psg_acc * 4, @max(m.psg_n, 1) * 7);
            m.psg_dc += level - (m.psg_dc >> 8);
            if (m.n < max_samples) {
                const flat = !cfg.lowpass and std.mem.allEqual(f32, &cfg.eq, 1);
                for (&m.samples[m.n], m.ym_acc, &m.filter) |*s, fm, *f| {
                    const mix = (fm * 7 * cfg.fm + (level - (m.psg_dc >> 8)) * cfg.psg) >> 8;
                    s.* = @intCast(std.math.clamp(if (flat) mix else f.run(cfg, mix), -32768, 32767));
                }
                if (debug.on and debug.want.scope) debug.scope.mix(m.samples[m.n]);
                m.n += 1;
            }
            m.ym_phase = 0;
            m.ym_acc = .{ 0, 0 };
            m.psg_acc = 0;
            m.psg_n = 0;
        }
    }
};

// gain in db of a sine through the filter
fn gain(cfg: Config, hz: f64) f64 {
    var f: Filter = .{};
    var in: f64 = 0;
    var out: f64 = 0;
    for (0..20_000) |i| {
        const x = 20_000 * @sin(2 * std.math.pi * hz * divider / 53_693_175.0 * @as(f64, @floatFromInt(i)));
        const y: f64 = @floatFromInt(f.run(&cfg, @round(x)));
        if (i < 5_000) continue;
        in += x * x;
        out += y * y;
    }
    return 10 * @log10(out / in);
}

test "the console filter follows a 3390 hz rc circuit" {
    const cfg: Config = .{ .lowpass = true };
    for ([_]f64{ 100, 1000, 3390, 8000 }) |hz|
        try std.testing.expectApproxEqAbs(-10 * @log10(1 + (hz / 3390) * (hz / 3390)), gain(cfg, hz), 0.5);
}

test "each band of the equaliser moves its own part" {
    const db12 = 3.981;
    for ([_]f64{ 50, 1265, 16_000 }, 0..) |hz, i| {
        try std.testing.expectApproxEqAbs(0, gain(.{}, hz), 0.01);
        var cfg: Config = .{};
        cfg.eq[i] = db12;
        try std.testing.expect(gain(cfg, hz) > 9);
        cfg.eq = @splat(db12);
        cfg.eq[i] = 1;
        try std.testing.expect(gain(cfg, hz) < 6);
        cfg.eq = @splat(db12);
        try std.testing.expectApproxEqAbs(12, gain(cfg, hz), 0.01);
    }
}

test "muting every channel leaves silence and the game sees the same chip" {
    var chips: [2]struct { ym: Ym2612 = .{}, psg: Psg = .{}, m: Mixer = .{} } = @splat(.{});
    const cfgs = [2]Config{ .{}, .{ .ym = .{ .mute = 0x7f }, .psg_mute = 15 } };
    for (&chips, &cfgs) |*c, *cfg| {
        c.ym.reset();
        c.ym.release();
        for ([_]u8{ 0x8e, 0x0f, 0x90, 0xe4, 0xf0 }) |v| c.psg.write(v);
        // the dac plays a constant, and channel 1 a full scale voice
        for ([_][2]u8{ .{ 0x2b, 0x80 }, .{ 0x2a, 0xff }, .{ 0xb0, 7 }, .{ 0x50, 31 }, .{ 0x80, 15 }, .{ 0xa4, 0x22 }, .{ 0xa0, 0x69 }, .{ 0x28, 0xf0 } }) |w| for (w, 0..) |v, port| {
            c.ym.write(@intCast(port), v);
            c.m.run(&c.ym, &c.psg, cfg, c.m.clock + 40 * ym_cycle);
        };
        c.m.n = 0;
        c.m.run(&c.ym, &c.psg, cfg, c.m.clock + 1000 * divider);
    }
    try std.testing.expectEqualDeep(chips[0].ym, chips[1].ym);
    try std.testing.expectEqualDeep(chips[0].psg, chips[1].psg);
    const loud, const quiet = .{ chips[0].m.samples[0..1000], chips[1].m.samples[0..1000] };
    try std.testing.expect(!std.mem.eql(i16, &loud[0], &loud[500]) or !std.mem.eql(i16, &loud[0], &loud[333]));
    // six silent channels: 6 * (4 slots * 3) of ladder offset, times 7
    for (quiet) |s| try std.testing.expectEqual([2]i16{ 504, 504 }, s);
}
