// pads the linked test rom to an even size and writes the header rom end and checksum
const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const cwd = std.Io.Dir.cwd();
    const raw = try cwd.readFileAlloc(init.io, args[1], init.arena.allocator(), .limited(4 << 20));
    const rom = try init.arena.allocator().alloc(u8, (raw.len + 1) & ~@as(usize, 1));
    @memcpy(rom[0..raw.len], raw);
    if (rom.len > raw.len) rom[raw.len] = 0;
    var sum: u16 = 0;
    var i: usize = 0x200;
    while (i < rom.len) : (i += 2) sum +%= std.mem.readInt(u16, rom[i..][0..2], .big);
    std.mem.writeInt(u16, rom[0x18e..0x190], sum, .big);
    std.mem.writeInt(u32, rom[0x1a4..0x1a8], @intCast(rom.len - 1), .big);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = rom });
}
