// reads a game from a file, whatever its format
const std = @import("std");
const app = @import("app.zig");
const archive = @import("archive.zig");
const patch = @import("patch.zig");
const c = app.c;
const gpa = std.heap.c_allocator;

pub const limit = 32 << 20; // no rom is bigger

// memory from std.heap.c_allocator, null after a notice when the file can't be played
pub fn open(path: [:0]const u8) ?[]u8 {
    return read(path) catch |e| {
        app.notice("{s}", .{switch (e) {
            error.NoFile => "tinymd can't read this file",
            error.TooBig => "This file is too big to be a game",
            error.NoGame => "There is no game in this archive",
            error.Unsupported => "tinymd can't unpack this kind of archive",
            error.NotGame => "This file is not a game tinymd can open",
            error.OutOfMemory => "There is not enough memory to open this file",
            else => "This archive is damaged",
        }});
        return null;
    };
}

fn read(path: [:0]const u8) ![]u8 {
    var file = try load(path);
    errdefer gpa.free(file);
    if (try archive.unpack(gpa, file)) |game| {
        gpa.free(file);
        file = game;
    }
    const plain = app.core.smd.decode(file);
    // the start of the memory is what gets freed, so the rom moves over the header
    @memmove(file[0..plain.len], plain);
    file = try gpa.realloc(file, plain.len);
    if (file.len > limit) return error.TooBig;
    // the 68000 starts at the address in the second long
    if (file.len < 8) return error.NotGame;
    const pc = std.mem.readInt(u32, file[4..8], .big) & 0xffffff;
    if (pc % 2 != 0 or pc >= file.len) return error.NotGame;
    const game = try patched(path, file) orelse return file;
    gpa.free(file);
    return game;
}

fn load(path: [:0]const u8) ![]u8 {
    const io = c.SDL_IOFromFile(path, "rb") orelse return error.NoFile;
    defer _ = c.SDL_CloseIO(io);
    const size = std.math.cast(usize, c.SDL_GetIOSize(io)) orelse return error.NoFile;
    // an archive can hold more than the game
    if (size > 8 * limit) return error.TooBig;
    const data = try gpa.alloc(u8, size);
    errdefer gpa.free(data);
    if (c.SDL_ReadIO(io, data.ptr, size) != size) return error.NoFile;
    return data;
}

// applies the first patch found next to the game: game.bps, game.md.bps, then the same with ups and ips
fn patched(path: [:0]const u8, rom: []const u8) !?[]u8 {
    const stem = path[0 .. path.len - std.fs.path.extension(path).len];
    var buf: [1100]u8 = undefined;
    for ([_][]const u8{ "bps", "ups", "ips" }) |ext| for ([_][]const u8{ stem, path }) |name| {
        const data = load(app.printZ(&buf, "{s}.{s}", .{ name, ext }) catch unreachable) catch |e| switch (e) {
            error.NoFile => continue,
            else => return e,
        };
        defer gpa.free(data);
        const game = patch.apply(gpa, rom, data) catch |e| {
            app.notice("The {s} patch is {s}, not applied", .{ ext, if (e == error.OtherRom) "for another game" else "damaged" });
            return null;
        };
        app.notice("Playing with the {s} patch", .{ext});
        return game;
    };
    return null;
}

// files made by other programs for the tests
pub fn decode(comptime text: []const u8) [std.base64.standard.Decoder.calcSizeForSlice(text) catch unreachable]u8 {
    var file: [std.base64.standard.Decoder.calcSizeForSlice(text) catch unreachable]u8 = undefined;
    std.base64.standard.Decoder.decode(&file, text) catch unreachable;
    return file;
}

// the game they were made from, with the call instructions the x86 filter of 7z changes
pub fn sample() [2048]u8 {
    var game: [2048]u8 = undefined;
    for (&game, 0..) |*b, i| b.* = switch (i % 16) {
        0 => 0xe8,
        1 => @intCast(i >> 4),
        2 => 1,
        3, 4 => 0,
        else => |k| if (i % 256 < 24) @truncate(i * i >> 9) else @intCast(0x40 + k),
    };
    return game;
}

test "a rom, an smd dump and an archive open the same, with the first patch in order" {
    var game = sample() ++ @as([0x4000 - 2048]u8, @splat(0));
    std.mem.writeInt(u32, game[4..8], 0x200, .big);
    var smd = @as([512]u8, @splat(0)) ++ game;
    for (0..0x2000) |i| {
        smd[512 + i] = game[i * 2 + 1];
        smd[512 + 0x2000 + i] = game[i * 2];
    }
    const gz = [_]u8{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0x40, 0xff, 0xbf } ++ game ++
        std.mem.toBytes(std.hash.Crc32.hash(&game)) ++ std.mem.toBytes(@as(u32, 0x4000));

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [1100]u8 = undefined;
    const at = struct {
        fn file(b: *[1100]u8, dir: []const u8, name: []const u8) [:0]const u8 {
            return app.printZ(b, ".zig-cache/tmp/{s}/{s}", .{ dir, name }) catch unreachable;
        }
    }.file;
    const files = [_]struct { []const u8, []const u8 }{ .{ "a.md", &game }, .{ "b.smd", &smd }, .{ "c.gz", &gz } };
    for (files) |f| {
        try std.testing.expect(c.SDL_SaveFile(at(&buf, &tmp.sub_path, f[0]), f[1].ptr, f[1].len));
        const rom = open(at(&buf, &tmp.sub_path, f[0])) orelse return error.TestUnexpectedResult;
        defer gpa.free(rom);
        try std.testing.expectEqualSlices(u8, &game, rom);
    }

    // the last one written wins over the ones before it
    for ([_]struct { []const u8, u8 }{ .{ "a.md.ips", 1 }, .{ "a.ips", 2 }, .{ "a.md.ups", 3 }, .{ "a.ups", 4 } }) |p| {
        const patch_file = "PATCH\x00\x03\x00\x00\x01" ++ [1]u8{p[1]} ++ "EOF";
        try std.testing.expect(c.SDL_SaveFile(at(&buf, &tmp.sub_path, p[0]), patch_file, patch_file.len));
        const rom = open(at(&buf, &tmp.sub_path, "a.md")) orelse return error.TestUnexpectedResult;
        defer gpa.free(rom);
        try std.testing.expectEqual(p[1], rom[0x300]);
    }
    // a broken one leaves the game as it was
    try std.testing.expect(c.SDL_SaveFile(at(&buf, &tmp.sub_path, "a.bps"), "BPS1", 4));
    const rom = open(at(&buf, &tmp.sub_path, "a.md")) orelse return error.TestUnexpectedResult;
    defer gpa.free(rom);
    try std.testing.expectEqualSlices(u8, &game, rom);

    try std.testing.expectEqual(null, open(at(&buf, &tmp.sub_path, "a.md.ips")));
    try std.testing.expectEqual(null, open(at(&buf, &tmp.sub_path, "nothing.md")));
}
