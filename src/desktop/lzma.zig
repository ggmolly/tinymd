// LZMA and LZMA2 decoder, written from the specification by Igor Pavlov (public domain)
// unlike the one of std it fills memory of a known size and can stop before the end
const std = @import("std");
const Lzma = @This();

in: []const u8 = "",
cut: bool = false, // `in` ended too early
range: u32 = 0,
code: u32 = 0,
out: []u8,
at: usize = 0,
start: usize = 0, // where the dictionary begins in `out`
state: usize = 0, // 0 to 6 after a literal, 7 to 11 after a match
rep: [4]u32 = @splat(0), // last distances, minus one
lc: u4 = 0,
lp_mask: usize = 0,
pb_mask: usize = 0,
probs: Probs = undefined,

// chances out of 2048 that a bit is zero
const Probs = extern struct {
    match: [12][16]u16,
    rep: [12]u16,
    rep0: [12]u16,
    rep1: [12]u16,
    rep2: [12]u16,
    long: [12][16]u16,
    slot: [4][64]u16,
    distance: [115]u16,
    low: [16]u16,
    match_len: Length,
    rep_len: Length,
    literal: [16][0x300]u16,
};

const Length = extern struct {
    choice: [2]u16,
    short: [16][8]u16,
    middle: [16][8]u16,
    long: [256]u16,
};

pub fn decode(props: []const u8, in: []const u8, out: []u8) !void {
    if (props.len == 0) return error.Damaged;
    var d: Lzma = .{ .out = out };
    try d.setup(props[0]);
    try d.run(in, out.len);
}

pub fn decode2(in: []const u8, out: []u8) !void {
    var r: std.Io.Reader = .fixed(in);
    var d: Lzma = .{ .out = out };
    d.reset();
    while (d.at < out.len) {
        const control = try r.takeByte();
        if (control < 0x80) {
            // stored as it is, 1 also starts a new dictionary
            if (control == 0 or control > 2) return error.Damaged;
            if (control == 1) d.start = d.at;
            const data = try r.take(@as(usize, try r.takeInt(u16, .big)) + 1);
            const n = @min(data.len, out.len - d.at);
            @memcpy(out[d.at..][0..n], data[0..n]);
            d.at += n;
            continue;
        }
        const size = (@as(usize, control & 0x1f) << 16 | try r.takeInt(u16, .big)) + 1;
        const packed_size = @as(usize, try r.takeInt(u16, .big)) + 1;
        switch (control >> 5 & 3) {
            0 => {},
            1 => d.reset(),
            else => |what| {
                if (what == 3) d.start = d.at;
                try d.setup(try r.takeByte());
            },
        }
        try d.run(try r.take(packed_size), @min(out.len, d.at + size));
    }
}

fn reset(d: *Lzma) void {
    @memset(@as(*[@sizeOf(Probs) / 2]u16, @ptrCast(&d.probs)), 1024);
    d.state = 0;
    d.rep = @splat(0);
}

fn setup(d: *Lzma, props: u8) !void {
    if (props >= 9 * 5 * 5) return error.Damaged;
    const lp = props / 9 % 5;
    d.lc = @intCast(props % 9);
    if (d.lc + lp > 4) return error.Unsupported;
    d.lp_mask = (@as(usize, 1) << @intCast(lp)) - 1;
    d.pb_mask = (@as(usize, 1) << @intCast(props / 45)) - 1;
    d.reset();
}

fn bit(d: *Lzma, prob: *u16) u1 {
    d.normalize();
    const bound = (d.range >> 11) * prob.*;
    if (d.code < bound) {
        d.range = bound;
        prob.* += (2048 - prob.*) >> 5;
        return 0;
    }
    d.range -= bound;
    d.code -= bound;
    prob.* -= prob.* >> 5;
    return 1;
}

fn normalize(d: *Lzma) void {
    if (d.range >= 1 << 24) return;
    d.range <<= 8;
    d.code <<= 8;
    if (d.in.len == 0) {
        d.cut = true;
        return;
    }
    d.code |= d.in[0];
    d.in = d.in[1..];
}

fn tree(d: *Lzma, probs: []u16) u32 {
    var i: usize = 1;
    while (i < probs.len) i = i << 1 | d.bit(&probs[i]);
    return @intCast(i - probs.len);
}

