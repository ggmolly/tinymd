// runs the console against the clock and feeds the sound card
const std = @import("std");
const app = @import("app.zig");
const input = @import("input.zig");
const memory = @import("memory.zig");
const rewind = @import("rewind.zig");
const states = @import("states.zig");
const sync = @import("sync.zig");
const c = app.c;
const md = &app.md;
const debug = app.core.debug;

pub const defaults: c.Play = .{ .rewind = 64 };

var acc: u64 = 0;
export var play_speed: u16 = 100;
export const play_speeds: [c.SPEEDS]u16 = .{ 25, 50, 75, 100, 125, 150, 200, 300, 400 };
var heard: u64 = 100; // speed of the sound in the queue
var ahead: app.core.Md = undefined; // the console some frames later, the real one never sees it
var shown: *const app.core.Md = md;

// a game was loaded or restarted
pub fn started() void {
    acc = 0;
    shown = md;
    rewind.clear();
    jumped();
}

// the console went to another time, so the calls the debugger followed are not on its stack anymore
pub fn jumped() void {
    for (&debug.trace.tracks) |*t| t.live = false;
}

pub fn opened() void {
    states.opened();
    sync.opened();
}

// the player leaves the game: another one opens or the program quits
pub fn leaving() void {
    states.leaving();
    sync.leaving();
}

// the console to draw
pub fn picture() *const app.core.Md {
    return shown;
}

// plays `elapsed` nanoseconds of the game, returns how long until its next frame
pub fn run(elapsed: u64) u64 {
    const held = c.SDL_GetKeyboardState(null);
    const keys = !c.ui_wants_keys() and !c.controls_typing();
    const back = keys and held[c.SDL_SCANCODE_BACKSPACE] and !input.uses(c.SDL_SCANCODE_BACKSPACE);
    if (app.rom == null or c.ui_dialog() or (app.shell.paused and !back)) {
        acc = 0;
        shown = md;
        return 16 * std.time.ns_per_ms;
    }
    const speed: u64 = if (keys and held[c.SDL_SCANCODE_TAB] and !input.uses(c.SDL_SCANCODE_TAB)) 400 else play_speed;
    const lines: f64 = if (md.pal) 313 else 262;
    const frame: u64 = @intFromFloat(3420 * lines * 1e9 / md.mclk());
    // the screen is drawn once for each group of frames
    const group = @max(1, speed / 100);
    if (back or speed != heard) _ = c.SDL_ClearAudioStream(app.stream);
    heard = speed;
    acc += elapsed * speed / 100;
    var n: u32 = 0;
    while (acc >= frame and n < 4 * group and (back or !app.shell.paused)) : (n += 1) {
        acc -= frame;
        if (back) {
            shown = md;
            rewind.back();
            continue;
        }
        input.read(&md.input);
        playFrame();
        const a = md.audio();
        _ = c.SDL_PutAudioStreamData(app.stream, a.ptr, @intCast(a.len * 4));
    }
    if (acc >= frame) acc = 0;
    if (n > 0 and !back and !app.shell.paused) lookAhead(app.cfg.play.ahead);
    // keep ~50 ms and at least two frames queued: play up to 0.5% faster or slower instead of drifting
    const rate = @as(f64, @floatFromInt(speed)) / 100;
    const target = md.sampleRate() * @max(0.05 * rate, 0.034);
    const queued: f64 = @floatFromInt(@divTrunc(c.SDL_GetAudioStreamQueued(app.stream), 4));
    _ = c.SDL_SetAudioStreamFrequencyRatio(app.stream, @floatCast(rate * (1 + 0.005 * std.math.clamp((queued - target) / target, -1, 1))));
    return @min(frame, (frame * group - acc) * 100 / speed);
}

fn playFrame() void {
    const in = md.input;
    md.runFrame();
    memory.frame();
    shown = md;
    if (debug.run.stopped == .none) return rewind.push(&in);
    debug.run.stopped = .none;
    app.shell.paused = true;
}

// a frame that is not part of the game's own time, so the debugger must not see it
pub fn hiddenFrame(m: *app.core.Md) void {
    const want = debug.want;
    defer debug.want = want;
    debug.want = .{};
    m.runFrame();
}

// games answer the pad some frames late: shows the picture they will draw `n` frames later with the same input
fn lookAhead(n: u8) void {
    if (n == 0) return;
    ahead = md.*;
    for (0..n) |_| hiddenFrame(&ahead);
    shown = &ahead;
}

