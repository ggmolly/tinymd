// what the cpus did: instruction history, call stack and time spent per function
const debug = @import("../debug.zig");

pub fn wants() debug.Want {
    return .{};
}

pub fn exec() void {}

pub fn execZ80() void {}

pub fn exception(vec: u8) void {
    _ = vec;
}
