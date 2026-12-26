// roms saved by the super magic drive copier (.smd): a 512 byte header, then 16 KB blocks
// that hold all their odd bytes before their even ones
const std = @import("std");

const block = 0x4000;

// turns such a file into a plain rom in place, any other file comes back as it is
pub fn decode(file: []u8) []u8 {
    if (file.len < 512 + block or file.len % block != 512) return file;
    if (std.mem.eql(u8, file[0x100..0x104], "SEGA")) return file;
    const rom = file[512..];
    var old: [block]u8 = undefined;
    var at: usize = 0;
    while (at < rom.len) : (at += block) {
        old = rom[at..][0..block].*;
        for (old[0..block / 2], old[block / 2 ..], 0..) |odd, even, i| {
            rom[at + i * 2] = even;
            rom[at + i * 2 + 1] = odd;
        }
    }
    return rom;
}

test "an smd file becomes the rom it was made from" {
    var plain: [2 * block]u8 = undefined;
    for (&plain, 0..) |*b, i| b.* = @truncate(i *% 31 ^ i >> 8);
    var file: [512 + plain.len]u8 = @splat(0);
    for (plain, 0..) |b, i| file[512 + i / block * block + i % block / 2 + (if (i & 1 == 0) @as(usize, block / 2) else 0)] = b;
    try std.testing.expectEqualSlices(u8, &plain, decode(&file));
    try std.testing.expectEqual(plain.len, decode(&plain).len);
}
