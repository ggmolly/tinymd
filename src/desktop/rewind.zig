// the last minutes of the game: what changed at each frame, packed in a ring of fixed size
const std = @import("std");
const app = @import("app.zig");
const play = @import("play.zig");
const c = app.c;
const Md = app.core.Md;
const md = &app.md;

const Record = extern struct { prev: u32, next: u32 }; // places in the ring, the packed change comes after

var ring: []u8 = &.{};
var oldest: usize = 0;
var newest: usize = 0;
var count: usize = 0;
var end: usize = 0; // where the next record goes
var last: Md = undefined; // the console at the newest record

const words = @divExact(@sizeOf(Md), 8);
// all of the console but the picture and the sound, playing a frame makes them again
const kept = blk: {
    const Vdp = @FieldType(Md, "vdp");
    const Mixer = @FieldType(Md, "mixer");
    var a = hole(@offsetOf(Md, "vdp") + @offsetOf(Vdp, "fb"), @sizeOf(@FieldType(Vdp, "fb")));
    var b = hole(@offsetOf(Md, "mixer") + @offsetOf(Mixer, "samples"), @sizeOf(@FieldType(Mixer, "samples")));
    if (a[0] > b[0]) std.mem.swap([2]usize, &a, &b);
    break :blk [3][2]usize{ .{ 0, a[0] }, .{ a[1], b[0] }, .{ b[1], words } };
};
// the longest record
const worst = @sizeOf(Record) + 10 * (kept[0][1] + kept[1][1] - kept[1][0] + kept[2][1] - kept[2][0]) + 32;

fn hole(at: usize, size: usize) [2]usize {
    return .{ (at + 7) / 8, (at + size) / 8 };
}

fn wordsOf(m: *Md) *[words]u64 {
    return @ptrCast(m);
}

fn copy(to: *Md, from: *Md) void {
    for (kept) |k| @memcpy(wordsOf(to)[k[0]..k[1]], wordsOf(from)[k[0]..k[1]]);
}

fn record(at: usize) *align(1) Record {
    return @ptrCast(ring[at..]);
}

// forgets the past
pub fn clear() void {
    count = 0;
    end = 0;
    copy(&last, md);
}

// called after each frame of the game, `in` is what the players did during it
pub fn push(in: *const app.core.port.Input) void {
    const size = @as(usize, app.cfg.play.rewind) << 20;
    if (ring.len != size) {
        if (ring.len != 0) c.SDL_free(ring.ptr);
        ring = if (size == 0) &.{} else if (c.SDL_malloc(size)) |p| @as([*]u8, @ptrCast(p))[0..size] else &.{};
        clear();
    }
    if (ring.len == 0) return;
    // the frame used up its events, but they are needed to play it again
    const left = md.input;
    md.input = in.*;
    defer md.input = left;
    if (end + worst > size) {
        while (count > 0 and oldest >= end) forget();
        end = 0;
    }
    while (count > 0 and oldest >= end and oldest < end + worst) forget();
    if (count == 0) oldest = end else record(newest).next = @intCast(end);
    record(end).* = .{ .prev = @intCast(newest), .next = undefined };
    newest = end;
    count += 1;
    end += @sizeOf(Record);
    end += pack(ring[end..], &last, md);
}

fn forget() void {
    oldest = record(oldest).next;
    count -= 1;
}

// goes to the frame before the one on screen
pub fn back() void {
    play.jumped();
    // a frame stopped in its middle goes back to its start
    var whole = md.clock == last.clock;
    while (count > @intFromBool(whole)) {
        if (whole) {
            unpack(ring[newest + @sizeOf(Record) ..], &last);
            end = newest;
            newest = record(newest).prev;
            count -= 1;
        }
        whole = true;
        // played again from the frame before, to have its picture
        const cfg = md.cfg;
        copy(md, &last);
        unpack(ring[newest + @sizeOf(Record) ..], md);
        md.input = last.input;
        md.cfg = last.cfg;
        play.hiddenFrame(md);
        const same = md.clock == last.clock;
        copy(md, &last);
        md.cfg = cfg;
        md.sram_dirty = true;
        // a frame that follows a reset or a loaded state can't be played again, so it is skipped
        if (same) return;
    }
}

export fn rewind_seconds() c_int {
    return @intCast(count / @as(usize, if (md.pal) 50 else 60));
}

// for each word that changed: how many did not since the last one, a mask of its changed bytes, then these bytes
// xor makes the same record go forward and back
fn pack(out: []u8, old: *Md, new: *Md) usize {
    var n: usize = 0;
    var next: usize = 0;
    for (kept) |k| for (k[0]..k[1], wordsOf(old)[k[0]..k[1]], wordsOf(new)[k[0]..k[1]]) |i, *o, w| {
        const x = o.* ^ w;
        if (x == 0) continue;
        o.* = w;
        n = skip(out, n, i - next);
        next = i + 1;
        const mask = &out[n];
        mask.* = 0;
        n += 1;
        for (0..8) |b| {
            const v: u8 = @truncate(x >> @intCast(b * 8));
            out[n] = v;
            mask.* |= @as(u8, @intFromBool(v != 0)) << @intCast(b);
            n += @intFromBool(v != 0);
        }
    };
    return skip(out, n, words - next);
}

// one byte, or 255 and four bytes
fn skip(out: []u8, n: usize, len: usize) usize {
    out[n] = @intCast(@min(len, 255));
    if (len < 255) return n + 1;
    std.mem.writeInt(u32, out[n + 1 ..][0..4], @intCast(len), .little);
    return n + 5;
}

fn unpack(in: []const u8, m: *Md) void {
    var n: usize = 0;
    var i: usize = 0;
    while (true) : (i += 1) {
        i += in[n];
        n += 1;
        if (in[n - 1] == 255) {
            i += std.mem.readInt(u32, in[n..][0..4], .little) - 255;
            n += 4;
        }
        if (i == words) return;
        const mask = in[n];
        n += 1;
        for (0..8) |b| if (mask >> @intCast(b) & 1 != 0) {
            wordsOf(m)[i] ^= @as(u64, in[n]) << @intCast(b * 8);
            n += 1;
        };
    }
}
