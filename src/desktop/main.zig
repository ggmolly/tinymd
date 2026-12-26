// usage: tinymd [rom]
const std = @import("std");
const builtin = @import("builtin");
const app = @import("app.zig");
const settings = @import("settings.zig");
const rom = @import("rom.zig");
const input = @import("input.zig");
const play = @import("play.zig");
const states = @import("states.zig");
const sync = @import("sync.zig");
const cpu = @import("cpu.zig");
const memory = @import("memory.zig");
const video = @import("video.zig");
const sound = @import("sound.zig");
const log = @import("log.zig");
const core = app.core;
const c = app.c;
const md = &app.md;
const cfg = &app.cfg;

var cfg_path: [1024]u8 = undefined;
var layout_path: [1024]u8 = undefined;
var win: *c.SDL_Window = undefined;
var ren: *c.SDL_Renderer = undefined;
var tex: *c.SDL_Texture = undefined;
var running = true;
var saved: u64 = 0; // hash of the battery ram in the .srm file
var applied: struct { region: u8, fullscreen: bool } = undefined;
export var open_event: u32 = 0;

// minimal init, no stack tracing and sdl logging keep std's io runtime and dwarf parser out of the binary
pub const std_options: std.Options = .{ .allow_stack_tracing = false, .enable_segfault_handler = false, .signal_stack_size = null, .logFn = sdlLog };
pub const panic = std.debug.FullPanic(struct {
    fn call(msg: []const u8, _: ?usize) noreturn {
        c.SDL_Log("panic: %.*s", @as(c_int, @intCast(msg.len)), msg.ptr);
        std.process.abort();
    }
}.call);

fn sdlLog(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    c.SDL_Log("%s", (app.printZ(&buf, fmt, args) catch return).ptr);
}

pub fn main(init: std.process.Init.Minimal) !void {
    const args = try init.args.toSlice(std.heap.c_allocator);
    if (!c.SDL_Init(c.SDL_INIT_VIDEO | c.SDL_INIT_AUDIO | c.SDL_INIT_GAMEPAD)) return error.Sdl;
    defer c.SDL_Quit();
    open_event = c.SDL_RegisterEvents(1);

    const pref = c.SDL_GetPrefPath(null, "tinymd") orelse return error.Sdl;
    _ = try app.printZ(&cfg_path, "{s}settings.txt", .{std.mem.span(pref)});
    const layout = try app.printZ(&layout_path, "{s}layout.ini", .{std.mem.span(pref)});
    c.SDL_free(pref);
    cfg.volume = 8;
    cfg.log = log.defaults;
    input.defaults();
    cfg.play = play.defaults;
    cfg.sound = sound.defaults;
    settings.load(cfg_path[0..1023 :0], cfg);
    // a file edited by hand must not bring what the interface can't set
    cfg.volume = @min(cfg.volume, 10);
    for (&cfg.controls.players) |*p| p.gamepad = @min(p.gamepad, 8);
    cfg.play.ahead = @min(cfg.play.ahead, 4);
    cfg.play.rewind = @min(cfg.play.rewind, 256);
    cfg.sound.fm = @min(cfg.sound.fm, 200);
    cfg.sound.psg = @min(cfg.sound.psg, 200);
    for (&cfg.sound.eq) |*db| db.* = std.math.clamp(db.*, -12, 12);
    core.debug.md = md;
    md.init(&.{}, config()); // the panels show a console without a game

    // nvidia's opengl shows nothing when video memory is nearly full, and vulkan with vsync hangs while the window is hidden
    // so linux uses vulkan without vsync, and the main loop sleeps between frames instead
    const linux = builtin.os.tag == .linux;
    if (linux) _ = c.SDL_SetHint(c.SDL_HINT_RENDER_DRIVER, "vulkan,opengl,opengles2,software");
    // a 3x picture under the 22 pixels of the menu bar
    if (!c.SDL_CreateWindowAndRenderer("tinymd", 960, 720 + 22, c.SDL_WINDOW_RESIZABLE, @ptrCast(&win), @ptrCast(&ren))) return error.Sdl;
    _ = c.SDL_SetWindowMinimumSize(win, 320, 240);
    _ = c.SDL_SetRenderVSync(ren, @intFromBool(!linux));
    _ = c.SDL_SetRenderDrawBlendMode(ren, c.SDL_BLENDMODE_BLEND);
    // one texture big enough for any vdp picture incl. interlace
    tex = c.SDL_CreateTexture(ren, c.SDL_PIXELFORMAT_ABGR8888, c.SDL_TEXTUREACCESS_STREAMING, 512, 1024) orelse return error.Sdl;
    _ = c.SDL_SetTextureScaleMode(tex, c.SDL_SCALEMODE_NEAREST);
    app.shell.tex = tex;
    app.stream = c.SDL_OpenAudioDeviceStream(c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &audioSpec(53267), null, null) orelse return error.Sdl;
    _ = c.SDL_ResumeAudioStreamDevice(app.stream);
    applied = .{ .region = cfg.region, .fullscreen = false };
    apply();

    c.ui_init(win, ren, layout);
    if (args.len > 1) load(args[1]);
    var last = c.SDL_GetTicksNS();
    var sram_timer: u64 = 0;
    while (running) {
        var e: c.SDL_Event = undefined;
        while (c.SDL_PollEvent(&e)) event(&e);
        inline for (.{ cpu, memory, video, sound, log }) |part| part.update();
        core.debug.update();
        if (sync.update()) {
            start();
            states.opened();
        }
        const now = c.SDL_GetTicksNS();
        const next = now + play.run(now - last);
        sram_timer += now - last;
        last = now;
        if (sram_timer > 3 * std.time.ns_per_s) {
            sram_timer = 0;
            flushSram();
        }
        draw();
        if (linux) c.SDL_DelayPrecise(next -| c.SDL_GetTicksNS());
    }
    if (app.rom == null) return;
    flushSram();
    play.leaving();
}

