// usage: headless <rom> [frames] [out.ppm] [jp|us|eu]
// runs a rom without a window, prints a frame hash and the test rom result table if present
const std = @import("std");
const core = @import("md");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.Usage;
    const io = init.io;
    const rom = try std.Io.Dir.cwd().readFileAlloc(io, args[1], init.gpa, .limited(32 << 20));
    const frames = if (args.len > 2) try std.fmt.parseInt(u32, args[2], 10) else 600;
    const region = if (args.len > 4) std.meta.stringToEnum(core.Region, args[4]) orelse .auto else .auto;

    const md = try init.gpa.create(core.Md);
    md.init(rom, region);
    var samples: usize = 0;
    for (0..frames) |_| {
        md.runFrame();
        samples += md.audio().len;
    }

    const s = md.screen(true);
    var hash = std.hash.Fnv1a_64.init();
    for (0..s.height) |y| hash.update(std.mem.sliceAsBytes(s.pixels[y * s.stride ..][0..s.width]));
    std.debug.print("frames {d}  {d}x{d}  hash {x:0>16}  audio {d} samples\n", .{ frames, s.width, s.height, hash.final(), samples });

    if (args.len > 3) {
        const ppm = try init.gpa.alloc(u8, s.width * s.height * 3 + 32);
        var w: std.Io.Writer = .fixed(ppm);
        try w.print("P6\n{d} {d}\n255\n", .{ s.width, s.height });
        for (0..s.height) |y| for (s.pixels[y * s.stride ..][0..s.width]) |p| {
            try w.writeAll(std.mem.asBytes(&p)[0..3]);
        };
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[3], .data = w.buffered() });
    }
    report(md);
}

// test rom protocol: 'TMDT' at $ff0000, u16 count, u16 failures, then 16 byte entries
// { u32 name ptr (rom), u32 got, u32 expected, u8 status (1 pass 2 fail 3 skip), 3 pad }
fn report(md: *core.Md) void {
    const ram = &md.ram;
    if (!std.mem.eql(u8, ram[0..4], "TMDT")) return;
    const count = std.mem.readInt(u16, ram[4..6], .big);
    std.debug.print("test rom: {d} tests, {d} failed\n", .{ count, std.mem.readInt(u16, ram[6..8], .big) });
    for (0..@min(count, (ram.len - 8) / 16)) |i| {
        const e = ram[8 + i * 16 ..][0..16];
        const ptr = std.mem.readInt(u32, e[0..4], .big);
        const name = if (ptr < md.rom.len) std.mem.sliceTo(md.rom[ptr..], 0) else "?";
        const status = switch (e[12]) {
            1 => "pass",
            2 => "FAIL",
            3 => "skip",
            else => "????",
        };
        std.debug.print("  {s}  {s:<40} got {x:0>8} expected {x:0>8}\n", .{ status, name, std.mem.readInt(u32, e[4..8], .big), std.mem.readInt(u32, e[8..12], .big) });
    }
}
