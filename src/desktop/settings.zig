// the settings file: one "name value..." line per field, nested fields are "outer.inner"
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");

const Kind = enum { bool, u8, u16, u32, i8, text };
const Leaf = struct { name: []const u8, offset: usize, kind: Kind, n: usize = 1 };

const leaves = blk: {
    @setEvalBranchQuota(100_000);
    break :blk leavesOf(c.Settings, "", 0);
};

fn leavesOf(comptime T: type, comptime name: []const u8, comptime offset: usize) []const Leaf {
    if (T == c.Text) return &.{.{ .name = name, .offset = offset, .kind = .text }};
    switch (@typeInfo(T)) {
        .@"struct" => |s| {
            var out: []const Leaf = &.{};
            for (s.field_names) |f| out = out ++ leavesOf(@FieldType(T, f), if (name.len == 0) f else name ++ "." ++ f, offset + @offsetOf(T, f));
            return out;
        },
        .array => |a| {
            const one = leavesOf(a.child, name, offset);
            if (one.len == 1 and one[0].kind != .text and one[0].n == 1) return &.{.{ .name = name, .offset = offset, .kind = one[0].kind, .n = a.len }};
            var out: []const Leaf = &.{};
            for (0..a.len) |i| out = out ++ leavesOf(a.child, std.fmt.comptimePrint("{s}.{d}", .{ name, i }), offset + i * @sizeOf(a.child));
            return out;
        },
        else => return &.{.{ .name = name, .offset = offset, .kind = switch (T) {
            bool => .bool,
            u8 => .u8,
            u16 => .u16,
            u32 => .u32,
            i8 => .i8,
            else => @compileError("no settings support for " ++ @typeName(T)),
        } }},
    }
}

pub fn load(path: [*:0]const u8, out: *c.Settings) void {
    var size: usize = 0;
    const data = c.SDL_LoadFile(path, &size) orelse return;
    defer c.SDL_free(data);
    parse(@as([*]const u8, @ptrCast(data))[0..size], out);
}

fn parse(text: []const u8, out: *c.Settings) void {
    const base = std.mem.asBytes(out);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const end = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
        for (leaves) |l| if (std.mem.eql(u8, l.name, line[0..end])) {
            const at = base[l.offset..];
            if (l.kind == .text) {
                const s = line[end + 1 ..];
                if (s.len >= @sizeOf(c.Text)) continue;
                @memcpy(at[0..s.len], s);
                at[s.len] = 0;
                continue;
            }
            var words = std.mem.tokenizeScalar(u8, line[end..], ' ');
            for (0..l.n) |i| {
                const v = std.fmt.parseInt(i64, words.next() orelse break, 10) catch break;
                switch (l.kind) {
                    .bool => at[i] = @intFromBool(v != 0),
                    .u8, .i8 => at[i] = @truncate(@as(u64, @bitCast(v))),
                    .u16 => std.mem.writeInt(u16, at[i * 2 ..][0..2], @truncate(@as(u64, @bitCast(v))), .native),
                    .u32 => std.mem.writeInt(u32, at[i * 4 ..][0..4], @truncate(@as(u64, @bitCast(v))), .native),
                    .text => unreachable,
                }
            }
        };
    }
}

pub fn save(path: [*:0]const u8, in: *const c.Settings) void {
    var buf: [1 << 15]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    print(&w, in) catch return;
    _ = c.SDL_SaveFile(path, &buf, w.end);
    // it holds the password of the online saves
    if (builtin.os.tag != .windows) _ = std.c.chmod(path, 0o600);
}

fn print(w: *std.Io.Writer, in: *const c.Settings) !void {
    const base = std.mem.asBytes(in);
    for (leaves) |l| {
        const at = base[l.offset..];
        // a line break in the name of a file would start another setting
        if (l.kind == .text and (at[0] == 0 or std.mem.indexOfScalar(u8, std.mem.sliceTo(at, 0), '\n') != null)) continue;
        try w.writeAll(l.name);
        if (l.kind == .text) try w.print(" {s}", .{std.mem.sliceTo(at, 0)}) else for (0..l.n) |i| switch (l.kind) {
            .bool, .u8 => try w.print(" {d}", .{at[i]}),
            .i8 => try w.print(" {d}", .{@as(i8, @bitCast(at[i]))}),
            .u16 => try w.print(" {d}", .{std.mem.readInt(u16, at[i * 2 ..][0..2], .native)}),
            .u32 => try w.print(" {d}", .{std.mem.readInt(u32, at[i * 4 ..][0..4], .native)}),
            .text => unreachable,
        };
        try w.writeByte('\n');
    }
}

test "every kind of field survives a round trip" {
    var a = std.mem.zeroes(c.Settings);
    a.volume = 7;
    a.fullscreen = true;
    a.panels = 0x80000001;
    a.controls.players[1].keys = @splat(200);
    @memcpy(a.recent[1].s[0..9], "/a b/c.md");
    var buf: [1 << 15]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    @memcpy(a.recent[2].s[0..12], "/a\nlog.gdb 1");
    try print(&w, &a);
    a.recent[2] = std.mem.zeroes(c.Text);
    var b = std.mem.zeroes(c.Settings);
    parse(w.buffered(), &b);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&a), std.mem.asBytes(&b));
    parse("volume\nvolume x\nunknown 3\npanels 1 2 3\n", &b);
    try std.testing.expectEqual(7, b.volume);
    try std.testing.expectEqual(1, b.panels);
}
