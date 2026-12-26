// z80 disassembler, zilog syntax
const Ins = @import("dis68k.zig").Ins;

// `read` returns the byte at an address and has no side effect
pub fn decode(read: *const fn (u16) u8, pc: u16, buf: *[96]u8) Ins {
    _ = .{ read, pc };
    return .{ .len = 1, .text = buf[0..0] };
}
