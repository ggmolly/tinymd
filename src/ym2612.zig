// SPDX-License-Identifier: LGPL-2.1-or-later AND GPL-2.0-or-later
// port of Nuked-OPN2 1.0.12 (c) 2017-2022 Alexey Khokholov (Nuke.YKT), ym2612 discrete and ym3438 modes
// stage timing from the gate level core of Nuked-MD (c) 2022-2023 nukeykt, test-ym runs both in lockstep
const std = @import("std");
const debug = @import("debug.zig");

pub const Config = struct {
    ym3438: bool = false, // the later chip: a clean dac, and a status that every port reads
    mute: u7 = 0, // channels 1 to 6 then the dac
};
pub const dac = 6;

const logsin = rom(true);
const exprom = rom(false);
const fn_note = [16]u8{ 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 3, 3, 3, 3, 3, 3 };
const am_shift = [4]u3{ 7, 3, 1, 0 };
const detune_base = [8]u8{ 16, 17, 19, 20, 22, 24, 27, 29 };
const lfo_cycles = [8]u8{ 108, 77, 71, 67, 62, 44, 8, 5 };
// the channel on the output pins during each group of 4 clocks
const out_channel = [6]u3{ 1, 5, 3, 0, 4, 2 };
const lfo_sh1 = [8][8]u3{
    .{ 7, 7, 7, 7, 7, 7, 7, 7 }, .{ 7, 7, 7, 7, 7, 7, 7, 7 }, .{ 7, 7, 7, 7, 7, 7, 1, 1 }, .{ 7, 7, 7, 7, 1, 1, 1, 1 },
    .{ 7, 7, 7, 1, 1, 1, 1, 0 }, .{ 7, 7, 1, 1, 0, 0, 0, 0 }, .{ 7, 7, 1, 1, 0, 0, 0, 0 }, .{ 7, 7, 1, 1, 0, 0, 0, 0 },
};
const lfo_sh2 = [8][8]u3{
    .{ 7, 7, 7, 7, 7, 7, 7, 7 }, .{ 7, 7, 7, 7, 2, 2, 2, 2 }, .{ 7, 7, 7, 2, 2, 2, 7, 7 }, .{ 7, 7, 2, 2, 7, 7, 2, 2 },
    .{ 7, 7, 2, 7, 7, 7, 2, 7 }, .{ 7, 7, 7, 2, 7, 7, 2, 1 }, .{ 7, 7, 7, 2, 7, 7, 2, 1 }, .{ 7, 7, 7, 2, 7, 7, 2, 1 },
};
// alg[op][route] bit n: algorithm n takes that route (op1 fb 0/1, op2, prev op as mod2/mod1, sum to output)
const alg = [4][6]u8{
    .{ 0xff, 0xff, 0, 0, 0, 0x80 }, .{ 0x22, 0, 0x07, 0, 0, 0xe0 },
    .{ 0, 0, 0, 0x79, 0, 0xf0 },    .{ 0x24, 0, 0x08, 0x1b, 0x04, 0xff },
};

fn rom(comptime log: bool) [256]u16 {
    @setEvalBranchQuota(20000);
    var t: [256]u16 = undefined;
    for (&t, 0..) |*e, i| {
        const x: f64 = @floatFromInt(i);
        e.* = @intFromFloat(@round(if (log) -@log2(@sin((x + 0.5) * std.math.pi / 512)) * 256 else (@exp2(x / 256) - 1) * 1024));
    }
    return t;
}

fn bit(v: anytype, comptime n: comptime_int) u1 {
    return @truncate(v >> n);
}

const State = enum(u2) { attack, decay, sustain, release };
const Freq = struct { fnum: u16 = 0, block: u8 = 0, kcode: u8 = 0 };

fn freq(lo: u8, hi: u8) Freq {
    const fnum = @as(u16, hi & 7) << 8 | lo;
    const block = hi >> 3 & 7;
    return .{ .fnum = fnum, .block = block, .kcode = block << 2 | fn_note[fnum >> 7] };
}

