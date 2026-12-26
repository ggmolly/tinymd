// save states of the game: ten slots, one that resumes it, and a way back from mistakes
const std = @import("std");
const app = @import("app.zig");
const play = @import("play.zig");
const sync = @import("sync.zig");
const c = app.c;
const cfg = &app.cfg.play;
const Md = app.core.Md;
const md = &app.md;

pub const files: [c.SLOTS + 2][]const u8 = .{ ".state0", ".state1", ".state2", ".state3", ".state4", ".state5", ".state6", ".state7", ".state8", ".state9", ".srm", ".resume" };
pub const srm = c.SLOTS;
pub const resumed = c.SLOTS + 1;

const cell_w = 320;
const cell_h = 240;
export var state_list: [c.SLOTS]c.State = std.mem.zeroes([c.SLOTS]c.State);
export var state_pictures: ?*c.SDL_Texture = null;

var before: Md = undefined; // the console before the last load
export var state_can_unload = false;
var replaced: ?[]u8 = null; // what the last save or deletion removed
var replaced_slot: u8 = 0;
export var state_can_restore: u8 = 0;

// another game was opened
pub fn opened() void {
    cfg.slot = @min(cfg.slot, c.SLOTS - 1); // the settings file may say anything
    state_can_unload = false;
    dropReplaced();
    var buf: [1100]u8 = undefined;
    // battery saves written after the game was left are worth more than its place
    const save = modified(srm) orelse 0;
    if (!cfg.resume_game or (modified(resumed) orelse return) < save) return;
    const data = load(app.sidePath(&buf, files[resumed])) orelse return;
    defer c.SDL_free(data.ptr);
    restore(open(data) orelse return);
}

pub fn leaving() void {
    var buf: [1100]u8 = undefined;
    const path = app.sidePath(&buf, files[resumed]);
    if (cfg.resume_game) {
        _ = write(path, md.saveState());
    } else if (modified(resumed) == null or !c.SDL_RemovePath(path)) return;
    sync.wrote(resumed);
}

// date of a file of the game in seconds
pub fn modified(file: usize) ?i64 {
    var buf: [1100]u8 = undefined;
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(app.sidePath(&buf, files[file]), &info)) return null;
    return @divFloor(info.modify_time, std.time.ns_per_s);
}

pub fn load(path: [:0]const u8) ?[]u8 {
    var size: usize = 0;
    const data = c.SDL_LoadFile(path, &size) orelse return null;
    return @as([*]u8, @ptrCast(data))[0..size];
}

fn write(path: [:0]const u8, data: []const u8) bool {
    if (c.SDL_SaveFile(path, data.ptr, data.len)) return true;
    app.notice("The folder of the game can't be written", .{});
    return false;
}

// null when another version of tinymd wrote it, `data` comes from SDL_malloc
fn open(data: []u8) ?*const Md {
    if (data.len != @sizeOf(Md)) return null;
    const s: *const Md = @ptrCast(@alignCast(data.ptr));
    return if (s.layout == md.layout) s else null;
}

fn restore(s: *const Md) void {
    before = md.*;
    state_can_unload = true;
    enter(s);
}

fn enter(s: *const Md) void {
    _ = md.loadState(s.saveState());
    md.sram_dirty = true;
    play.jumped();
}

fn dropReplaced() void {
    if (replaced) |r| c.SDL_free(r.ptr);
    replaced = null;
    state_can_restore = 0;
}

// keeps the file of the current slot in memory
fn keep(path: [:0]const u8, kind: u8) void {
    const data = load(path) orelse return;
    dropReplaced();
    replaced = data;
    replaced_slot = cfg.slot;
    state_can_restore = kind;
}

pub export fn state_save() void {
    var buf: [1100]u8 = undefined;
    const path = app.sidePath(&buf, files[cfg.slot]);
    keep(path, 1);
    if (write(path, md.saveState())) app.notice("Saved in slot {d}", .{cfg.slot});
    changed(cfg.slot);
}

pub export fn state_load() void {
    var buf: [1100]u8 = undefined;
    const data = load(app.sidePath(&buf, files[cfg.slot])) orelse return app.notice("Slot {d} is empty", .{cfg.slot});
    defer c.SDL_free(data.ptr);
    restore(open(data) orelse return app.notice("Slot {d} was saved by another version of tinymd", .{cfg.slot}));
    app.notice("Loaded slot {d}", .{cfg.slot});
}

export fn state_delete() void {
    var buf: [1100]u8 = undefined;
    const path = app.sidePath(&buf, files[cfg.slot]);
    keep(path, 2);
    _ = c.SDL_RemovePath(path);
    changed(cfg.slot);
}

pub export fn state_unload() void {
    if (!state_can_unload) return;
    enter(&before);
    state_can_unload = false;
    app.notice("Back to before the load", .{});
}

pub export fn state_restore() void {
    const data = replaced orelse return;
    var buf: [1100]u8 = undefined;
    if (!write(app.sidePath(&buf, files[replaced_slot]), data)) return;
    dropReplaced();
    cfg.slot = replaced_slot;
    app.notice("Slot {d} is back", .{cfg.slot});
    changed(cfg.slot);
}

fn changed(slot: u8) void {
    sync.wrote(slot);
    if (c.ui_dialog()) scan(slot);
}

// changes the current slot
pub fn move(by: u8) void {
    cfg.slot = (cfg.slot + by) % @as(u8, c.SLOTS);
    c.app_changed();
    var date: [17]u8 = undefined;
    app.notice("Slot {d}: {s}", .{ cfg.slot, if (modified(cfg.slot)) |t| dateText(&date, t) else "empty" });
}

fn dateText(buf: *[17]u8, seconds: i64) [:0]const u8 {
    var t: c.SDL_DateTime = undefined;
    _ = c.SDL_TimeToDateTime(seconds * std.time.ns_per_s, &t, true);
    return app.printZ(buf, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{
        @as(u16, @intCast(t.year)), @as(u8, @intCast(t.month)), @as(u8, @intCast(t.day)), @as(u8, @intCast(t.hour)), @as(u8, @intCast(t.minute)),
    }) catch "";
}

export fn state_scan() void {
    if (state_pictures == null) state_pictures = c.SDL_CreateTexture(c.SDL_GetRendererFromTexture(app.shell.tex), c.SDL_PIXELFORMAT_ABGR8888, c.SDL_TEXTUREACCESS_STATIC, cell_w * 5, cell_h * 2);
    for (0..c.SLOTS) |i| scan(@intCast(i));
}

// reads one slot for the dialog
pub fn scan(slot: u8) void {
    const s = &state_list[slot];
    s.* = std.mem.zeroes(c.State);
    var buf: [1100]u8 = undefined;
    const data = load(app.sidePath(&buf, files[slot])) orelse return;
    defer c.SDL_free(data.ptr);
    _ = dateText(&s.date, modified(slot) orelse 0);
    s.kind = c.STATE_FOREIGN;
    const p = (open(data) orelse return).screen(false);
    s.kind = c.STATE_READY;
    // interlaced pictures have twice the lines, every second one is enough
    const step: usize = if (p.height > cell_h) 2 else 1;
    const at: c.SDL_Rect = .{ .x = slot % 5 * @as(c_int, cell_w), .y = slot / 5 * @as(c_int, cell_h), .w = @intCast(p.width), .h = @intCast(p.height / step) };
    _ = c.SDL_UpdateTexture(state_pictures, &at, p.pixels.ptr, @intCast(p.stride * step * 4));
    s.w = @floatFromInt(at.w);
    s.h = @floatFromInt(at.h);
}
