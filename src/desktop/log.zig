// messages, symbols and the link with gdb
const std = @import("std");
const app = @import("app.zig");
const gdb = @import("gdb.zig");
const c = app.c;
const cfg = &app.cfg.log;
const log = app.core.debug.log;
const symbols = app.core.debug.symbols;

pub const defaults: c.Log = .{ .port = 2345 };

const File = struct {
    path: [1100]u8 = @splat(0),
    time: c.SDL_Time = 0, // of the version that is loaded
    seen: c.SDL_Time = 0,

    fn set(f: *File, path: [:0]const u8) void {
        @memcpy(f.path[0 .. path.len + 1], path.ptr);
        f.time = modified(path);
        f.seen = f.time;
    }

    // true once when a new version was written, after its time has stopped moving
    fn changed(f: *File) bool {
        const now = modified(name(f));
        defer f.seen = now;
        if (now == 0 or now == f.time or now != f.seen) return false;
        f.time = now;
        return true;
    }

    fn name(f: *const File) [:0]const u8 {
        return std.mem.sliceTo(@as([:0]const u8, f.path[0 .. f.path.len - 1 :0]), 0);
    }
};

var game: File = .{};
var names: File = .{};
var next_look: u64 = 0;

fn modified(path: [:0]const u8) c.SDL_Time {
    var info: c.SDL_PathInfo = undefined;
    return if (c.SDL_GetPathInfo(path, &info) and info.type == c.SDL_PATHTYPE_FILE and info.size != 0) info.modify_time else 0;
}

pub fn update() void {
    log.on = app.panelOpen(c.PANEL_LOG);
    log.unset = cfg.unset;
    log.pause = if (cfg.pause) ~(cfg.hidden | 1) else 0;
    if (c.SDL_GetTicks() >= next_look) {
        next_look = c.SDL_GetTicks() + 300;
        // the symbols first: a new build changes both files
        if (names.path[0] != 0 and names.changed()) _ = read(names.name());
        if (cfg.reload and app.rom != null and game.changed()) c.app_load(game.name());
    }
    gdb.update();
}

// a game was loaded, `path` is its file
pub fn loaded(path: []const u8) void {
    var buf: [1100]u8 = undefined;
    game.set(app.printZ(&buf, "{s}", .{path}) catch return);
    log.started();
    findSymbols(path);
}

// the names other tools give to symbol files, next to the game or where sgdk builds it
fn findSymbols(path: []const u8) void {
    symbols.clear();
    found_text[0] = 0xff; // the list is made again
    names = .{};
    const slash = if (std.mem.lastIndexOfAny(u8, path, "/\\")) |i| i + 1 else 0;
    const dir = path[0..slash];
    const file = path[slash..];
    const stem = file[0 .. std.mem.lastIndexOfScalar(u8, file, '.') orelse file.len];
    var buf: [1100]u8 = undefined;
    for ([_][]const u8{ file, stem }) |s| for ([_][]const u8{ "sym", "elf", "out", "map", "lst" }) |ext|
        if (tryFile(app.printZ(&buf, "{s}{s}.{s}", .{ dir, s, ext }) catch continue)) return;
    for ([_][]const u8{ "", "out/", "out/release/", "out/debug/" }) |sub| for ([_][]const u8{ "symbol.txt", "rom.out" }) |f|
        if (tryFile(app.printZ(&buf, "{s}{s}{s}", .{ dir, sub, f }) catch continue)) return;
}

fn tryFile(path: [:0]const u8) bool {
    if (modified(path) == 0 or !read(path)) return false;
    names.set(path);
    return true;
}

fn read(path: [:0]const u8) bool {
    var size: usize = 0;
    const data = c.SDL_LoadFile(path, &size) orelse return false;
    defer c.SDL_free(data);
    found_text[0] = 0xff; // the list is made again
    return symbols.load(@as([*]const u8, @ptrCast(data))[0..size]);
}

export fn symbols_file() [*:0]const u8 {
    return names.name();
}

export fn symbols_load(path: [*:0]const u8) void {
    if (!tryFile(std.mem.span(path))) app.notice("There are no symbols in this file", .{});
}

var found: std.ArrayList(u32) = .empty; // the symbols that match
var found_text: [64]u8 = @splat(0xff); // what they match

export fn symbols_find(text: [*:0]const u8) u32 {
    const s = std.mem.span(text);
    if (!std.mem.eql(u8, s, std.mem.sliceTo(&found_text, 0))) {
        found.clearRetainingCapacity();
        for (symbols.list, 0..) |*y, i| if (std.ascii.findIgnoreCase(y.text, s) != null) found.append(std.heap.c_allocator, @intCast(i)) catch break;
        found_text = @splat(0);
        const n = @min(s.len, found_text.len - 1);
        @memcpy(found_text[0..n], s[0..n]);
    }
    return @intCast(found.items.len);
}

export fn symbols_at(i: u32) c.Symbol {
    const y = symbols.list[found.items[i]];
    return .{ .name = app.printZ(&name_buf, "{s}", .{y.text[0..@min(y.text.len, name_buf.len - 1)]}) catch unreachable, .addr = y.addr };
}

export fn log_unset() void {
    if (cfg.unset and app.rom != null) app.notice("Open the game again to follow its RAM from the start", .{});
}

export fn log_clear() void {
    log.clear();
}

export fn log_total() u32 {
    return log.n;
}

var shown: [log.list.len]u32 = undefined;
var text_buf: [161]u8 = undefined;
var name_buf: [256]u8 = undefined;

export fn log_count() u32 {
    var n: u32 = 0;
    for (log.first()..log.n) |i| if (cfg.hidden >> log.list[i % log.list.len].bit() & 1 == 0) {
        shown[n] = @intCast(i);
        n += 1;
    };
    return n;
}

export fn log_line(i: u32) c.LogLine {
    const m = &log.list[shown[i] % log.list.len];
    var buf: [160]u8 = undefined;
    const name = if (m.z80) null else symbols.nameOf(m.pc);
    return .{
        .text = app.printZ(&text_buf, "{s}", .{log.describe(m, &buf)}) catch unreachable,
        .name = if (name) |y| app.printZ(&name_buf, "{s}", .{y.text[0..@min(y.text.len, name_buf.len - 1)]}) catch unreachable else null,
        .offset = if (name) |y| y.offset else 0,
        .frame = m.frame,
        .count = m.count,
        .pc = m.pc,
        .z80 = m.z80,
    };
}

// the visible messages as lines of text
export fn log_copy() void {
    const n = log_count();
    const buf = c.SDL_malloc(@as(usize, n) * 512 + 1) orelse return;
    defer c.SDL_free(buf);
    var w: std.Io.Writer = .fixed(@as([*]u8, @ptrCast(buf))[0 .. @as(usize, n) * 512 + 1]);
    for (0..n) |i| {
        const l = log_line(@intCast(i));
        w.print("{d}\t{s}${X:0>6}", .{ l.frame, if (l.z80) "z80 " else "", l.pc }) catch unreachable;
        if (l.name) |name| w.print(" {s}", .{std.mem.span(name)}) catch unreachable;
        if (l.offset != 0) w.print("+${X}", .{l.offset}) catch unreachable;
        w.print("\t{s}", .{std.mem.span(l.text)}) catch unreachable;
        if (l.count > 1) w.print(" x{d}", .{l.count}) catch unreachable;
        w.writeByte('\n') catch unreachable;
    }
    w.writeByte(0) catch unreachable;
    _ = c.SDL_SetClipboardText(@ptrCast(buf));
}

export fn gdb_connected() bool {
    return gdb.connected();
}

test {
    _ = gdb;
}