// lowest bit first
fn reverseTree(d: *Lzma, probs: []u16, bits: u5) u32 {
    var i: usize = 1;
    var v: u32 = 0;
    for (0..bits) |n| {
        const b = d.bit(&probs[i]);
        i = i << 1 | b;
        v |= @as(u32, b) << @intCast(n);
    }
    return v;
}

fn length(d: *Lzma, l: *Length, pos: usize) usize {
    if (d.bit(&l.choice[0]) == 0) return 2 + d.tree(&l.short[pos]);
    if (d.bit(&l.choice[1]) == 0) return 10 + d.tree(&l.middle[pos]);
    return 18 + d.tree(&l.long);
}

fn distance(d: *Lzma, len: usize) u32 {
    const slot = d.tree(&d.probs.slot[@min(len - 2, 3)]);
    if (slot < 4) return slot;
    const bits: u5 = @intCast(slot / 2 - 1);
    const base = (2 | (slot & 1)) << bits;
    if (slot < 14) return base + d.reverseTree(d.probs.distance[base - slot ..], bits);
    var v: u32 = 0;
    for (4..bits) |_| {
        d.normalize();
        d.range >>= 1;
        const one = d.code >= d.range;
        if (one) d.code -= d.range;
        v = v << 1 | @intFromBool(one);
    }
    return base + (v << 4) + d.reverseTree(&d.probs.low, 4);
}

fn literal(d: *Lzma, pos: usize) u8 {
    const before: usize = if (pos == 0) 0 else d.out[d.at - 1];
    const probs = &d.probs.literal[(pos & d.lp_mask) << d.lc | before >> (8 - d.lc)];
    var v: usize = 1;
    if (d.state >= 7) {
        // the byte a match would have given helps until they differ
        var guess: usize = d.out[d.at - 1 - d.rep[0]];
        while (v < 0x100) {
            guess <<= 1;
            const g = guess >> 8 & 1;
            const b = d.bit(&probs[(1 + g) << 8 | v]);
            v = v << 1 | b;
            if (b != g) break;
        }
    }
    while (v < 0x100) v = v << 1 | d.bit(&probs[v]);
    return @truncate(v);
}

// decodes one range coded stream until `out` is filled up to `end`
fn run(d: *Lzma, in: []const u8, end: usize) !void {
    if (in.len < 5) return error.Damaged;
    d.range = 0xffffffff;
    d.code = std.mem.readInt(u32, in[1..5], .big);
    d.in = in[5..];
    const p = &d.probs;
    while (d.at < end and !d.cut) {
        const pos = d.at - d.start;
        const low = pos & d.pb_mask;
        const s = d.state;
        if (d.bit(&p.match[s][low]) == 0) {
            d.out[d.at] = d.literal(pos);
            d.at += 1;
            d.state = if (s < 4) 0 else if (s < 10) s - 3 else s - 6;
            continue;
        }
        var len: usize = 1;
        if (d.bit(&p.rep[s]) == 0) {
            len = d.length(&p.match_len, low);
            std.mem.rotate(u32, &d.rep, 3);
            d.rep[0] = d.distance(len);
            d.state = if (s < 7) 7 else 10;
        } else {
            // one of the last distances, it moves to the front
            const i: usize = if (d.bit(&p.rep0[s]) == 0) 0 else if (d.bit(&p.rep1[s]) == 0) 1 else 2 + @as(usize, d.bit(&p.rep2[s]));
            if (i == 0 and d.bit(&p.long[s][low]) == 0) {
                d.state = if (s < 7) 9 else 11;
            } else {
                std.mem.rotate(u32, d.rep[0 .. i + 1], i);
                len = d.length(&p.rep_len, low);
                d.state = if (s < 7) 8 else 11;
            }
        }
        // an end mark is a distance no dictionary can have
        if (d.rep[0] >= pos) return error.Damaged;
        const n = @min(len, end - d.at);
        const from = d.at - 1 - d.rep[0];
        for (d.out[d.at..][0..n], d.out[from..][0..n]) |*to, b| to.* = b;
        d.at += n;
    }
    if (d.cut) return error.Damaged;
}
