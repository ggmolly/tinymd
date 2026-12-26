// 68000 disassembler, motorola syntax
pub const Flow = enum(u8) { next, branch, jump, call, ret };
pub const Ins = struct {
    len: u8, // in bytes
    text: []const u8, // points into buf
    flow: Flow = .next,
    target: ?u32 = null, // where a branch, jump or call goes when the code says it
};

// `read` returns the word at an even address and has no side effect
pub fn decode(read: *const fn (u32) u16, pc: u32, buf: *[96]u8) Ins {
    _ = .{ read, pc };
    return .{ .len = 2, .text = buf[0..0] };
}
