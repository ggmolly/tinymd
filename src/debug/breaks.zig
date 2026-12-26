// breakpoints on code and on every kind of memory
const debug = @import("../debug.zig");

pub const Break = extern struct {
    lo: u32 = 0,
    hi: u32 = 0, // last address, included
    hits: u32 = 0,
    space: debug.Space = .m68k,
    kind: u8 = 1, // 1 executed, 2 read, 4 written
    on: bool = true,
    stops: bool = true, // false only logs the hit
    cond: [64]u8 = @splat(0), // expression ended by a 0, empty is always true
};

pub var list: [64]Break = undefined;
pub var n: u32 = 0;

// false when the list is full
pub fn add(b: Break) bool {
    if (n == list.len) return false;
    list[n] = b;
    n += 1;
    debug.update();
    return true;
}

pub fn remove(i: u32) void {
    n -= 1;
    for (i..n) |k| list[k] = list[k + 1];
    debug.update();
}

pub fn wants() debug.Want {
    return .{};
}

pub fn access(a: debug.Access) void {
    _ = a;
}