pub fn keyDown(k: c.SDL_Keycode, mod: c.SDL_Keymod, repeat: bool) void {
    switch (k) {
        c.SDLK_PERIOD => return play_step(),
        c.SDLK_COMMA => return play_back(),
        else => if (repeat) return,
    }
    const shift = mod & c.SDL_KMOD_SHIFT != 0;
    switch (k) {
        c.SDLK_F5 => if (shift) states.state_restore() else states.state_save(),
        c.SDLK_F8 => if (shift) states.state_unload() else states.state_load(),
        c.SDLK_F6 => states.move(c.SLOTS - 1),
        c.SDLK_F7 => states.move(1),
        c.SDLK_P => app.shell.paused = !app.shell.paused,
        c.SDLK_MINUS => changeSpeed(false),
        c.SDLK_EQUALS => changeSpeed(true),
        else => {},
    }
}

fn changeSpeed(up: bool) void {
    const i = std.mem.indexOfScalar(u16, &play_speeds, play_speed).?;
    play_speed = play_speeds[if (up) @min(i + 1, play_speeds.len - 1) else i -| 1];
    app.notice("Speed {d}%", .{play_speed});
}

export fn play_step() void {
    app.shell.paused = true;
    input.read(&md.input);
    playFrame();
}

export fn play_back() void {
    app.shell.paused = true;
    rewind.back();
}

// counts in d0 and writes it to ram and to the background colour, with what the pads and the light gun say
const test_program = [_]u16{
    0x33fc, 0x8144, 0x00c0, 0x0004, // move.w #$8144,$c00004
    0x33fc, 0x8006, 0x00c0, 0x0004, // move.w #$8006,$c00004, the gun stops the hv counter
    0x13fc, 0x0080, 0x00a1, 0x000b, // move.b #$80,$a1000b
    0x5240, // addq.w #1,d0
    0x33c0, 0x00ff, 0x0000, // move.w d0,$ff0000
    0x23fc, 0xc000, 0x0000, 0x00c0, 0x0004, // move.l #$c0000000,$c00004
    0x33c0, 0x00c0, 0x0000, // move.w d0,$c00000
    0x13f9, 0x00a1, 0x0003, 0x00ff, 0x0002, // move.b $a10003,$ff0002
    0x33f9, 0x00c0, 0x0008, 0x00ff, 0x0004, // move.w $c00008,$ff0004
    0x60d2, // bra.s the addq
};

fn testInput(frame: usize) void {
    const n: u8 = @truncate(frame);
    const in = &md.input;
    @memset(std.mem.asBytes(in), 0);
    in.pads = @splat(@as(u16, n / 7) *% 0x9e5 & 0xfff);
    in.mouse.dx = n & 15;
    in.mouse.dy = -3;
    in.mouse.buttons = n >> 4 & 1;
    for (&in.gun) |*g| {
        g.x = n;
        g.y = 100;
        g.buttons = n >> 3 & 1;
    }
    in.keys[0] = .{ .code = 4 + n % 26, .down = n & 2 != 0 };
    in.notes[0] = .{ .note = 60, .velocity = n };
    in.nkeys = n & 1;
    in.nnotes = n & 1;
}

fn testDebugger(breaks: []const debug.breaks.Break) !void {
    debug.breaks.n = 0;
    for (breaks) |b| try std.testing.expect(debug.breaks.add(b));
    const on = breaks.len != 0;
    debug.trace.show = .{ .history = on, .calls = on, .profile = on };
    debug.update();
}

// all the debugger knows of the frames played
fn testSeen() struct { @TypeOf(debug.pc), u32, u32, u64, u32, debug.run.Reason } {
    const t = &debug.trace;
    return .{ debug.pc, t.m68k.n, t.z80.n, t.tracks[0].last.clock, debug.breaks.list[0].hits, debug.run.stopped };
}

