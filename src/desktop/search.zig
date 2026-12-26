// narrows down where a game keeps a value, the way cheat finders do
const std = @import("std");

pub const ram_len = 0x10000;
const len = ram_len + 0x2000; // 68000 ram then z80 ram
pub const Memory = [len]u8;
const Bits = std.bit_set.ArrayBitSet(u64, len);

pub const Test = enum(u8) { equal, different, less, greater };
pub const Rule = struct {
    want: Test,
    value: ?u32 = null, // null compares to the last search
    size: u8 = 1,
    signed: bool = false,
};

const Step = struct { mem: Memory = undefined, left: Bits = undefined };
var steps: [2]Step = .{ .{}, .{} };
var now: u1 = 0;
pub var undoable = false;

pub fn start(mem: *const Memory) void {
    steps[now] = .{ .mem = mem.*, .left = .full };
    undoable = false;
}

pub fn filter(mem: *const Memory, r: Rule) void {
    const old = &steps[now];
    now ^= 1;
    const new = &steps[now];
    new.* = .{ .mem = mem.*, .left = .empty };
    undoable = true;
    var it = old.left.iterator(.{});
    while (it.next()) |i| {
        const a = number(load(mem, i, r.size) orelse continue, r.size, r.signed);
        const b = if (r.value) |v| number(v, 4, r.signed) else number(load(&old.mem, i, r.size).?, r.size, r.signed);
        if (switch (r.want) {
            .equal => a == b,
            .different => a != b,
            .less => a < b,
            .greater => a > b,
        }) new.left.set(i);
    }
}

pub fn undo() void {
    now ^= 1;
    undoable = false;
}

pub fn count() usize {
    return steps[now].left.count();
}

// fills `out` with the places left, after the first `skip` ones
pub fn list(skip: usize, out: []u32) usize {
    var it = steps[now].left.iterator(.{});
    for (0..skip) |_| _ = it.next();
    var n: usize = 0;
    while (n < out.len) : (n += 1) out[n] = @intCast(it.next() orelse break);
    return n;
}

pub fn last(i: usize, size: u8) ?u32 {
    return load(&steps[now].mem, i, size);
}

// null where the cpu of that ram can't read such a value: the 68000 needs even addresses, the z80 is little endian
fn load(mem: *const Memory, i: usize, size: u8) ?u32 {
    const z80 = i >= ram_len;
    if (i + size > @as(usize, if (z80) len else ram_len) or (!z80 and size > 1 and i & 1 != 0)) return null;
    return join(mem[i..][0..size], z80);
}

pub fn join(bytes: []const u8, little: bool) u32 {
    var v: u32 = 0;
    for (0..bytes.len) |k| v = v << 8 | bytes[if (little) bytes.len - 1 - k else k];
    return v;
}

pub fn number(v: u32, size: u8, signed: bool) i64 {
    if (!signed) return v;
    const shift: u5 = @intCast(32 - 8 * @as(u6, @intCast(size)));
    return @as(i32, @bitCast(v << shift)) >> shift;
}

const expectEqual = std.testing.expectEqual;

fn expectLeft(want: []const u32) !void {
    var out: [8]u32 = undefined;
    try expectEqual(want.len, count());
    try std.testing.expectEqualSlices(u32, want, out[0..list(0, &out)]);
}

test "filters against a value and the last search" {
    const S = struct {
        var mem: Memory = undefined;
    };
    const mem = &S.mem;
    mem.* = @splat(0);
    mem[0x100..0x102].* = .{ 0x01, 0x2c }; // 300
    mem[0x201..0x203].* = .{ 0x01, 0x2c }; // odd, the 68000 can't read it as a word
    mem[ram_len + 0x33 ..][0..2].* = .{ 0x2c, 0x01 }; // 300 for the z80
    start(mem);
    try expectEqual(len, count());
    filter(mem, .{ .want = .equal, .value = 300, .size = 2 });
    try expectLeft(&.{ 0x100, ram_len + 0x33 });

    mem[0x101] = 0x36; // 310
    filter(mem, .{ .want = .greater, .size = 2 });
    try expectLeft(&.{0x100});
    undo();
    try expectLeft(&.{ 0x100, ram_len + 0x33 });
    try expectEqual(300, last(0x100, 2).?);
    filter(mem, .{ .want = .equal, .size = 2 });
    try expectLeft(&.{ram_len + 0x33});
}

test "signed values, relative tests and the end of ram" {
    const S = struct {
        var mem: Memory = undefined;
    };
    const mem = &S.mem;
    mem.* = @splat(5);
    mem[0x40..0x42].* = .{ 0xff, 0xfe }; // -2
    start(mem);
    filter(mem, .{ .want = .less, .value = 0, .size = 2, .signed = true });
    try expectLeft(&.{0x40});
    mem[0x40..0x42].* = .{ 0, 1 };
    filter(mem, .{ .want = .less, .size = 2 });
    try expectLeft(&.{0x40}); // 1 < 65534
    undo();
    filter(mem, .{ .want = .less, .size = 2, .signed = true });
    try expectLeft(&.{}); // but 1 > -2
    start(mem);
    filter(mem, .{ .want = .equal, .value = 0x05050505, .size = 4 });
    // longs at even addresses of 68000 ram except the two around $40, then every address of z80 ram but its last 3
    try expectEqual((0x10000 - 2) / 2 - 2 + 0x2000 - 3, count());
}
