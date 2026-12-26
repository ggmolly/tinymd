// the last samples of each sound channel, for the oscilloscope
const std = @import("std");
const debug = @import("../debug.zig");
const Psg = @import("../psg.zig").Psg;

pub const Trace = enum(u8) { fm1, fm2, fm3, fm4, fm5, fm6, dac, psg1, psg2, psg3, noise, mix };
const traces = @typeInfo(Trace).@"enum".field_names.len;
const psg1 = @backingInt(Trace.psg1);
const len = 4096;

pub var open = false;

var ring: [traces][len]i16 = @splat(@splat(0));
var next: usize = 0; // also the oldest sample
var now: [traces]i32 = @splat(0);
var ticks: i32 = 0;

pub fn wants() debug.Want {
    return .{ .scope = open };
}

// 0 to 5 are the fm channels, 6 the dac
pub fn channel(i: u3, v: i16) void {
    now[i] = v;
}

pub fn psg(p: *const Psg) void {
    inline for (0..4) |i| now[psg1 + i] += p.level(i);
    ticks += 1;
}

// ends the sample
pub fn mix(s: [2]i16) void {
    for (now[psg1..][0..4]) |*v| v.* = @divTrunc(v.*, @max(ticks, 1));
    now[traces - 1] = (@as(i32, s[0]) + s[1]) >> 1;
    for (&ring, now) |*r, v| r[next] = @intCast(v);
    next = (next + 1) % len;
    now = @splat(0);
    ticks = 0;
}

// the newest samples of a trace between -1 and 1, moved back to where its wave starts
pub fn read(trace: Trace, out: []f32) void {
    const r = &ring[@backingInt(trace)];
    var lo: i32 = 32767;
    var hi: i32 = -32768;
    for (r) |v| {
        lo = @min(lo, v);
        hi = @max(hi, v);
    }
    const mid = @divTrunc(lo + hi, 2);
    const full: i32 = switch (trace) {
        .psg1, .psg2, .psg3, .noise => 2048,
        .mix => 32768,
        else => 256,
    };
    // quiet channels are zoomed up to 8 times
    const scale = 1 / @as(f32, @floatFromInt(@max(hi - mid, @divTrunc(full, 8))));
    const start = trigger(r, mid, out.len);
    for (out, start..) |*o, i| o.* = @as(f32, @floatFromInt(r[(next + i) % len] - mid)) * scale;
}

// a complex wave crosses zero many times per period: the crossing after its deepest point is always the same
fn trigger(r: *const [len]i16, mid: i32, shown: usize) usize {
    var best = len - shown;
    var deepest: i32 = 0;
    var low: i32 = 0;
    for (0..len - shown) |i| {
        const v = r[(next + i) % len] - mid;
        if (v < 0) {
            low = @min(low, v);
            continue;
        }
        if (low < 0 and low <= deepest) {
            deepest = low;
            best = i;
        }
        low = 0;
    }
    return best;
}

test "a steady wave is drawn at the same place while it moves on" {
    // two crossings per period of 100, only the second follows the deepest point
    const wave = struct {
        fn at(i: usize) i16 {
            return switch (i % 100) {
                0...19 => 50,
                20...39 => -30,
                40...59 => 60,
                else => -60,
            };
        }
    };
    defer next = 0;
    var first: [300]f32 = undefined;
    for (0..5000 + 37) |i| {
        channel(2, wave.at(i));
        mix(.{ 0, 0 });
        if (i == 5000) read(.fm3, &first);
    }
    var second: [300]f32 = undefined;
    read(.fm3, &second);
    try std.testing.expectEqualSlices(f32, &first, &second);
    try std.testing.expectApproxEqAbs(50.0 / 60.0, first[0], 1e-6);
    try std.testing.expectEqual(-0.5, first[20]);
}