fn audioSpec(rate: f64) c.SDL_AudioSpec {
    return .{ .format = c.SDL_AUDIO_S16, .channels = 2, .freq = @intFromFloat(@round(rate)) };
}

fn load(path: [:0]const u8) void {
    // the recent list outlives the folder the player was started from
    var full: [1024]u8 = undefined;
    if (!std.fs.path.isAbsolute(path)) if (c.SDL_GetCurrentDirectory()) |dir| {
        defer c.SDL_free(dir);
        return load(app.printZ(&full, "{s}{s}", .{ dir, path }) catch return);
    };
    if (path.len >= @sizeOf(c.Text)) return;
    const data = rom.open(path) orelse return;
    // files of the old game are named after its path, so write them before changing it
    if (app.rom) |r| {
        flushSram();
        play.leaving();
        std.heap.c_allocator.free(r);
    }
    app.rom = data;
    app.setPath(path);
    remember(path);
    _ = c.SDL_SetWindowTitle(win, path[if (std.mem.lastIndexOfAny(u8, path, "/\\")) |i| i + 1 else 0..]);
    start();
    play.opened();
    log.loaded(path);
}

// moves the game to the top of the recent list
fn remember(path: []const u8) void {
    var new = std.mem.zeroes(c.Text);
    @memcpy(std.mem.asBytes(&new)[0..path.len], path);
    const list = &cfg.recent;
    var i: usize = 0;
    while (i < list.len - 1 and !std.mem.eql(u8, std.mem.sliceTo(std.mem.asBytes(&list[i]), 0), path)) i += 1;
    while (i > 0) : (i -= 1) list[i] = list[i - 1];
    list[0] = new;
    settings.save(cfg_path[0..1023 :0], cfg);
}

fn start() void {
    md.init(app.rom.?, config());
    var buf: [1100]u8 = undefined;
    var size: usize = 0;
    if (c.SDL_LoadFile(app.sidePath(&buf, ".srm"), &size)) |data| {
        const sram = md.saveRam();
        const n = @min(size, sram.len);
        @memcpy(sram[0..n], @as([*]const u8, @ptrCast(data))[0..n]);
        c.SDL_free(data);
    }
    saved = std.hash.Fnv1a_64.hash(md.saveRam());
    _ = c.SDL_ClearAudioStream(app.stream);
    _ = c.SDL_SetAudioStreamFormat(app.stream, &audioSpec(md.sampleRate()), null);
    app.shell.rom = true;
    app.shell.paused = false;
    play.started();
}

