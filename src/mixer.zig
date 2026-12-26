// runs the two sound chips and mixes them into 16-bit stereo samples
const std = @import("std");
const debug = @import("debug.zig");
const Ym2612 = @import("ym2612.zig").Ym2612;
const Psg = @import("psg.zig").Psg;

pub const Config = struct {};

const ym_cycle = 42;
const psg_cycle = 240;
const max_samples = 1200;
pub const divider = 24 * ym_cycle; // master clocks per sample

pub const Mixer = struct {
    clock: u64 = 0,
    psg_clock: u64 = 0,
    ym_phase: u8 = 0,
    ym_acc: [2]i32 = .{ 0, 0 },
    psg_acc: i32 = 0,
    psg_n: i32 = 0,
    psg_dc: i32 = 0,
    samples: [max_samples][2]i16 = undefined,
    n: usize = 0,

    pub fn run(m: *Mixer, ym: *Ym2612, psg: *Psg, cfg: *const Config, until: u64) void {
        _ = cfg;
        while (m.clock + ym_cycle <= until) {
            const out = ym.clock();
            m.ym_acc[0] += out[0];
            m.ym_acc[1] += out[1];
            m.clock += ym_cycle;
            while (m.psg_clock + psg_cycle <= m.clock) {
                m.psg_acc += psg.tick();
                m.psg_n += 1;
                m.psg_clock += psg_cycle;
            }
            m.ym_phase += 1;
            if (m.ym_phase < 24) continue;
            // levels match blastem's fm/psg balance, the psg is unipolar so its dc is tracked and removed
            const level = @divTrunc(m.psg_acc * 4, @max(m.psg_n, 1) * 7);
            m.psg_dc += level - (m.psg_dc >> 8);
            if (m.n < max_samples) {
                for (&m.samples[m.n], m.ym_acc) |*s, fm|
                    s.* = @intCast(std.math.clamp(fm * 7 + level - (m.psg_dc >> 8), -32768, 32767));
                m.n += 1;
            }
            m.ym_phase = 0;
            m.ym_acc = .{ 0, 0 };
            m.psg_acc = 0;
            m.psg_n = 0;
        }
    }
};
