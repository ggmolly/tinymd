// copies the saves of the game to a webdav folder with the system's curl
// the newest file wins when a game opens, a local one it replaces is kept as .bak
const std = @import("std");
const builtin = @import("builtin");
const app = @import("app.zig");
const states = @import("states.zig");
const c = app.c;
const cfg = &app.cfg.play;
const files = states.files;

const Job = enum { check, fetch, send };
var job: Job = .check;
var process: ?*c.SDL_Process = null;
var config: [1 << 16]u8 = undefined;
var config_left: []const u8 = undefined; // what curl did not read yet
var answer: [8192]u8 = undefined;
var answer_len: usize = 0;

var asked: u16 = 0; // files of the job, one bit each
var pending: u16 = 0; // files to send
var dates: [files.len]i64 = undefined; // of the local files when the game opened
// nothing is sent before the server's files were seen, they may be newer
// after an error the next start of the game finds and sends what is missing there
var ready = false;
var told = false;
var next_send: u64 = 0;
export var sync_status: [256]u8 = @splat(0);

// a game was opened
pub fn opened() void {
    ready = false;
    pending = 0;
    if (cfg.address.s[0] == 0) return;
    for (&dates, 0..) |*d, i| d.* = states.modified(i) orelse 0;
    start(.check, @as(u16, (1 << files.len) - 1) & ~(@as(u16, @intFromBool(!cfg.resume_game)) << states.resumed));
}

// a file of the game was written or deleted
pub fn wrote(file: usize) void {
    if (cfg.address.s[0] != 0) pending |= bit(file);
}

// the last files are sent by a curl that outlives the game
pub fn leaving() void {
    if (job != .send) stop();
    release();
    if (ready and pending != 0) {
        start(.send, pending);
        release();
    }
    ready = false;
}

// lets curl end on its own
fn release() void {
    for (0..1000) |_| {
        if (process == null or feed()) break;
        c.SDL_Delay(1);
    }
    close();
}

export fn sync_try() void {
    stop();
    ready = false;
    told = true; // the settings show the answer
    sync_status[0] = 0;
    if (cfg.address.s[0] != 0) start(.check, 0);
}

// called often, true when the game must start again with a newer save
pub fn update() bool {
    if (process != null) return feed() and listen() and finish();
    if (ready and pending != 0 and c.SDL_GetTicks() > next_send) start(.send, pending);
    return false;
}

fn bit(file: usize) u16 {
    return @as(u16, 1) << @intCast(file);
}

fn stop() void {
    if (process == null) return;
    _ = c.SDL_KillProcess(process, true);
    for (0..files.len) |i| if (job == .fetch and asked & bit(i) != 0) removePart(i);
    close();
}

fn close() void {
    c.SDL_DestroyProcess(process);
    process = null;
}

fn start(what: Job, which: u16) void {
    job = what;
    asked = which;
    if (what == .send) pending = 0;
    if (what == .check) status("Connecting", .{});
    var w: std.Io.Writer = .fixed(&config);
    writeConfig(&w) catch return;
    config_left = w.buffered();
    answer_len = 0;

    const props = c.SDL_CreateProperties();
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @constCast(&[_]?[*:0]const u8{ "curl", "-K", "-", null }));
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDIN_NUMBER, c.SDL_PROCESS_STDIO_APP);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER, c.SDL_PROCESS_STDIO_APP);
    // no console window on windows, and no zombie elsewhere
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_PROCESS_CREATE_BACKGROUND_BOOLEAN, true);
    process = c.SDL_CreateProcessWithProperties(props);
    if (process == null) fail("curl is not installed", .{});
}

// one transfer per file, each answers with a line: http code, curl's error code, date of the file, error
fn writeConfig(w: *std.Io.Writer) !void {
    if (job == .check) try transfer(w, null, &.{ "request = PROPFIND", "header = \"Depth: 0\"" }, "");
    var buf: [1100]u8 = undefined;
    for (files, 0..) |ext, i| if (asked & bit(i) != 0) {
        const path = app.sidePath(&buf, ext);
        switch (job) {
            .check => try transfer(w, path, &.{"head"}, ""),
            .fetch => try transfer(w, path, &.{"remote-time"}, path),
            .send => if (states.modified(i)) |date| {
                try transfer(w, path, &.{}, "");
                try w.writeAll("upload-file = ");
                try quote(w, path, "");
                // nextcloud and rclone keep this date, others put the time of the transfer
                try w.print("header = \"X-OC-MTime: {d}\"\n", .{date});
            } else try transfer(w, path, &.{"request = DELETE"}, ""),
        }
    };
}