fn config() core.Config {
    return .{ .region = std.enums.fromInt(core.Region, cfg.region) orelse .auto, .ports = input.ports(), .sound = sound.config() };
}

fn flushSram() void {
    if (app.rom == null or !md.sram_dirty) return;
    var buf: [1100]u8 = undefined;
    const sram = md.saveRam();
    // games write the same bytes again when they start, the date of the file must not follow
    const hash = std.hash.Fnv1a_64.hash(sram);
    md.sram_dirty = hash != saved and !c.SDL_SaveFile(app.sidePath(&buf, ".srm"), sram.ptr, sram.len);
    if (hash == saved or md.sram_dirty) return;
    saved = hash;
    sync.wrote(states.srm);
}

fn apply() void {
    md.cfg = config();
    _ = c.SDL_SetAudioStreamGain(app.stream, @as(f32, @floatFromInt(cfg.volume)) / 10);
    if (applied.fullscreen != cfg.fullscreen) _ = c.SDL_SetWindowFullscreen(win, cfg.fullscreen);
    if (applied.region != cfg.region and app.rom != null) {
        flushSram();
        start();
    }
    applied = .{ .region = cfg.region, .fullscreen = cfg.fullscreen };
}

export fn app_changed() void {
    apply();
    settings.save(cfg_path[0..1023 :0], cfg);
}

export fn app_load(path: [*:0]const u8) void {
    // the recent list moves while loading, and the path may point into it
    var copy: c.Text = undefined;
    const p = app.printZ(std.mem.asBytes(&copy), "{s}", .{path}) catch return;
    load(p);
}

export fn app_reset() void {
    if (app.rom != null) md.reset();
}

export fn app_quit() void {
    running = false;
}

fn event(e: *const c.SDL_Event) void {
    if (c.ui_event(e)) return;
    input.event(e);
    if (e.type == open_event) {
        defer c.SDL_free(e.user.data1);
        return load(std.mem.span(@as([*:0]const u8, @ptrCast(e.user.data1))));
    }
    switch (e.type) {
        c.SDL_EVENT_QUIT => running = false,
        c.SDL_EVENT_DROP_FILE => load(std.mem.span(e.drop.data)),
        c.SDL_EVENT_KEY_DOWN => keyDown(&e.key),
        else => {},
    }
}

fn keyDown(e: *const c.SDL_KeyboardEvent) void {
    const k = e.key;
    const mod = e.mod;
    if (k == c.SDLK_F11 or (k == c.SDLK_RETURN and mod & c.SDL_KMOD_ALT != 0)) {
        cfg.fullscreen = !cfg.fullscreen;
        return app_changed();
    }
    if (k == c.SDLK_ESCAPE) return if (input.recording != null) input.controls_record(-1, 0) else c.ui_menu();
    if (c.ui_dialog() or c.ui_wants_keys()) return;
    if (k == c.SDLK_O and mod & (c.SDL_KMOD_CTRL | c.SDL_KMOD_GUI) != 0) return c.ui_open();
    if (app.rom == null or input.uses(e.scancode) or cpu.keyDown(k, mod)) return;
    play.keyDown(k, mod, e.repeat);
}

fn draw() void {
    _ = c.SDL_SetRenderDrawColor(ren, 0, 0, 0, 255);
    _ = c.SDL_RenderClear(ren);
    if (app.rom != null) {
        const s = play.picture().screen(cfg.borders);
        _ = c.SDL_UpdateTexture(tex, &.{ .w = @intCast(s.width), .h = @intCast(s.height) }, s.pixels.ptr, @intCast(s.stride * 4));
        app.shell.w = @floatFromInt(s.width);
        app.shell.h = @floatFromInt(s.height);
        // interlaced pictures have twice the lines at the same display height
        app.shell.lines = if (s.height > 300) app.shell.h / 2 else app.shell.h;
    }
    c.ui_frame();
    _ = c.SDL_RenderPresent(ren);
}

test {
    _ = .{ settings, rom, input, play, states, sync, cpu, memory, video, sound, log };
}
