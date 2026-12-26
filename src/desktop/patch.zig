// applies an ips, bps or ups patch to a rom in memory
const std = @import("std");
const limit = @import("rom.zig").limit;
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;
const Crc32 = std.hash.Crc32;

pub fn apply(gpa: Allocator, rom: []const u8, patch: []const u8) ![]u8 {
    if (std.mem.startsWith(u8, patch, "PATCH")) return ips(gpa, rom, patch[5..]);
    if (std.mem.startsWith(u8, patch, "BPS1")) return bps(gpa, rom, patch);
    if (std.mem.startsWith(u8, patch, "UPS1")) return ups(gpa, rom, patch);
    return error.Damaged;
}

fn ips(gpa: Allocator, rom: []const u8, records: []const u8) ![]u8 {
    var r: Reader = .fixed(records);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, rom);
    while (true) {
        const at = try r.takeInt(u24, .big);
        // "EOF" is also a valid address, but then more than a size follows
        const left = r.bufferedLen();
        if (at == std.mem.readInt(u24, "EOF", .big) and (left == 0 or left == 3)) {
            if (left == 3) out.items.len = @min(out.items.len, try r.takeInt(u24, .big));
            return out.toOwnedSlice(gpa);
        }
        const size = try r.takeInt(u16, .big);
        // without a size it is one byte repeated
        const n = if (size != 0) size else try r.takeInt(u16, .big);
        const end = @as(usize, at) + n;
        if (end > out.items.len) try out.appendNTimes(gpa, 0, end - out.items.len);
        const to = out.items[at..end];
        if (size != 0) @memcpy(to, try r.take(n)) else @memset(to, try r.takeByte());
    }
}

fn bps(gpa: Allocator, rom: []const u8, patch: []const u8) ![]u8 {
    const before, const after = try sums(patch);
    var r: Reader = .fixed(patch[4 .. patch.len - 12]);
    if (try number(&r) != rom.len or Crc32.hash(rom) != before) return error.OtherRom;
    const size = try number(&r);
    if (size > limit) return error.Damaged;
    _ = try r.take(try number(&r));

    const out = try gpa.alloc(u8, size);
    errdefer gpa.free(out);
    var at: usize = 0;
    var rom_at: usize = 0;
    var out_at: usize = 0;
    while (at < size) {
        const action = try number(&r);
        const n = (action >> 2) + 1;
        if (n > size - at) return error.Damaged;
        const to = out[at..][0..n];
        switch (@as(u2, @truncate(action))) {
            0 => @memcpy(to, try part(rom, at, n)),
            1 => @memcpy(to, try r.take(n)),
            2 => {
                try move(&r, &rom_at);
                @memcpy(to, try part(rom, rom_at, n));
                rom_at += n;
            },
            3 => {
                try move(&r, &out_at);
                if (out_at >= at) return error.Damaged;
                // it can read bytes it has just written
                for (to, out[out_at..][0..n]) |*b, v| b.* = v;
                out_at += n;
            },
        }
        at += n;
    }
    if (Crc32.hash(out) != after) return error.Damaged;
    return out;
}

// a move below zero wraps to a place no rom has
fn move(r: *Reader, at: *usize) !void {
    const v = try number(r);
    if (v & 1 != 0) at.* -%= v >> 1 else at.* +%= v >> 1;
}

fn part(rom: []const u8, at: usize, n: usize) ![]const u8 {
    if (n > rom.len -| at) return error.Damaged;
    return rom[at..][0..n];
}

// the same patch turns the old rom into the new one and back
fn ups(gpa: Allocator, rom: []const u8, patch: []const u8) ![]u8 {
    const before, const after = try sums(patch);
    var r: Reader = .fixed(patch[4 .. patch.len - 12]);
    const old = try number(&r);
    const new = try number(&r);
    const sum = Crc32.hash(rom);
    const forward = sum == before and rom.len == old;
    if (!forward and (sum != after or rom.len != new)) return error.OtherRom;
    const size = if (forward) new else old;
    if (size > limit) return error.Damaged;

    const out = try gpa.alloc(u8, size);
    errdefer gpa.free(out);
    const n = @min(size, rom.len);
    @memcpy(out[0..n], rom[0..n]);
    @memset(out[n..], 0);
    var at: usize = 0;
    while (r.bufferedLen() > 0) : (at += 1) {
        at += try number(&r);
        while (true) : (at += 1) {
            const v = try r.takeByte();
            if (v == 0) break;
            if (at < size) out[at] ^= v;
        }
    }
    if (Crc32.hash(out) != if (forward) after else before) return error.Damaged;
    return out;
}