fn transfer(w: *std.Io.Writer, path: ?[]const u8, options: []const []const u8, to: []const u8) !void {
    try w.writeAll("next\nsilent\ngloboff\nfail-early\nconnect-timeout = 10\nspeed-time = 20\n");
    try w.writeAll("write-out = \"%{http_code} %{exitcode} %header{last-modified}%{errormsg}\\n\"\n");
    for (options) |o| try w.print("{s}\n", .{o});
    try w.writeAll("output = ");
    if (to.len != 0) try quote(w, to, ".part") else try w.writeAll(if (builtin.os.tag == .windows) "NUL\n" else "/dev/null\n");
    if (cfg.user.s[0] != 0) {
        try w.writeAll("user = \"");
        try escape(w, text(&cfg.user));
        try w.writeByte(':');
        try escape(w, text(&cfg.password));
        try w.writeAll("\"\n");
    }
    try w.writeAll("url = \"");
    try escape(w, std.mem.trimEnd(u8, text(&cfg.address), "/"));
    try w.writeByte('/');
    if (path) |p| try std.Uri.Component.percentEncode(w, p[if (std.mem.lastIndexOfAny(u8, p, "/\\")) |i| i + 1 else 0..], plain);
    try w.writeAll("\"\n");
}

fn plain(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or std.mem.indexOfScalar(u8, "-._~", ch) != null;
}

fn text(t: *const c.Text) []const u8 {
    return std.mem.sliceTo(std.mem.asBytes(t), 0);
}

fn quote(w: *std.Io.Writer, s: []const u8, end: []const u8) !void {
    try w.writeByte('"');
    try escape(w, s);
    try w.print("{s}\"\n", .{end});
}

// a line break would start another option of curl
fn escape(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |ch| switch (ch) {
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '"', '\\' => try w.writeAll(&.{ '\\', ch }),
        else => try w.writeByte(ch),
    };
}

// true when curl has all of its configuration
fn feed() bool {
    if (config_left.len == 0) return true;
    const in = c.SDL_GetProcessInput(process) orelse return true;
    config_left = config_left[c.SDL_WriteIO(in, config_left.ptr, config_left.len)..];
    if (config_left.len != 0 and c.SDL_GetIOStatus(in) == c.SDL_IO_STATUS_NOT_READY) return false;
    config_left = "";
    _ = c.SDL_CloseIO(in);
    return true;
}

// true when curl ended
fn listen() bool {
    const out = c.SDL_GetProcessOutput(process) orelse return true;
    const n = c.SDL_ReadIO(out, answer[answer_len..].ptr, answer.len - answer_len);
    answer_len += n;
    return n == 0 and c.SDL_GetIOStatus(out) != c.SDL_IO_STATUS_NOT_READY;
}

// true when the game must start again
fn finish() bool {
    close();
    next_send = c.SDL_GetTicks() + 10_000;
    var lines = std.mem.splitScalar(u8, answer[0..answer_len], '\n');
    if (job == .check) _ = read(lines.first(), false) orelse return false;
    var newer: u16 = 0;
    for (0..files.len) |i| if (asked & bit(i) != 0) {
        const missing = job == .check or job == .send and states.modified(i) == null;
        const date = read(lines.next() orelse "", missing) orelse return false;
        if (job != .check) continue;
        if (date > dates[i]) newer |= bit(i);
        if (date < dates[i]) pending |= bit(i);
    };
    told = false;
    status("Connected", .{});
    if (newer != 0) {
        start(.fetch, newer);
        return false;
    }
    if (job != .send) ready = asked != 0;
    if (job != .fetch) return false;
    var again = false;
    for (0..files.len) |i| if (asked & bit(i) != 0) {
        if (take(i) and i >= c.SLOTS) again = true;
    };
    if (again) app.notice("Started again with the newer save of the server", .{});
    return again;
}

// date of the file, 0 when it is missing, null after telling what went wrong
fn read(line: []const u8, may_miss: bool) ?i64 {
    var words = std.mem.splitScalar(u8, line, ' ');
    const code = std.fmt.parseInt(u16, words.first(), 10) catch 0;
    const curl = words.next() orelse "";
    if (!std.mem.eql(u8, curl, "0")) {
        fail("{s}", .{if (words.rest().len != 0) words.rest() else "curl did not answer"});
    } else switch (code) {
        200...299 => return seconds(words.rest()),
        401 => fail("Wrong user or password", .{}),
        404, 409 => if (may_miss) return 0 else fail("The server does not have this folder", .{}),
        else => fail("The server answered {d}", .{code}),
    }
    return null;
}