const Slot = struct {
    multi: u8 = 0,
    dt: u8 = 0,
    tl: u8 = 0,
    ar: u8 = 0,
    ks: u8 = 0,
    dr: u8 = 0,
    am: u1 = 0,
    sr: u8 = 0,
    rr: u8 = 0,
    sl: u8 = 0,
    ssg_eg: u8 = 0,
    pg_inc: u32 = 0,
    pg_phase: u32 = 0,
    pg_reset: u1 = 0,
    eg_state: State = .attack,
    eg_level: u16 = 0,
    eg_out: u16 = 0,
    mode_kon: u1 = 0,
    eg_kon: u1 = 0,
    eg_kon_csm: u1 = 0,
    eg_kon_latch: u1 = 0,
    ssg_enable: u1 = 0,
    ssg_pgrst_latch: u1 = 0,
    ssg_repeat_latch: u1 = 0,
    ssg_hold_up_latch: u1 = 0,
    ssg_dir: u1 = 0,
    ssg_inv: u1 = 0,
    fm_out: i16 = 0,
    fm_mod: u10 = 0,
};

const Channel = struct {
    freq: Freq = .{},
    freq3: Freq = .{},
    connect: u3 = 0,
    fb: u8 = 0,
    pan_l: u1 = 0,
    pan_r: u1 = 0,
    ams: u8 = 0,
    pms: u8 = 0,
    op1: [2]i16 = .{ 0, 0 },
    op2: i16 = 0,
    acc: i16 = 0,
    out: i16 = 0,
};

const Timer = struct {
    cnt: u16 = 0,
    reg: u16 = 0,
    load_lock: u1 = 0,
    load: u1 = 0,
    enable: u1 = 0,
    reset: u1 = 0,
    load_latch: u1 = 0,
    flag: u1 = 0,
    overflow: u1 = 0,

    // returns the load signal, timer a uses it for csm key on
    fn step(t: *Timer, comptime bits: u4, cycle2: bool, tick: bool, test_inc: bool) u1 {
        var load = t.overflow;
        if (cycle2) {
            load |= ~t.load_lock & t.load;
            t.load_lock = t.load;
        }
        var time = if (t.load_latch == 1) t.reg else t.cnt;
        t.load_latch = load;
        if ((tick and t.load_lock == 1) or test_inc) time += 1;
        if (t.reset == 1) {
            t.reset = 0;
            t.flag = 0;
        } else t.flag |= t.overflow & t.enable;
        t.overflow = @intCast(time >> bits);
        t.cnt = if (t.load_lock == 1) time & ((1 << bits) - 1) else 0;
        return load;
    }
};

