// remembers which instruction last wrote each byte of memory
const debug = @import("../debug.zig");

pub fn wants() debug.Want {
    return .{};
}

pub fn access(a: debug.Access) void {
    _ = a;
}
