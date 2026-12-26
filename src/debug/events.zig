// everything that reached the vdp and the sound chips during a frame, with its line and slot
const debug = @import("../debug.zig");

pub fn wants() debug.Want {
    return .{};
}

pub fn add(kind: debug.Event, addr: u32, value: u32) void {
    _ = .{ kind, addr, value };
}