pub const Ym2612 = struct {
    cycles: u8 = 0,
    channel: u8 = 0,
    s: [24]Slot = @splat(.{}),
    ch: [6]Channel = @splat(.{}),
    ta: Timer = .{},
    tb: Timer = .{},
    tb_subcnt: u8 = 0,
    write_data: u16 = 0,
    write_a: u8 = 0,
    write_d: u8 = 0,
    write_a_en: u1 = 0,
    write_d_en: u1 = 0,
    write_busy: u1 = 0,
    write_busy_cnt: u8 = 0,
    write_fm_address: u1 = 0,
    write_fm_data: u1 = 0,
    write_fm_mode_a: u16 = 0,
    address: u16 = 0,
    data: u8 = 0,
    busy: u1 = 0,
    lfo_en: u8 = 0,
    lfo_freq: u8 = 0,
    lfo_pm: u8 = 0,
    lfo_am: u8 = 0,
    lfo_cnt: u8 = 0,
    lfo_inc: u1 = 0,
    lfo_quotient: u8 = 0,
    pg: Freq = .{},
    pg_read: u32 = 0,
    eg_cycle: u8 = 0,
    eg_cycle_stop: u1 = 0,
    eg_shift: u8 = 0,
    eg_shift_lock: u8 = 0,
    eg_timer_low_lock: u2 = 0,
    eg_timer: u16 = 0,
    eg_timer_inc: u16 = 0,
    eg_quotient: u8 = 0,
    eg_rate: u8 = 0,
    eg_ksv: u8 = 0,
    eg_inc: u8 = 0,
    eg_ratemax: bool = false,
    eg_sl: [2]u8 = .{ 0, 0 },
    eg_lfo_am: u8 = 0,
    eg_tl: [2]u8 = .{ 0, 0 },
    eg_read: u16 = 0,
    eg_read_inc: u1 = 0,
    ch_lock: i16 = 0,
    ch_lock_l: u1 = 0,
    ch_lock_r: u1 = 0,
    test21: u8 = 0,
    test2c: u8 = 0,
    mode_ch3: u8 = 0,
    mode_csm: u1 = 0,
    mode_kon_channel: u8 = 0,
    mode_kon_operator: u8 = 0,
    mode_kon_csm: u1 = 0,
    dacen: u1 = 0,
    dacdata: u9 = 0,
    reg_a4: u8 = 0,
    reg_ac: u8 = 0,
    status: u8 = 0,
    status_time: u32 = 0,

    pub fn reset(y: *Ym2612) void {
        y.* = .{};
        for (&y.s) |*s| {
            s.multi = 1;
            s.eg_state = .release;
            s.eg_level = 0x3ff;
            s.eg_out = 0x3ff;
        }
        for (&y.ch) |*c| {
            c.pan_l = 1;
            c.pan_r = 1;
        }
    }

    // the slow counters are held at 0 until the reset line goes up, the envelope one sees it a clock late
    pub fn release(y: *Ym2612) void {
        y.lfo_quotient = 0;
        y.tb_subcnt = 0;
        y.eg_timer = 0;
        y.eg_timer_inc = 0;
        y.eg_quotient = if (y.cycles == 1) 2 else 0;
        // the line also acts as an address strobe: a write in the next clock has no edge and is lost
        y.write_a = 2;
    }

    pub fn write(y: *Ym2612, port: u2, v: u8) void {
        y.write_data = @as(u16, port >> 1) << 8 | v;
        if (port & 1 == 1) y.write_d |= 1 else y.write_a |= 1;
    }

    // status, or internal test data when bit 6 of reg 21 is set: ports 1-3 repeat the last port 0
    // read until it decays (nuked ym2612 mode, blastem ym_read_status)
    pub fn read(y: *Ym2612, port: u2, cfg: Config) u8 {
        if (port == 0 or cfg.ym3438) {
            y.status_time = if (cfg.ym3438) 40_000_000 else 300_000;
            y.status = if (bit(y.test21, 6) == 0) @as(u8, y.busy) << 7 | @as(u8, y.tb.flag) << 1 | y.ta.flag else y.testData();
        }
        return if (y.status_time != 0) y.status else 0;
    }

    fn testData(y: *const Ym2612) u8 {
        const out: u16 = if (bit(y.test2c, 4) == 1) @as(u16, @bitCast(y.ch_lock)) & 0x1ff else @as(u16, @bitCast(y.s[(y.cycles + 18) % 24].fm_out)) & 0x3fff;
        const eg = if (bit(y.test21, 0) == 1) bit(y.eg_read, 9) else y.eg_read_inc;
        const t = @as(u16, bit(y.pg_read, 0)) << 15 | @as(u16, eg) << 14 | out;
        return @truncate(if (bit(y.test21, 7) == 1) t else t >> 8);
    }

    // samples per turn of the lfo
    pub fn lfoPeriod(y: *const Ym2612) u32 {
        return (@as(u32, lfo_cycles[y.lfo_freq]) + 1) * 128;
    }

    pub fn clock(y: *Ym2612, cfg: Config) [2]i16 {
        const c = y.cycles;
        y.status_time -|= 1;
        y.lfo_inc = bit(y.test21, 1);
        y.pg_read >>= 1;
        y.eg_read <<= 1;
        y.eg_cycle += 1;
        if (c == 1 and y.eg_quotient == 2) {
            y.eg_shift_lock = if (y.eg_cycle_stop == 1) 0 else y.eg_shift + 1;
            y.eg_timer_low_lock = @truncate(y.eg_timer);
        }
        switch (c) {
            0 => {
                y.lfo_pm = y.lfo_cnt >> 2;
                y.lfo_am = (if (y.lfo_cnt & 0x40 != 0) y.lfo_cnt & 0x3f else y.lfo_cnt ^ 0x3f) << 1;
            },
            1, 13 => {
                if (c == 1) {
                    y.eg_quotient = (y.eg_quotient + 1) % 3;
                    y.eg_timer_inc |= y.eg_quotient >> 1;
                }
                y.eg_cycle = 0;
                y.eg_cycle_stop = 1;
                y.eg_shift = 0;
                y.eg_timer += y.eg_timer_inc;
                y.eg_timer_inc = y.eg_timer >> 12;
                y.eg_timer &= 0xfff;
            },
            2 => {
                y.pg_read = y.s[21].pg_phase & 0x3ff;
                y.eg_read = y.s[0].eg_out;
            },
            23 => y.lfo_inc = 1,
            else => {},
        }
        y.eg_timer &= ~(@as(u16, bit(y.test21, 5)) << @intCast(y.eg_cycle));
        // bits 6 and 7 of reg 2c loop the test pin back into the envelope counter
        const test_pin = @intFromBool(c == 23 and y.test2c >> 6 == 3);
        if ((y.eg_timer >> @intCast(y.eg_cycle) | test_pin) & y.eg_cycle_stop != 0) {
            y.eg_shift = y.eg_cycle;
            y.eg_cycle_stop = 0;
        }

        const test_inc = bit(y.test21, 2) == 1;
        const load = y.ta.step(10, c == 2, c == 1, test_inc);
        if (c == 2) y.mode_kon_csm = load & y.mode_csm;
        if (c == 1) y.tb_subcnt += 1;
        _ = y.tb.step(8, c == 2, c == 2 and y.tb_subcnt == 16, test_inc);
        if (c == 2) y.tb_subcnt &= 15;
        y.keyOn();
        const out = y.chOutput(cfg);
        y.chGenerate();
        const mod = y.fmPrepare();
        y.fmGenerate();
        y.phaseGenerate();
        y.phaseIncrement();
        y.envelopeAdsr();
        y.envelopeGenerate();
        y.envelopeSsgEg();
        y.envelopePrepare();

        const next = y.ch[(y.channel + 1) % 6].freq;
        y.pg = if (y.mode_ch3 == 0) next else switch (c) {
            1 => y.ch[1].freq3,
            7 => y.ch[0].freq3,
            13 => y.ch[2].freq3,
            else => next,
        };

        const lc = lfo_cycles[y.lfo_freq];
        if (y.lfo_quotient & lc == lc) {
            y.lfo_quotient = 0;
            y.lfo_cnt +%= 1;
        } else y.lfo_quotient += y.lfo_inc;
        y.lfo_cnt &= y.lfo_en;

        y.doRegWrite();
        // the algorithm is read before the register write, the feedback level after it
        if (c >= 18) {
            const fb = y.ch[y.channel].fb;
            y.s[c - 18].fm_mod = if (fb == 0) 0 else @truncate(@as(u32, @bitCast(mod >> @intCast(10 - fb))));
        }
        // last, so registers latch a clock after busy goes up
        y.doIo();
        y.cycles = (c + 1) % 24;
        y.channel = y.cycles % 6;
        return out;
    }

    fn doIo(y: *Ym2612) void {
        y.write_a_en = @intFromBool(y.write_a & 3 == 1);
        y.write_d_en = @intFromBool(y.write_d & 3 == 1);
        y.write_a <<= 1;
        y.write_d <<= 1;
        y.busy = y.write_busy;
        y.write_busy_cnt += y.write_busy;
        y.write_busy = @intFromBool((y.write_busy == 1 and y.write_busy_cnt >> 5 == 0) or y.write_d_en == 1);
        y.write_busy_cnt &= 0x1f;
    }

    fn doRegWrite(y: *Ym2612) void {
        const slot = y.cycles % 12;
        const chn = y.channel;
        if (y.write_fm_data == 1) {
            const d = y.data;
            // operator address of slot: ch 0-2 at 0-2, ch 3-5 at 0x100-0x102, op3/op4 half +4
            const ch_addr = chn % 3 | @as(u16, chn / 3) << 8;
            if (ch_addr | (slot / 6) << 2 == y.address & 0x107) {
                const s = &y.s[slot + @as(u8, bit(y.address, 3)) * 12];
                switch (y.address & 0xf0) {
                    0x30 => {
                        s.multi = if (d & 15 == 0) 1 else (d & 15) << 1;
                        s.dt = d >> 4 & 7;
                    },
                    0x40 => s.tl = d & 0x7f,
                    0x50 => {
                        s.ar = d & 0x1f;
                        s.ks = d >> 6;
                    },
                    0x60 => {
                        s.dr = d & 0x1f;
                        s.am = bit(d, 7);
                    },
                    0x70 => s.sr = d & 0x1f,
                    0x80 => {
                        s.rr = d & 15;
                        s.sl = d >> 4;
                        s.sl |= (s.sl + 1) & 0x10;
                    },
                    0x90 => s.ssg_eg = d & 15,
                    else => {},
                }
            }
            if (ch_addr == y.address & 0x103) {
                const ch = &y.ch[chn];
                switch (y.address & 0xfc) {
                    0xa0 => ch.freq = freq(d, y.reg_a4),
                    0xa4 => y.reg_a4 = d,
                    0xa8 => ch.freq3 = freq(d, y.reg_ac),
                    0xac => y.reg_ac = d,
                    0xb0 => {
                        ch.connect = @truncate(d);
                        ch.fb = d >> 3 & 7;
                    },
                    0xb4 => {
                        ch.pms = d & 7;
                        ch.ams = d >> 4 & 3;
                        ch.pan_l = bit(d, 7);
                        ch.pan_r = bit(d, 6);
                    },
                    else => {},
                }
            }
        }
        if (y.write_a_en | y.write_d_en == 1) {
            if (y.write_a_en == 1) y.write_fm_data = 0;
            if (y.write_fm_address & y.write_d_en == 1) {
                y.write_fm_data = 1;
                y.data = @truncate(y.write_data);
            }
            if (y.write_a_en == 1) {
                y.write_fm_address = @intFromBool(y.write_data & 0xf0 != 0);
                if (y.write_fm_address == 1) y.address = y.write_data;
            }
            if (y.write_d_en == 1 and y.write_data & 0x100 == 0) y.modeWrite(@truncate(y.write_data));
            if (y.write_a_en == 1) y.write_fm_mode_a = y.write_data & 0x1ff;
        }
    }

    fn modeWrite(y: *Ym2612, d: u8) void {
        switch (y.write_fm_mode_a) {
            0x21 => y.test21 = d,
            0x22 => {
                y.lfo_en = if (d & 8 != 0) 0x7f else 0;
                y.lfo_freq = d & 7;
            },
            0x24 => y.ta.reg = (y.ta.reg & 3) | @as(u16, d) << 2,
            0x25 => y.ta.reg = (y.ta.reg & 0x3fc) | (d & 3),
            0x26 => y.tb.reg = d,
            0x27 => {
                y.mode_ch3 = d >> 6;
                y.mode_csm = @intFromBool(y.mode_ch3 == 2);
                y.ta.load = bit(d, 0);
                y.tb.load = bit(d, 1);
                y.ta.enable = bit(d, 2);
                y.tb.enable = bit(d, 3);
                y.ta.reset = bit(d, 4);
                y.tb.reset = bit(d, 5);
            },
            0x28 => {
                y.mode_kon_operator = d >> 4;
                y.mode_kon_channel = if (d & 3 == 3) 0xff else (d & 3) + (d >> 2 & 1) * 3;
            },
            0x2a => y.dacdata = (y.dacdata & 1) | @as(u9, d ^ 0x80) << 1,
            0x2b => y.dacen = bit(d, 7),
            0x2c => {
                y.test2c = d;
                y.dacdata = (y.dacdata & 0x1fe) | bit(d, 3);
            },
            else => {},
        }
    }

    fn keyOn(y: *Ym2612) void {
        const s = &y.s[y.cycles];
        s.eg_kon_latch = s.mode_kon;
        s.eg_kon_csm = 0;
        if (y.channel == 2 and y.mode_kon_csm == 1) {
            s.eg_kon_latch = 1;
            s.eg_kon_csm = 1;
        }
        if (y.cycles == y.mode_kon_channel) {
            inline for (.{ 0, 12, 6, 18 }, 0..) |o, i| y.s[y.channel + o].mode_kon = bit(y.mode_kon_operator, i);
        }
    }

    fn chOutput(y: *Ym2612, cfg: Config) [2]i16 {
        const c = y.cycles;
        const test_dac = bit(y.test2c, 5) == 1;
        if (c & 3 == 0) {
            // slots 0-11 output channels 4-6 (slot order lags the channel order)
            const ch = &y.ch[y.channel + @intFromBool(c < 12)];
            if (!test_dac) y.ch_lock = ch.out;
            y.ch_lock_l = ch.pan_l;
            y.ch_lock_r = ch.pan_r;
        }
        if (test_dac) y.ch_lock = y.ch[y.channel].out;
        const from_dac = (c >> 2 == 1 and y.dacen == 1) or test_dac;
        var out: i16 = if (from_dac) @as(i9, @bitCast(y.dacdata)) else y.ch_lock;
        const first = c & 3 == 0;
        const scope = debug.on and debug.want.scope and first;
        if (cfg.mute != 0 or scope) {
            const ch: u3 = if (from_dac) dac else out_channel[c >> 2];
            if (scope) debug.scope.channel(ch, out);
            // a muted channel plays silence, its ladder offset stays so nothing pops
            if (cfg.mute >> ch & 1 != 0) out = 0;
        }
        if (cfg.ym3438) return .{
            if (y.ch_lock_l == 1 and (!first or test_dac)) out else 0,
            if (y.ch_lock_r == 1 and (!first or test_dac)) out else 0,
        };
        // ladder effect: muted slots output the sign, positive values get +1
        var sign = out >> 8;
        if (out >= 0) {
            out += 1;
            sign += 1;
        }
        const en = first or test_dac;
        return .{
            3 * (if (y.ch_lock_l == 1 and en) out else sign),
            3 * (if (y.ch_lock_r == 1 and en) out else sign),
        };
    }

    fn chGenerate(y: *Ym2612) void {
        const slot = (y.cycles + 18) % 24;
        const op = slot / 6;
        const ch = &y.ch[y.channel];
        const test_dac = bit(y.test2c, 5);
        var acc: i32 = if (op == 0 and test_dac == 0) 0 else ch.acc;
        if (alg[op][5] >> ch.connect & 1 != 0 and test_dac == 0) acc += y.s[slot].fm_out >> 5;
        if (op == 0 or test_dac == 1) ch.out = ch.acc;
        ch.acc = @intCast(std.math.clamp(acc + test_dac, -256, 255));
    }

    fn fmPrepare(y: *Ym2612) i32 {
        const c = y.cycles;
        const slot = (c + 6) % 24;
        const op = slot / 6;
        const ch = &y.ch[y.channel];
        const a = alg[op];
        const prev_slot = (c + 18) % 24;
        const prev = y.s[prev_slot].fm_out;
        var mod1: i16 = 0;
        var mod2: i16 = 0;
        if (a[0] >> ch.connect & 1 != 0) mod2 |= ch.op1[0];
        if (a[1] >> ch.connect & 1 != 0) mod1 |= ch.op1[1];
        if (a[2] >> ch.connect & 1 != 0) mod1 |= ch.op2;
        if (a[3] >> ch.connect & 1 != 0) mod2 |= prev;
        if (a[4] >> ch.connect & 1 != 0) mod1 |= prev;
        const mod = @as(i32, mod1) + mod2;
        y.s[slot].fm_mod = @truncate(@as(u32, @bitCast(mod >> 1)));
        if (prev_slot / 6 == 0) {
            ch.op1[1] = ch.op1[0];
            ch.op1[0] = prev;
        }
        if (prev_slot / 6 == 2) ch.op2 = prev;
        return mod;
    }

    fn fmGenerate(y: *Ym2612) void {
        const s = &y.s[(y.cycles + 19) % 24];
        const phase = s.fm_mod +% @as(u10, @truncate(s.pg_phase >> 10));
        const quarter: u8 = @truncate(if (phase & 0x100 != 0) ~phase else phase);
        const level: u16 = @min(logsin[quarter] + (s.eg_out << 2), 0x1fff);
        var out = (@as(i32, exprom[(level & 0xff) ^ 0xff] | 0x400) << 2) >> @intCast(level >> 8);
        const t = @as(i32, bit(y.test21, 4)) << 13;
        out = if (phase & 0x200 != 0) (~out ^ t) + 1 else out ^ t;
        s.fm_out = @as(i14, @truncate(out));
    }

    fn phaseGenerate(y: *Ym2612) void {
        const r = &y.s[(y.cycles + 20) % 24];
        if (r.pg_reset == 1) r.pg_inc = 0;
        const s = &y.s[(y.cycles + 19) % 24];
        if (s.pg_reset | bit(y.test21, 3) == 1) s.pg_phase = 0;
        s.pg_phase = (s.pg_phase + s.pg_inc) & 0xfffff;
    }

    fn phaseIncrement(y: *Ym2612) void {
        const s = &y.s[y.cycles];
        const pms = y.ch[y.channel].pms;
        const fnum_h = y.pg.fnum >> 4;
        var lfo_l = y.lfo_pm & 15;
        if (lfo_l & 8 != 0) lfo_l ^= 15;
        var fm: u32 = (fnum_h >> lfo_sh1[pms][lfo_l]) + (fnum_h >> lfo_sh2[pms][lfo_l]);
        if (pms > 5) fm <<= @intCast(pms - 5);
        fm >>= 2;
        const fnum2 = @as(u32, y.pg.fnum) << 1;
        const fnum = (if (y.lfo_pm & 0x10 != 0) fnum2 -% fm else fnum2 + fm) & 0xfff;
        const base = (fnum << @intCast(y.pg.block)) >> 2;
        const dt_l = s.dt & 3;
        var detune: u32 = 0;
        if (dt_l != 0) {
            const kcode = @min(y.pg.kcode, 0x1c);
            const sum = (kcode >> 2) + 9 + (@intFromBool(dt_l == 3) | (dt_l & 2));
            detune = detune_base[(sum & 1) << 2 | (kcode & 3)] >> @intCast(9 - (sum >> 1));
        }
        const f = (if (s.dt & 4 != 0) base -% detune else base + detune) & 0x1ffff;
        s.pg_inc = (f * s.multi >> 1) & 0xfffff;
    }

    fn envelopeAdsr(y: *Ym2612) void {
        const s = &y.s[(y.cycles + 22) % 24];
        const nkon = s.eg_kon_latch;
        const okon = s.eg_kon;
        y.eg_read_inc = @intFromBool(y.eg_inc > 0);
        s.pg_reset = (nkon & ~okon) | s.ssg_pgrst_latch;
        const kon_event = (nkon & ~okon) | (okon & s.ssg_repeat_latch) == 1;
        var level: i32 = s.eg_level;
        if (okon & ~nkon & s.ssg_inv == 1) level = (512 - level) & 0x3ff;
        const eg_off = if (s.ssg_enable == 1) level >> 9 != 0 else level & 0x3f0 == 0x3f0;
        const lin: i32 = if (!eg_off and y.eg_inc != 0) @as(i32, 1) << @intCast(y.eg_inc - 1 + 2 * @as(u8, s.ssg_enable)) else 0;
        const exp: i32 = (~level << @intCast(y.eg_inc)) >> 5;
        var next = level;
        var inc: i32 = 0;
        var state = s.eg_state;
        if (kon_event) {
            state = .attack;
            if (y.eg_ratemax) {
                next = 0;
            } else if (s.eg_state == .attack and level != 0 and y.eg_inc != 0 and nkon == 1) inc = exp;
        } else {
            switch (s.eg_state) {
                .attack => if (level == 0) {
                    state = .decay;
                } else if (y.eg_inc != 0 and !y.eg_ratemax and nkon == 1) {
                    inc = exp;
                },
                .decay => if (level >> 4 == y.eg_sl[1] << 1) {
                    state = .sustain;
                } else {
                    inc = lin;
                },
                .sustain, .release => inc = lin,
            }
            if (nkon == 0) state = .release;
        }
        if (s.eg_kon_csm == 1) next |= @as(i32, y.eg_tl[1]) << 3;
        if (!kon_event and s.ssg_hold_up_latch == 0 and s.eg_state != .attack and eg_off) {
            state = .release;
            next = 0x3ff;
        }
        s.eg_kon = nkon;
        s.eg_level = @intCast((next + inc) & 0x3ff);
        s.eg_state = state;
    }

    fn envelopeGenerate(y: *Ym2612) void {
        const s = &y.s[(y.cycles + 23) % 24];
        var level: u16 = if (s.ssg_inv == 1) 512 -% s.eg_level else s.eg_level;
        if (bit(y.test21, 5) == 1) level = 0;
        level = (level & 0x3ff) + y.eg_lfo_am;
        if (!(y.mode_csm == 1 and y.channel == 3)) level += @as(u16, y.eg_tl[0]) << 3;
        s.eg_out = @min(level, 0x3ff);
    }

    fn envelopeSsgEg(y: *Ym2612) void {
        const s = &y.s[y.cycles];
        var dir: u1 = 0;
        s.ssg_pgrst_latch = 0;
        s.ssg_repeat_latch = 0;
        s.ssg_hold_up_latch = 0;
        if (s.ssg_eg & 8 != 0) {
            dir = s.ssg_dir;
            if (s.eg_level & 0x200 != 0) {
                const m = s.ssg_eg & 3;
                s.ssg_pgrst_latch = @intFromBool(m == 0);
                s.ssg_repeat_latch = @intFromBool(m & 1 == 0);
                if (m == 2) dir ^= 1;
                if (m == 3) dir = 1;
            }
            if (s.eg_kon_latch == 1 and (s.ssg_eg & 7 == 5 or s.ssg_eg & 7 == 3)) s.ssg_hold_up_latch = 1;
            dir &= s.eg_kon;
        }
        // the output is inverted by the direction of the previous sample
        s.ssg_enable = bit(s.ssg_eg, 3);
        s.ssg_inv = (s.ssg_dir ^ (bit(s.ssg_eg, 2) & bit(s.ssg_eg, 3))) & s.eg_kon;
        s.ssg_dir = dir;
    }

    fn envelopePrepare(y: *Ym2612) void {
        const s = &y.s[y.cycles];
        const rate: u8 = @min((y.eg_rate << 1) + y.eg_ksv, 0x3f);
        const sum = ((rate >> 2) + y.eg_shift_lock) & 15;
        var inc: u8 = 0;
        if (y.eg_rate != 0 and y.eg_quotient == 2) {
            if (rate < 48) {
                inc = switch (sum) {
                    12 => 1,
                    13 => rate >> 1 & 1,
                    14 => rate & 1,
                    else => 0,
                };
            } else {
                // nibble r of 0x7510 holds the extra step pattern for rate & 3 == r
                const hi: u8 = @truncate(@as(u16, 0x7510) >> (@as(u4, @truncate(rate)) & 3) * 4 + y.eg_timer_low_lock & 1);
                inc = @min(hi + (rate >> 2) - 11, 4);
            }
        }
        y.eg_inc = inc;
        y.eg_ratemax = rate >> 1 == 0x1f;
        const attack = (s.eg_kon & s.ssg_repeat_latch) | (~s.eg_kon & s.eg_kon_latch) == 1;
        y.eg_rate = switch (if (attack) .attack else s.eg_state) {
            .attack => s.ar,
            .decay => s.dr,
            .sustain => s.sr,
            .release => s.rr << 1 | 1,
        };
        y.eg_ksv = y.pg.kcode >> @intCast(s.ks ^ 3);
        y.eg_lfo_am = if (s.am == 1) y.lfo_am >> am_shift[y.ch[y.channel].ams] else 0;
        y.eg_tl[1] = y.eg_tl[0];
        y.eg_tl[0] = s.tl;
        y.eg_sl[1] = y.eg_sl[0];
        y.eg_sl[0] = s.sl;
    }
};