// frames with run-ahead, some of them undone and played again, against the same frames alone
fn testSame(rom: []const u8, ports: [2]app.core.port.Device, frames: usize) !void {
    const gpa = std.testing.allocator;
    const alone = try gpa.create(app.core.Md);
    defer gpa.destroy(alone);
    const sound = try gpa.alloc(u64, frames);
    defer gpa.free(sound);
    // the bytes between the fields are compared too
    @memset(std.mem.asBytes(md), 0);
    md.init(rom, .{ .ports = ports });
    for (sound, 0..) |*s, i| {
        testInput(i);
        md.runFrame();
        s.* = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(md.audio()));
    }
    @memcpy(std.mem.asBytes(alone), md.saveState());

    @memset(std.mem.asBytes(md), 0);
    md.init(rom, .{ .ports = ports });
    started();
    debug.md = md;
    // a breakpoint and a watch that nothing reaches, and all of the trace
    try testDebugger(&.{ .{ .lo = 1, .hi = 1 }, .{ .lo = 0x7fffff, .hi = 0x7fffff, .kind = 6 } });
    defer testDebugger(&.{}) catch unreachable;
    defer app.shell.paused = false;
    var i: usize = 0;
    var undone: usize = 0;
    while (i < frames) : (i += 1) {
        testInput(i);
        playFrame();
        try std.testing.expectEqual(sound[i], std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(md.audio())));
        const seen = testSeen();
        lookAhead(4);
        try std.testing.expectEqual(md.vdp.frame + 4, picture().vdp.frame);
        try std.testing.expectEqual(seen, testSeen());
        if (i % 29 != 28 or i == undone) continue;
        undone = i;
        // the debugger stops in the middle of the next frame, going back returns to its start
        const frame = md.vdp.frame;
        const clock = md.clock;
        debug.run.go(.m68k, .line, 0);
        playFrame();
        debug.run.hold();
        const stopped = testSeen();
        rewind.back();
        try std.testing.expectEqual(clock, md.clock);
        for (0..9) |_| rewind.back();
        try std.testing.expectEqual(frame - 9, md.vdp.frame);
        try std.testing.expectEqual(stopped, testSeen());
        i -= 9;
    }
    // two fields are not the console's: going back copies the settings, and wants the battery save written again
    try std.testing.expectEqualDeep(alone.cfg, md.cfg);
    @memcpy(std.mem.asBytes(&md.cfg), std.mem.asBytes(&alone.cfg));
    md.sram_dirty = alone.sram_dirty;
    try std.testing.expect(std.mem.eql(u8, alone.saveState(), md.saveState()));
}

fn testRom() [0x400]u8 {
    var rom: [0x400]u8 = @splat(0);
    for ([_]u16{ 0x00ff, 0xff00, 0, 0x200 }, 0..) |w, i| std.mem.writeInt(u16, rom[i * 2 ..][0..2], w, .big);
    for (test_program, 0..) |w, i| std.mem.writeInt(u16, rom[0x200 + i * 2 ..][0..2], w, .big);
    return rom;
}

test "breakpoints and watches only stop the frames of the game" {
    app.cfg.play.rewind = 1;
    defer app.shell.paused = false;
    defer testDebugger(&.{}) catch unreachable;
    const rom = testRom();
    // the addq, then what the move after it writes, both reached many times per frame
    for ([_]debug.breaks.Break{ .{ .lo = 0x218, .hi = 0x218 }, .{ .lo = 0xff0000, .hi = 0xff0001, .kind = 4 } }) |b| {
        try testDebugger(&.{});
        md.init(&rom, .{});
        started();
        debug.md = md;
        for (0..5) |_| playFrame();
        const start = md.clock;
        try testDebugger(&.{b});
        var clock: u64 = 0;
        // stopped, back to the start of the frame, and stopped again at the same place
        for (0..2) |_| {
            app.shell.paused = false;
            playFrame();
            try std.testing.expect(app.shell.paused and md.clock > start);
            if (clock != 0) try std.testing.expectEqual(clock, md.clock);
            clock = md.clock;
            const seen = testSeen();
            lookAhead(4);
            try std.testing.expectEqual(md.vdp.frame + 4, picture().vdp.frame);
            rewind.back();
            try std.testing.expectEqual(start, md.clock);
            try std.testing.expectEqual(seen, testSeen());
            debug.run.hold(); // as the player does while paused
        }
        try std.testing.expectEqual(2, debug.breaks.list[0].hits);
    }
}

test "run-ahead, rewind and the frames played again leave the game as it would be without them" {
    // small, so that the oldest frames are dropped
    app.cfg.play.rewind = 1;
    const rom = testRom();
    try testSame(&rom, .{ .pad3, .pad6 }, 60);
    try testSame(&rom, .{ .keyboard, .piano }, 60);
    try testSame(&rom, .{ .mouse, .justifier }, 60);
    try std.testing.expect(md.vdp.hv_latch != 0);
    // the games are not in the repository, and too slow for a debug build
    if (@import("builtin").mode == .debug) return;
    for ([_]struct { [:0]const u8, [2]app.core.port.Device }{
        .{ "demo/titan-overdrive2.bin", .{ .pad6, .pad3 } },
        .{ "demo/titan-md-niccc2000.bin", .{ .pad6, .pad3 } },
        .{ "demo/remute-redeyes.bin", .{ .mouse, .menacer } },
        .{ "homebrew/genesis-megatetris-1.0.0.bin", .{ .pad6, .justifier } },
        .{ "homebrew/cave-story-md-en.gen", .{ .pad3, .menacer } },
        .{ "test/md-input-mouse.bin", .{ .mouse, .mouse } },
        .{ "test/keyboard-test.bin", .{ .pad3, .keyboard } },
    }) |game| {
        var buf: [64]u8 = undefined;
        const data = states.load(try app.printZ(&buf, "roms/{s}", .{game[0]})) orelse continue;
        defer c.SDL_free(data.ptr);
        try testSame(data, game[1], 1000);
    }
}
