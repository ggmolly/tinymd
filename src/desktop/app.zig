// what every part of the desktop player shares
const std = @import("std");
pub const core = @import("md");
pub const c = @import("c");
const debug = core.debug;

pub var md: core.Md = undefined;
pub var rom: ?[]u8 = null; // from std.heap.c_allocator
pub var stream: *c.SDL_AudioStream = undefined;
pub export var cfg: c.Settings = std.mem.zeroes(c.Settings);
pub export var shell: c.Shell = std.mem.zeroes(c.Shell);

var path: [1024]u8 = undefined;
var path_len: usize = 0;

pub fn setPath(p: []const u8) void {
    @memcpy(path[0..p.len], p);
    path_len = p.len;
}

// a file named after the game, like game.md.srm
pub fn sidePath(buf: *[1100]u8, ext: []const u8) [:0]const u8 {
    return printZ(buf, "{s}{s}", .{ path[0..path_len], ext }) catch unreachable;
}

pub fn panelOpen(panel: c_int) bool {
    return cfg.panels >> @intCast(panel) & 1 != 0;
}

// a short message over the picture
pub fn notice(comptime fmt: []const u8, args: anytype) void {
    _ = printZ(std.mem.asBytes(&shell.notice), fmt, args) catch return;
    shell.notice_end = c.SDL_GetTicks() + 2000;
}

pub fn printZ(buf: []u8, comptime fmt: []const u8, args: anytype) ![:0]u8 {
    return std.fmt.bufPrintSentinel(buf, fmt, args, 0);
}
