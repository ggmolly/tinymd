// sega's sn76489 (integrated in the vdp): 16-bit lfsr tapped at bits 0 and 3, period 0 acts as 1
const std = @import("std");

// indexed by ~attenuation: 2 db per step, 0 is silence
const volume = blk: {
    var t: [16]i16 = undefined;
    for (&t, 0..) |*e, i| e.* = if (i == 0) 0 else @intFromFloat(@round(4095 * std.math.pow(f64, 10, -@as(f64, 15 - i) / 10)));
    break :blk t;
};

pub const Psg = struct {
    tone: [3]u10 = .{ 0, 0, 0 },
    noise: u3 = 0,
    vol: [4]u4 = .{ 0, 0, 0, 0 }, // inverted attenuation
    latch: u3 = 0,
    count: [4]u10 = .{ 0, 0, 0, 0 },
    out: [4]u1 = .{ 0, 0, 0, 0 },
    // stored xor 0x8000 so zero is the power-on seed
    lfsr: u16 = 0,

    // latch byte: 1 rrr dddd, data byte: 0 x dddddd (upper tone bits, or the low 4 bits of other registers)
    pub fn write(p: *Psg, v: u8) void {
        if (v & 0x80 != 0) p.latch = @truncate(v >> 4);
        const r = p.latch >> 1;
        if (p.latch & 1 == 1) {
            p.vol[r] = ~@as(u4, @truncate(v));
        } else if (r == 3) {
            p.noise = @truncate(v);
            p.lfsr = 0;
        } else if (v & 0x80 != 0) {
            p.tone[r] = (p.tone[r] & 0x3f0) | (v & 15);
        } else p.tone[r] = (p.tone[r] & 15) | @as(u10, @as(u6, @truncate(v))) << 4;
    }

    // what tone 0 to 2 or the noise (3) plays now
    pub fn level(p: *const Psg, comptime i: u2) i16 {
        const on = if (i < 3) p.out[i] == 1 else p.lfsr & 1 == 1;
        return if (on) volume[p.vol[i]] else 0;
    }

    pub fn tick(p: *Psg, mute: u4) i16 {
        const src: u2 = if (p.noise & 3 == 3) 2 else 3;
        const prev = p.out[src];
        for (&p.count, &p.out, 0..) |*c, *o, i| {
            const period: u10 = if (i < 3) p.tone[i] else @as(u10, 0x10) << @as(u2, @truncate(p.noise));
            if (c.* >= period) {
                c.* = 0;
                o.* ^= 1;
            }
            c.* +%= 1;
        }
        // the lfsr shifts on rising edges of its input, white noise feeds back bits 0 ^ 3
        if (p.out[src] & ~prev == 1) {
            const l = p.lfsr ^ 0x8000;
            const fb = if (p.noise & 4 != 0) @popCount(l & 9) & 1 else l & 1;
            p.lfsr = (l >> 1 | @as(u16, fb) << 15) ^ 0x8000;
        }
        var sum: i16 = 0;
        inline for (0..4) |i| sum += if (mute >> i & 1 == 0) p.level(i) else 0;
        return sum;
    }
};
