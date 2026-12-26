// sound settings, and what the sound panels read
const std = @import("std");
const app = @import("app.zig");
const c = app.c;
const core = app.core;
const scope = core.debug.scope;

pub const defaults: c.Sound = .{ .ym3438 = false, .lowpass = false, .fm = 100, .psg = 100, .eq = @splat(0) };
export const sound_defaults = defaults;
// belongs to the listener, so it is neither a setting nor a part of the console
export var sound_mute: u16 = 0;

pub fn update() void {
    scope.open = app.panelOpen(c.PANEL_SCOPE);
}

pub fn config() core.mixer.Config {
    const s = &app.cfg.sound;
    var out: core.mixer.Config = .{
        .ym = .{ .ym3438 = s.ym3438, .mute = @truncate(sound_mute) },
        .psg_mute = @truncate(sound_mute >> 7),
        .fm = @divTrunc(@as(i32, s.fm) * core.mixer.unity, 100),
        .psg = @divTrunc(@as(i32, s.psg) * core.mixer.unity, 100),
        .lowpass = s.lowpass,
    };
    for (&out.eq, s.eq) |*gain, db| gain.* = @exp(@as(f32, @floatFromInt(db)) * (@log(10.0) / 20.0));
    return out;
}

export fn sound_set_mute(mask: u16) void {
    sound_mute = mask;
    app.md.cfg.sound = config();
}

export fn sound_fm_state() c.Fm {
    if (app.rom == null) return std.mem.zeroes(c.Fm);
    return fmState(&app.md.ym, app.md.sampleRate());
}

fn fmState(ym: *const core.Ym2612, rate: f64) c.Fm {
    var out: c.Fm = .{
        .ch = undefined,
        .timer = .{ timer(&ym.ta, 1024, 1000 / rate), timer(&ym.tb, 256, 16_000 / rate) },
        .lfo = if (ym.lfo_en != 0) @floatCast(rate / @as(f64, @floatFromInt(ym.lfoPeriod()))) else 0,
        .mode3 = ym.mode_ch3,
        .dac = @truncate(ym.dacdata >> 1 ^ 0x80),
        .dac_on = ym.dacen == 1,
    };
    for (&out.ch, &ym.ch, 0..) |*o, *ch, i| {
        o.* = .{ .alg = ch.connect, .fb = ch.fb, .ams = ch.ams, .pms = ch.pms, .left = ch.pan_l == 1, .right = ch.pan_r == 1, .op = undefined };
        // the chip holds the operators in the order 1 3 2 4
        for (&o.op, [4]u8{ 0, 12, 6, 18 }, 0..) |*op, slot, n| {
            const s = &ym.s[slot + i];
            // the first three operators of channel 3 have their own frequency in special mode
            const f = if (i == 2 and ym.mode_ch3 != 0 and n < 3) &ym.ch[([3]u8{ 1, 2, 0 })[n]].freq3 else &ch.freq;
            op.* = .{
                .multi = s.multi,
                .dt = s.dt,
                .tl = s.tl,
                .ar = s.ar,
                .ks = s.ks,
                .dr = s.dr,
                .sr = s.sr,
                .sl = s.sl & 15,
                .rr = s.rr,
                .ssg = s.ssg_eg,
                .am = s.am == 1,
                .on = s.eg_kon == 1,
                .level = 1 - @as(f32, @floatFromInt(s.eg_out)) / 1023,
                .hz = @floatCast(@as(f64, @floatFromInt(@as(u32, f.fnum) << @intCast(f.block))) * rate / (1 << 21)),
            };
        }
    }
    return out;
}

// both count up from their register, tick is the time of one step
fn timer(t: anytype, steps: u16, tick: f64) c.FmTimer {
    return .{ .on = t.load == 1, .flag = t.flag == 1, .ms = @floatCast(@as(f64, @floatFromInt(steps - t.reg)) * tick) };
}

export fn sound_psg_state() c.Psg {
    if (app.rom == null) return std.mem.zeroes(c.Psg);
    return psgState(&app.md.psg, app.md.mclk());
}

fn psgState(psg: *const core.Psg, mclk: f64) c.Psg {
    var out: c.Psg = .{ .period = undefined, .volume = undefined, .noise = psg.noise, .hz = undefined };
    for (&out.volume, psg.vol) |*o, v| o.* = v;
    for (&out.period, psg.tone) |*o, v| o.* = v;
    for (&out.hz, 0..) |*o, i| {
        // the noise steps at one of three rates or with the third tone
        const tone = if (i == 3) 2 else i;
        const period = if (i == 3 and psg.noise & 3 != 3) @as(u16, 0x10) << @intCast(psg.noise & 3) else @max(psg.tone[tone], 1);
        o.* = @floatCast(mclk / (480 * @as(f64, @floatFromInt(period))));
    }
    return out;
}

export fn sound_trace(channel: c_int, out: *[c.TRACE_POINTS]f32) void {
    scope.read(@fromBackingInt(@intCast(channel)), out);
}

test "note frequencies of both chips" {
    // fnum = 440 * 2^(21 - 4) * 144 / 7.67 mhz, and the psg divides 3.58 mhz by 32 and the period
    var ym: core.Ym2612 = .{};
    ym.reset();
    ym.ch[0].freq = .{ .fnum = 1083, .block = 4 };
    // special mode: registers a9, aa, a8 and a2 set operators 1 to 4 of channel 3
    for ([_][2]u8{ .{ 0x27, 0x40 }, .{ 0xad, 8 }, .{ 0xa9, 1 }, .{ 0xae, 8 }, .{ 0xaa, 2 }, .{ 0xac, 8 }, .{ 0xa8, 3 }, .{ 0xa6, 8 }, .{ 0xa2, 4 } }) |w| for (w, 0..) |v, port| {
        ym.write(@intCast(port), v);
        for (0..40) |_| _ = ym.clock(.{});
    };
    ym.lfo_en = 0x7f;
    const fm = fmState(&ym, 53_693_175.0 / 1008.0);
    try std.testing.expectApproxEqAbs(440, fm.ch[0].op[3].hz, 0.5);
    for (fm.ch[2].op, 1..) |op, n| try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(n)) * 0.0508, op.hz, 0.001);
    // sega's manual lists 3.98 hz for an 8 mhz clock
    try std.testing.expectApproxEqAbs(3.98 * 7.670454 / 8.0, fm.lfo, 0.01);
    var psg: core.Psg = .{};
    for ([_]u8{ 0x8e, 0x0f, 0xe1 }) |v| psg.write(v);
    const p = psgState(&psg, 53_693_175);
    try std.testing.expectApproxEqAbs(3_579_545.0 / 32.0 / 254.0, p.hz[0], 0.01);
    try std.testing.expectApproxEqAbs(3_579_545.0 / 1024.0, p.hz[3], 0.01);
}

test "a muted channel stays muted after a reset and a state saved before" {
    const md = &app.md;
    md.init(&@as([0x200]u8, @splat(0)), .{ .sound = config() });
    const state = try std.testing.allocator.dupe(u8, md.saveState());
    defer std.testing.allocator.free(state);
    defer sound_mute = 0;
    sound_set_mute(1 << 3 | 1 << 10);
    try std.testing.expect(md.loadState(state));
    md.reset();
    try std.testing.expectEqual(8, md.cfg.sound.ym.mute);
    try std.testing.expectEqual(8, md.cfg.sound.psg_mute);
}
