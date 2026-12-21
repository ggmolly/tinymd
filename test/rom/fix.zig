// pads the linked test rom to 5 MB (ten 512 KB pages like super street fighter 2), stamps a
// marker word 0x5000 | page at the start of pages 1-9 for the ssf2 mapper tests, writes rom end and checksum
const std = @import("std");

const page = 0x80000;
const pages = 10;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const cwd = std.Io.Dir.cwd();
    const raw = try cwd.readFileAlloc(init.io, args[1], init.arena.allocator(), .limited(page));
    const rom = try init.arena.allocator().alloc(u8, pages * page);
    @memcpy(rom[0..raw.len], raw);
    @memset(rom[raw.len..], 0);
    for (1..pages) |p| std.mem.writeInt(u16, rom[p * page ..][0..2], @intCast(0x5000 | p), .big);
    var sum: u16 = 0;
    var i: usize = 0x200;
    while (i < rom.len) : (i += 2) sum +%= std.mem.readInt(u16, rom[i..][0..2], .big);
    std.mem.writeInt(u16, rom[0x18e..0x190], sum, .big);
    // the 68k sees 4 MB; blastem only enables the sega mapper on a > 4 MB file whose header end is <= 4 MB
    std.mem.writeInt(u32, rom[0x1a4..0x1a8], 0x3fffff, .big);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = rom });
}
