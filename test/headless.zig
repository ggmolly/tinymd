// usage: headless <rom> [frames] [out.ppm] [jp|us|eu] [every] [start]
//        headless <render rom> scenes [ref|-] [jp|us|eu] [ppm dir]
// TINYMD_PAD=6 plugs 6 button pads instead of 3 button ones
// start holds the start button for 5 frames from that frame
// with every, also writes <out>.<frame>.ppm each every frames
// runs a rom without a window, prints a frame hash and the test rom result table if present
const std = @import("std");
const core = @import("md");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.Usage;
    const io = init.io;
    const rom = try std.Io.Dir.cwd().readFileAlloc(io, args[1], init.gpa, .limited(32 << 20));
    const region = if (args.len > 4) std.meta.stringToEnum(core.Region, args[4]) orelse .auto else .auto;

    const md = try init.gpa.create(core.Md);
    const six = std.mem.eql(u8, init.environ_map.get("TINYMD_PAD") orelse "", "6");
    md.init(rom, .{ .region = region, .ports = @splat(if (six) .pad6 else .pad3) });
    if (args.len > 2 and std.mem.eql(u8, args[2], "scenes")) return scenes(init, md, args[3..]);
    const frames = if (args.len > 2) try std.fmt.parseInt(u32, args[2], 10) else 600;
    const every = if (args.len > 5) try std.fmt.parseInt(u32, args[5], 10) else 0;
    const start = if (args.len > 6) try std.fmt.parseInt(u32, args[6], 10) else 0;
    var samples: usize = 0;
    var sound = std.hash.Fnv1a_64.init();
    var video = std.hash.Fnv1a_64.init();
    for (1..frames + 1) |f| {
        hold(md, .{ .start = start != 0 and f >= start and f < start + 5 });
        md.runFrame();
        samples += md.audio().len;
        sound.update(std.mem.sliceAsBytes(md.audio()));
        hashScreen(&video, md.screen(true));
        if (every != 0 and f % every == 0) try dump(init, md, try std.fmt.allocPrint(init.arena.allocator(), "{s}.{d}.ppm", .{ args[3], f }));
    }

    const s = md.screen(true);
    var hash = std.hash.Fnv1a_64.init();
    hashScreen(&hash, s);
    std.debug.print("frames {d}  {d}x{d}  hash {x:0>16}  audio {d} samples  all frames: sound {x:0>16} video {x:0>16}\n", .{ frames, s.width, s.height, hash.final(), samples, sound.final(), video.final() });

    if (args.len > 3) try dump(init, md, args[3]);
    report(md);
}

fn hold(md: *core.Md, b: core.Buttons) void {
    md.input.pads[0] = @as(u12, @bitCast(b));
}

fn hashScreen(hash: *std.hash.Fnv1a_64, s: core.Screen) void {
    for (0..s.height) |y| hash.update(std.mem.sliceAsBytes(s.pixels[y * s.stride ..][0..s.width]));
}

fn dump(init: std.process.Init, md: *core.Md, path: []const u8) !void {
    try dumpScreen(init, md.screen(true), path);
}

fn dumpScreen(init: std.process.Init, s: core.Screen, path: []const u8) !void {
    const ppm = try init.gpa.alloc(u8, s.width * s.height * 3 + 32);
    defer init.gpa.free(ppm);
    var w: std.Io.Writer = .fixed(ppm);
    try w.print("P6\n{d} {d}\n255\n", .{ s.width, s.height });
    for (0..s.height) |y| for (s.pixels[y * s.stride ..][0..s.width]) |p| {
        try w.writeAll(std.mem.asBytes(&p)[0..3]);
    };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = w.buffered() });
}

// render rom protocol: 'TMDR' at $ff0000, u16 scene, u32 name ptr, u8 ready
// a scene is hashed on its third ready frame (the first must match it), then right shows the next
fn scenes(init: std.process.Init, md: *core.Md, args: []const [:0]const u8) !void {
    const ref = if (args.len > 0 and !std.mem.eql(u8, args[0], "-"))
        try std.Io.Dir.cwd().readFileAlloc(init.io, args[0], init.gpa, .limited(1 << 20))
    else
        "";
    var first: u32 = 0xffff_ffff;
    var last: u32 = 0xffff_ffff;
    var hashes: [3]u64 = undefined;
    var n: usize = 0;
    var fails: usize = 0;
    const ram = &md.ram;
    for (0..5000) |_| {
        // right stays held while the hashed scene is shown, the rom steps once per press
        hold(md, .{ .right = ram[10] != 0 and std.mem.readInt(u16, ram[4..6], .big) == last });
        md.runFrame();
        if (!std.mem.eql(u8, ram[0..4], "TMDR")) continue;
        const scene = std.mem.readInt(u16, ram[4..6], .big);
        if (ram[10] == 0 or scene == last) {
            n = 0;
            continue;
        }
        if (scene == first) break;
        const s = md.screen(false);
        hashes[n] = sceneHash(s);
        n += 1;
        if (n < 3) continue;
        if (first == 0xffff_ffff) first = scene;
        last = scene;
        n = 0;
        const name = std.mem.sliceTo(md.rom[std.mem.readInt(u32, ram[6..10], .big)..], 0);
        var buf: [64]u8 = undefined;
        const got = try std.fmt.bufPrint(&buf, "{x:0>16} {d}x{d}", .{ hashes[2], s.width, s.height });
        const want = refLine(ref, name);
        const status = if (hashes[0] != hashes[2]) "UNSTABLE" else if (want == null) "new" else if (std.mem.eql(u8, want.?, got)) "pass" else "FAIL";
        if (status[0] < 'a') fails += 1;
        std.debug.print("{s} {s}  {s:<8} ref {s}\n", .{ got, name, status, want orelse "-" });
        if (args.len > 2) try dumpScreen(init, s, try std.fmt.allocPrint(init.arena.allocator(), "{s}/{d:0>2}.ppm", .{ args[2], scene }));
    } else return error.Timeout;
    std.debug.print("render rom: {d} failed\n", .{fails});
}

// ref lines: "<hash> <w>x<h> <name>", '#' starts a comment
fn refLine(ref: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeScalar(u8, ref, '\n');
    while (lines.next()) |l| {
        if (l.len < 18 or l[0] == '#') continue;
        const sp = std.mem.indexOfScalarPos(u8, l, 17, ' ') orelse continue;
        if (std.mem.eql(u8, l[sp + 1 ..], name)) return l[0..sp];
    }
    return null;
}

// palette independent: colours become indices in order of first appearance, so emulators with
// different colour tables hash the same picture equal
fn sceneHash(s: core.Screen) u64 {
    var seen: [256]u32 = undefined;
    var n: usize = 0;
    var hash = std.hash.Fnv1a_64.init();
    for (0..s.height) |y| for (s.pixels[y * s.stride ..][0..s.width]) |p| {
        const i = std.mem.indexOfScalar(u32, seen[0..n], p) orelse blk: {
            seen[n] = p;
            n += 1;
            break :blk n - 1;
        };
        hash.update(&.{@intCast(i)});
    };
    return hash.final();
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
