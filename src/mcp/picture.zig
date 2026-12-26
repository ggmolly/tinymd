// the picture of the console as a png
const std = @import("std");
const core = @import("md");
const main = @import("main.zig");
const console = @import("console.zig");
const debug = core.debug;
const Reply = main.Reply;

const max_scale = 4;

pub const ScreenshotArgs = struct { borders: bool = false, hide: []const u8 = "", scale: u32 = 2, out: ?[]const u8 = null };

pub fn screenshot(a: ScreenshotArgs, r: *Reply) main.Error!void {
    try console.need(r);
    if (a.scale < 1 or a.scale > max_scale) return r.fail("scale must be 1 to {d}", .{max_scale});
    var layers: u8 = 0;
    for (a.hide) |l| {
        const i = std.mem.indexOfScalar(u8, "abws", l) orelse return r.fail("hide takes letters among a b w s", .{});
        layers |= @as(u8, 1) << @intCast(i);
    }

    const md = if (layers == 0) &console.md else try without(layers);
    defer if (layers != 0) console.gpa.destroy(md);
    const s = md.screen(a.borders);
    const png = try encode(r.arena, s, a.scale);
    if (a.out) |path| try console.save(r, path, png);

    var h = std.hash.Fnv1a_64.init();
    s.hash(&h);
    const v = &console.md.vdp;
    try r.print("{d}x{d} (x{d}) frame={d} line={d} picture={x:0>16}", .{ s.width, s.height, a.scale, v.frame, v.vcounter, h.final() });
    if (layers != 0) try r.print(" hidden={s}: this is the next frame, the console did not move", .{a.hide});
    if (a.out) |path| try r.print(" wrote {s}", .{path});
    r.png = png;
}

// a copy of the console, one whole frame later and without some layers
// its frames run with no hook, so the debugger still knows only the real console
fn without(layers: u8) error{OutOfMemory}!*core.Md {
    const md = try console.gpa.create(core.Md);
    md.* = console.md;
    md.input.pads = @splat(0);
    const want = debug.want;
    debug.want = .{};
    debug.hide = layers;
    defer {
        debug.want = want;
        debug.hide = 0;
    }
    if (console.mid) md.runFrame();
    md.runFrame();
    return md;
}

pub fn encode(gpa: std.mem.Allocator, s: core.Screen, scale: usize) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(gpa, 1 << 16);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("\x89PNG\r\n\x1a\n");

    const ihdr = w.end;
    try w.writeAll("\x00\x00\x00\x00IHDR");
    try w.writeInt(u32, @intCast(s.width * scale), .big);
    try w.writeInt(u32, @intCast(s.height * scale), .big);
    try w.writeAll(&.{ 8, 2, 0, 0, 0 }); // 8 bits, rgb
    try seal(&out, ihdr);

    const idat = w.end;
    try w.writeAll("\x00\x00\x00\x00IDAT");
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var z: std.compress.flate.Compress = try .init(w, &window, .zlib, .default);
    var buf: [1 + core.vdp.max_w * max_scale * 3]u8 = undefined;
    buf[0] = 0; // no filter
    const row = buf[0 .. 1 + s.width * scale * 3];
    for (0..s.height) |y| {
        for (s.pixels[y * s.stride ..][0..s.width], 0..) |p, x| {
            for (0..scale) |i| row[1 + (x * scale + i) * 3 ..][0..3].* = std.mem.asBytes(&p)[0..3].*;
        }
        for (0..scale) |_| try z.writer.writeAll(row);
    }
    try z.finish();
    try seal(&out, idat);

    try w.writeAll("\x00\x00\x00\x00IEND\xae\x42\x60\x82");
    return out.toOwnedSlice();
}

// ends the chunk that starts at `start`: fills in its length and adds its crc
fn seal(out: *std.Io.Writer.Allocating, start: usize) !void {
    const chunk = out.written()[start..];
    std.mem.writeInt(u32, chunk[0..4], @intCast(chunk.len - 8), .big);
    try out.writer.writeInt(u32, std.hash.Crc32.hash(chunk[4..]), .big);
}