// of an http date like "Sun, 06 Nov 1994 08:49:37 GMT", 0 when there is none
fn seconds(s: []const u8) i64 {
    if (s.len < 25) return 0;
    const month = std.mem.indexOf(u8, "JanFebMarAprMayJunJulAugSepOctNovDec", s[8..11]) orelse return 0;
    var n: [5]c_int = undefined;
    for (&n, [_][]const u8{ s[5..7], s[12..16], s[17..19], s[20..22], s[23..25] }) |*v, digits| v.* = std.fmt.parseInt(c_int, digits, 10) catch return 0;
    var t: c.SDL_Time = 0;
    _ = c.SDL_DateTimeToTime(&.{ .day = n[0], .month = @intCast(month / 3 + 1), .year = n[1], .hour = n[2], .minute = n[3], .second = n[4] }, &t);
    return @divFloor(t, std.time.ns_per_s);
}

fn status(comptime fmt: []const u8, args: anytype) void {
    _ = app.printZ(&sync_status, fmt, args) catch return;
}

fn fail(comptime fmt: []const u8, args: anytype) void {
    status(fmt, args);
    for (0..files.len) |i| if (job == .fetch and asked & bit(i) != 0) removePart(i);
    if (told) return;
    told = true;
    app.notice("Online saves: {s:.100}", .{std.mem.sliceTo(&sync_status, 0)});
    app.shell.notice_end += 4000;
}

fn partPath(buf: *[1100]u8, file: usize) [:0]const u8 {
    var ext: [16]u8 = undefined;
    return app.sidePath(buf, app.printZ(&ext, "{s}.part", .{files[file]}) catch unreachable);
}

fn removePart(file: usize) void {
    var buf: [1100]u8 = undefined;
    _ = c.SDL_RemovePath(partPath(&buf, file));
}

// puts the received file in place of the local one, true when they are different
fn take(file: usize) bool {
    // a state saved in the meantime is newer still
    if (file < c.SLOTS and pending & bit(file) != 0) {
        removePart(file);
        return false;
    }
    var bufs: [3][1100]u8 = undefined;
    const path = app.sidePath(&bufs[0], files[file]);
    const part = partPath(&bufs[1], file);
    const same = sameContent(path, part);
    if (!same) _ = c.SDL_RenamePath(path, app.printZ(&bufs[2], "{s}.bak", .{path}) catch unreachable);
    _ = c.SDL_RenamePath(part, path);
    pending &= ~bit(file);
    if (file < c.SLOTS and c.ui_dialog()) states.scan(@intCast(file));
    return !same;
}

fn sameContent(a: [:0]const u8, b: [:0]const u8) bool {
    const x = states.load(a) orelse return false;
    defer c.SDL_free(x.ptr);
    const y = states.load(b) orelse return false;
    defer c.SDL_free(y.ptr);
    return std.mem.eql(u8, x, y);
}

test "dates of the server" {
    // the example of rfc 9110
    try std.testing.expectEqual(784111777, seconds("Sun, 06 Nov 1994 08:49:37 GMT"));
    try std.testing.expectEqual(0, seconds(""));
    try std.testing.expectEqual(0, seconds("Sunday, 06-Nov-94 08:49:37 GMT"));
}

test "names and passwords reach curl unchanged" {
    app.setPath("/games/a \"b\" [c]#1\r\noutput = x.md");
    defer app.setPath("");
    defer cfg.* = std.mem.zeroes(c.Play);
    cfg.address.s[0..14].* = "https://x/dav/".*;
    cfg.user.s[0..2].* = "me".*;
    cfg.password.s[0..6].* = "a\"\\:\nb".*;
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    job = .fetch;
    asked = bit(states.srm);
    try writeConfig(&w);
    const got = w.buffered();
    try std.testing.expect(std.mem.indexOf(u8, got, "\nurl = \"https://x/dav/a%20%22b%22%20%5Bc%5D%231%0D%0Aoutput%20%3D%20x.md.srm\"\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "\nuser = \"me:a\\\"\\\\:\\nb\"\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "\noutput = \"/games/a \\\"b\\\" [c]#1\\r\\noutput = x.md.srm.part\"\n") != null);
}
