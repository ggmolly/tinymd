// runs the console against the clock and feeds the sound card
const std = @import("std");
const app = @import("app.zig");
const input = @import("input.zig");
const c = app.c;
const md = &app.md;
const debug = app.core.debug;

pub const defaults: c.Play = .{ .slot = 0 };

var acc: u64 = 0;

// a game was loaded or restarted
pub fn started() void {
    acc = 0;
}

// the player leaves the game: another one opens or the program quits
pub fn leaving() void {}

// plays `elapsed` nanoseconds of the game, returns how long until its next frame
pub fn run(elapsed: u64) u64 {
    if (app.rom == null or app.shell.paused or c.ui_dialog()) {
        acc = 0;
        return 16 * std.time.ns_per_ms;
    }
    acc += elapsed;
    const lines: f64 = if (md.pal) 313 else 262;
    const frame: u64 = @intFromFloat(3420 * lines * 1e9 / md.mclk());
    const ff = c.SDL_GetKeyboardState(null)[c.SDL_SCANCODE_TAB] and !c.ui_wants_keys();
    var n: u32 = 0;
    while (acc >= frame and n < 4 and !app.shell.paused) : (n += 1) {
        acc -= frame;
        input.read(&md.input);
        for (0..if (ff) 4 else 1) |_| runFrame();
        if (ff) {
            _ = c.SDL_ClearAudioStream(app.stream);
        } else {
            const a = md.audio();
            _ = c.SDL_PutAudioStreamData(app.stream, a.ptr, @intCast(a.len * 4));
        }
    }
    if (acc >= frame) acc = 0;
    // keep ~50 ms queued: play up to 0.5% faster or slower instead of drifting
    const target = md.sampleRate() * 0.05;
    const queued: f64 = @floatFromInt(@divTrunc(c.SDL_GetAudioStreamQueued(app.stream), 4));
    _ = c.SDL_SetAudioStreamFrequencyRatio(app.stream, @floatCast(1 + 0.005 * std.math.clamp((queued - target) / target, -1, 1)));
    return frame - acc;
}

fn runFrame() void {
    if (app.shell.paused) return;
    md.runFrame();
    if (debug.run.stopped == .none) return;
    debug.run.stopped = .none;
    app.shell.paused = true;
}

// true when the key was used
pub fn keyDown(k: c.SDL_Keycode) bool {
    switch (k) {
        c.SDLK_F5 => state_save(),
        c.SDLK_F8 => state_load(),
        c.SDLK_P => app.shell.paused = !app.shell.paused,
        else => return false,
    }
    return true;
}

export fn state_save() void {
    if (app.rom == null) return;
    var buf: [1100]u8 = undefined;
    const s = md.saveState();
    _ = c.SDL_SaveFile(app.sidePath(&buf, ".state"), s.ptr, s.len);
}

export fn state_load() void {
    if (app.rom == null) return;
    var buf: [1100]u8 = undefined;
    var size: usize = 0;
    const data = c.SDL_LoadFile(app.sidePath(&buf, ".state"), &size) orelse return;
    _ = md.loadState(@as([*]const u8, @ptrCast(data))[0..size]);
    c.SDL_free(data);
}