// bps and ups end with the checksums of the old rom, of the new one and of the patch itself
fn sums(patch: []const u8) ![2]u32 {
    if (patch.len < 16) return error.Damaged;
    var r: Reader = .fixed(patch[patch.len - 12 ..]);
    const roms = [2]u32{ try r.takeInt(u32, .little), try r.takeInt(u32, .little) };
    if (try r.takeInt(u32, .little) != Crc32.hash(patch[0 .. patch.len - 4])) return error.Damaged;
    return roms;
}

// 7 bits per byte, lowest first, the last byte has its high bit set and the others count one more
fn number(r: *Reader) !usize {
    var v: usize = 0;
    // five bytes are enough for any size below 32 GB
    for (0..5) |i| {
        const b = try r.takeByte();
        v += @as(usize, b & 0x7f) << @intCast(7 * i);
        if (b & 0x80 != 0) return v;
        v += @as(usize, 0x80) << @intCast(7 * i);
    }
    return error.Damaged;
}

const testing = std.testing;
const sample = @import("rom.zig").sample;
const decode = @import("rom.zig").decode;

// made by flips 198: moved, new and repeated data
const bps_file = decode("QlBTMQCPI5CAfIapYSBuZXcgdGl0bGVOjniJjWFiY2RPgn6Ks2GMC4FmjG6lYY3X8QV08ViYXGRXp9A=");
// made by flips 198: 40 times the same byte, 5 new ones, then a cut
const ips_file = decode("UEFUQ0gAAEAAAAAo/wABLAAFcGF0Y2hFT0YABdw=");
// checked with flips 198: 4 bytes changed and 7 added
const ups_file = decode("VVBTMQCPB4/kVRUVZgAXjnRoZSBlbmQA1/EFdBlJ5xix5xFb");

fn check(patch: []const u8, rom: []const u8, want: []const u8) !void {
    const out = try apply(testing.allocator, rom, patch);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(u8, want, out);
}

test "patches of other programs give the new rom" {
    const old = sample();
    try check(&bps_file, &old, old[0..256] ++ "a new title" ++ old[700..1200] ++ @as([120]u8, @bitCast(@as([30][4]u8, @splat("abcd".*)))) ++ @as([80]u8, @splat(0)) ++ old[256..1500]);

    var cut = old[0..1500].*;
    @memset(cut[64..104], 0xff);
    cut[300..305].* = "patch".*;
    try check(&ips_file, &old, &cut);

    var longer = old ++ "the end".*;
    longer[100..104].* = "UPS!".*;
    try check(&ups_file, &old, &longer);
    try check(&ups_file, &longer, &old);
}

test "a record of an ips patch can be at the address that spells EOF" {
    const at = std.mem.readInt(u24, "EOF", .big);
    const out = try apply(testing.allocator, "rom", "PATCHEOF\x00\x01xEOF");
    defer testing.allocator.free(out);
    try testing.expectEqual(at + 1, out.len);
    try testing.expectEqualStrings("rom\x00", out[0..4]);
    try testing.expectEqual('x', out[at]);
}

test "patches for another rom and damaged ones are refused" {
    var other = sample();
    other[2000] ^= 1;
    inline for (.{ bps_file, ups_file }) |file| {
        try testing.expectError(error.OtherRom, apply(testing.allocator, &other, &file));
        for (0..file.len) |i| {
            var bad = file;
            bad[i] ^= @as(u8, 1) << @intCast(i % 8);
            try testing.expect(std.meta.isError(apply(testing.allocator, &sample(), &bad)));
            // damage the checksum of the patch can't show
            const end = file.len - 4;
            std.mem.writeInt(u32, bad[end..], Crc32.hash(bad[0..end]), .little);
            const out = apply(testing.allocator, &sample(), &bad) catch continue;
            defer testing.allocator.free(out);
            try check(&file, &sample(), out);
        }
    }
    for (0..ips_file.len) |i| {
        if (apply(testing.allocator, &sample(), ips_file[0..i])) |out| {
            // without the size at its end it is still a whole patch
            defer testing.allocator.free(out);
            try testing.expectEqual(ips_file.len - 3, i);
        } else |_| {}
    }
}
