// messages for homebrew developers: mistakes seen on the bus and text the game prints
const debug = @import("../debug.zig");

pub fn wants() debug.Want {
    return .{};
}

pub fn alert(kind: debug.Alert, addr: u32) void {
    _ = .{ kind, addr };
}

// a write to vdp register 24 to 31
pub fn reg(r: u5, value: u8) void {
    _ = .{ r, value };
}

// a line of text from another part of the debugger
pub fn print(comptime fmt: []const u8, args: anytype) void {
    _ = args;
    _ = fmt;
}
