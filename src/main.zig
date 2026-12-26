// usage: tinymd [rom]
const std = @import("std");
const builtin = @import("builtin");
const core = @import("md");
const c = @import("sdl");

var md: core.Md = undefined;
var rom: ?[]u8 = null;
var rom_path: [1024]u8 = undefined;
var rom_len: usize = 0;
var cfg_path: [1024]u8 = undefined;

var win: *c.SDL_Window = undefined;
var ren: *c.SDL_Renderer = undefined;
var tex: *c.SDL_Texture = undefined;
var stream: *c.SDL_AudioStream = undefined;
var pads: [2]?*c.SDL_Gamepad = .{ null, null };
var running = true;
var paused = false;
var menu: ?Item = null;

const Settings = struct {
    region: core.Region = .auto,
    six: bool = true,
    borders: bool = false,
    fit: bool = false,
    fullscreen: bool = false,
    volume: u4 = 8,
};
var cfg: Settings = .{};

const Item = enum { resume_game, save_state, load_state, reset, region, controller, borders, scaling, fullscreen, volume, quit };

// minimal init, no stack tracing and sdl logging keep std's io runtime and dwarf parser out of the binary
pub const std_options: std.Options = .{ .allow_stack_tracing = false, .enable_segfault_handler = false, .signal_stack_size = null, .logFn = log };
pub const panic = std.debug.FullPanic(struct {
    fn call(msg: []const u8, _: ?usize) noreturn {
        c.SDL_Log("panic: %.*s", @as(c_int, @intCast(msg.len)), msg.ptr);
        std.process.abort();
    }
}.call);

fn log(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    c.SDL_Log("%s", (printZ(&buf, fmt, args) catch return).ptr);
}

pub fn main(init: std.process.Init.Minimal) !void {
    const args = try init.args.toSlice(std.heap.c_allocator);
    if (!c.SDL_Init(c.SDL_INIT_VIDEO | c.SDL_INIT_AUDIO | c.SDL_INIT_GAMEPAD)) return error.Sdl;
    defer c.SDL_Quit();

    const pref = c.SDL_GetPrefPath(null, "tinymd") orelse return error.Sdl;
    _ = try printZ(&cfg_path, "{s}settings.txt", .{std.mem.span(pref)});
    c.SDL_free(pref);
    loadSettings();

    // nvidia's opengl shows nothing when video memory is nearly full, and vulkan with vsync hangs while the window is hidden
    // so linux uses vulkan without vsync, and the main loop sleeps between frames instead
    const linux = builtin.os.tag == .linux;
    if (linux) _ = c.SDL_SetHint(c.SDL_HINT_RENDER_DRIVER, "vulkan,opengl,opengles2,software");
    if (!c.SDL_CreateWindowAndRenderer("tinymd", 960, 720, c.SDL_WINDOW_RESIZABLE, @ptrCast(&win), @ptrCast(&ren))) return error.Sdl;
    _ = c.SDL_SetRenderVSync(ren, @intFromBool(!linux));
    _ = c.SDL_SetRenderDrawBlendMode(ren, c.SDL_BLENDMODE_BLEND);
    _ = c.SDL_SetWindowFullscreen(win, cfg.fullscreen);
    // one texture big enough for any vdp picture incl. interlace
    tex = c.SDL_CreateTexture(ren, c.SDL_PIXELFORMAT_ABGR8888, c.SDL_TEXTUREACCESS_STREAMING, 512, 1024) orelse return error.Sdl;
    _ = c.SDL_SetTextureScaleMode(tex, c.SDL_SCALEMODE_NEAREST);
    stream = c.SDL_OpenAudioDeviceStream(c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &audioSpec(53267), null, null) orelse return error.Sdl;
    _ = c.SDL_SetAudioStreamGain(stream, @as(f32, @floatFromInt(cfg.volume)) / 10);
    _ = c.SDL_ResumeAudioStreamDevice(stream);

    if (args.len > 1) load(args[1]);
    var last = c.SDL_GetTicksNS();
    var acc: u64 = 0;
    var sram_timer: u64 = 0;
    while (running) {
        var e: c.SDL_Event = undefined;
        while (c.SDL_PollEvent(&e)) event(&e);
        const now = c.SDL_GetTicksNS();
        acc += now - last;
        sram_timer += now - last;
        last = now;
        var next = now + 16 * std.time.ns_per_ms;
        if (rom != null and menu == null and !paused) {
            const lines: f64 = if (md.pal) 313 else 262;
            const frame_ns: u64 = @intFromFloat(3420 * lines * 1e9 / md.mclk());
            const ff = c.SDL_GetKeyboardState(null)[c.SDL_SCANCODE_TAB];
            var n: u32 = 0;
            while (acc >= frame_ns and n < 4) : (n += 1) {
                acc -= frame_ns;
                md.pads = readPads();
                if (ff) {
                    for (0..4) |_| md.runFrame();
                    _ = c.SDL_ClearAudioStream(stream);
                } else {
                    md.runFrame();
                    const a = md.audio();
                    _ = c.SDL_PutAudioStreamData(stream, a.ptr, @intCast(a.len * 4));
                }
            }
            if (acc >= frame_ns) acc = 0;
            next = now + frame_ns - acc;
            // keep ~50 ms queued: play up to 0.5% faster or slower instead of drifting
            const target = md.sampleRate() * 0.05;
            const queued: f64 = @floatFromInt(@divTrunc(c.SDL_GetAudioStreamQueued(stream), 4));
            _ = c.SDL_SetAudioStreamFrequencyRatio(stream, @floatCast(1 + 0.005 * std.math.clamp((queued - target) / target, -1, 1)));
        } else acc = 0;
        if (sram_timer > 3 * std.time.ns_per_s) {
            sram_timer = 0;
            flushSram();
        }
        draw();
        if (linux) c.SDL_DelayPrecise(next -| c.SDL_GetTicksNS());
    }
    flushSram();
}

fn audioSpec(rate: f64) c.SDL_AudioSpec {
    return .{ .format = c.SDL_AUDIO_S16, .channels = 2, .freq = @intFromFloat(@round(rate)) };
}

fn load(path: [:0]const u8) void {
    if (path.len > rom_path.len) return;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path, &size) orelse return;
    // the old game's save file is named after rom_path, so flush before changing it
    flushSram();
    if (rom) |r| c.SDL_free(r.ptr);
    rom = @as([*]u8, @ptrCast(data))[0..size];
    @memcpy(rom_path[0..path.len], path);
    rom_len = path.len;
    _ = c.SDL_SetWindowTitle(win, path[if (std.mem.lastIndexOfAny(u8, path, "/\\")) |i| i + 1 else 0..]);
    start();
}

fn start() void {
    md.init(rom.?, cfg.region);
    md.six_button = cfg.six;
    var buf: [1040]u8 = undefined;
    var size: usize = 0;
    if (c.SDL_LoadFile(sidePath(&buf, ".srm"), &size)) |data| {
        const sram = md.saveRam();
        @memcpy(sram[0..@min(size, sram.len)], @as([*]const u8, @ptrCast(data))[0..@min(size, sram.len)]);
        c.SDL_free(data);
    }
    _ = c.SDL_ClearAudioStream(stream);
    _ = c.SDL_SetAudioStreamFormat(stream, &audioSpec(md.sampleRate()), null);
    paused = false;
}

fn sidePath(buf: []u8, ext: []const u8) [:0]const u8 {
    return printZ(buf, "{s}{s}", .{ rom_path[0..rom_len], ext }) catch unreachable;
}

fn flushSram() void {
    if (rom == null or !md.sram_dirty) return;
    var buf: [1040]u8 = undefined;
    const sram = md.saveRam();
    md.sram_dirty = !c.SDL_SaveFile(sidePath(&buf, ".srm"), sram.ptr, sram.len);
}

fn saveState() void {
    if (rom == null) return;
    var buf: [1040]u8 = undefined;
    const s = md.saveState();
    _ = c.SDL_SaveFile(sidePath(&buf, ".state"), s.ptr, s.len);
}

fn loadState() void {
    if (rom == null) return;
    var buf: [1040]u8 = undefined;
    var size: usize = 0;
    const data = c.SDL_LoadFile(sidePath(&buf, ".state"), &size) orelse return;
    _ = md.loadState(@as([*]const u8, @ptrCast(data))[0..size]);
    c.SDL_free(data);
}

fn loadSettings() void {
    var size: usize = 0;
    const data = c.SDL_LoadFile(&cfg_path, &size) orelse return;
    defer c.SDL_free(data);
    var lines = std.mem.tokenizeScalar(u8, @as([*]const u8, @ptrCast(data))[0..size], '\n');
    while (lines.next()) |line| {
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const name = it.next() orelse continue;
        const v = std.fmt.parseInt(u8, it.next() orelse continue, 10) catch continue;
        inline for (@typeInfo(Settings).@"struct".field_names) |f| if (std.mem.eql(u8, name, f)) {
            @field(cfg, f) = switch (@FieldType(Settings, f)) {
                bool => v != 0,
                core.Region => std.enums.fromInt(core.Region, v) orelse .auto,
                else => @intCast(@min(v, 10)),
            };
        };
    }
}

fn saveSettings() void {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    inline for (@typeInfo(Settings).@"struct".field_names) |f| {
        const v = @field(cfg, f);
        w.print("{s} {d}\n", .{ f, switch (@FieldType(Settings, f)) {
            bool => @intFromBool(v),
            core.Region => @backingInt(v),
            else => v,
        } }) catch unreachable;
    }
    _ = c.SDL_SaveFile(&cfg_path, &buf, w.end);
}

fn readPads() [2]core.Buttons {
    const k = c.SDL_GetKeyboardState(null);
    const kb: core.Buttons = .{
        .up = k[c.SDL_SCANCODE_UP],
        .down = k[c.SDL_SCANCODE_DOWN],
        .left = k[c.SDL_SCANCODE_LEFT],
        .right = k[c.SDL_SCANCODE_RIGHT],
        .a = k[c.SDL_SCANCODE_Z],
        .b = k[c.SDL_SCANCODE_X],
        .c = k[c.SDL_SCANCODE_C],
        .x = k[c.SDL_SCANCODE_A],
        .y = k[c.SDL_SCANCODE_S],
        .z = k[c.SDL_SCANCODE_D],
        .start = k[c.SDL_SCANCODE_RETURN],
        .mode = k[c.SDL_SCANCODE_RSHIFT],
    };
    return .{ @bitCast(@as(u12, @bitCast(kb)) | @as(u12, @bitCast(padButtons(pads[0])))), padButtons(pads[1]) };
}

fn padButtons(pad: ?*c.SDL_Gamepad) core.Buttons {
    const g = pad orelse return .{};
    const dead = 12000;
    const x = c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_LEFTX);
    const y = c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_LEFTY);
    const back = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_BACK);
    const st = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_START);
    return .{
        .up = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_DPAD_UP) or y < -dead,
        .down = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_DPAD_DOWN) or y > dead,
        .left = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_DPAD_LEFT) or x < -dead,
        .right = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_DPAD_RIGHT) or x > dead,
        .a = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_WEST),
        .b = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_SOUTH),
        .c = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_EAST),
        .x = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_LEFT_SHOULDER),
        .y = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_NORTH),
        .z = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER),
        // back+start opens the menu, so neither reaches the game while both are held
        .start = st and !back,
        .mode = back and !st,
    };
}

fn event(e: *const c.SDL_Event) void {
    switch (e.type) {
        c.SDL_EVENT_QUIT => running = false,
        c.SDL_EVENT_DROP_FILE => load(std.mem.span(e.drop.data)),
        c.SDL_EVENT_GAMEPAD_ADDED => for (&pads) |*p| if (p.* == null) {
            p.* = c.SDL_OpenGamepad(e.gdevice.which);
            break;
        },
        c.SDL_EVENT_GAMEPAD_REMOVED => for (&pads) |*p| if (p.* != null and c.SDL_GetGamepadID(p.*) == e.gdevice.which) {
            c.SDL_CloseGamepad(p.*);
            p.* = null;
        },
        c.SDL_EVENT_GAMEPAD_BUTTON_DOWN => {
            const b = e.gbutton.button;
            const g = c.SDL_GetGamepadFromID(e.gbutton.which);
            if (menu == null) {
                if ((b == c.SDL_GAMEPAD_BUTTON_START and c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_BACK)) or
                    (b == c.SDL_GAMEPAD_BUTTON_BACK and c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_START))) menu = .resume_game;
            } else switch (b) {
                c.SDL_GAMEPAD_BUTTON_DPAD_UP => move(-1),
                c.SDL_GAMEPAD_BUTTON_DPAD_DOWN => move(1),
                c.SDL_GAMEPAD_BUTTON_DPAD_LEFT => act(-1),
                c.SDL_GAMEPAD_BUTTON_DPAD_RIGHT => act(1),
                c.SDL_GAMEPAD_BUTTON_SOUTH => act(0),
                c.SDL_GAMEPAD_BUTTON_EAST, c.SDL_GAMEPAD_BUTTON_BACK => menu = null,
                else => {},
            }
        },
        c.SDL_EVENT_KEY_DOWN => {
            const k = e.key.key;
            if (k == c.SDLK_F11 or (k == c.SDLK_RETURN and e.key.mod & c.SDL_KMOD_ALT != 0)) return toggleFullscreen();
            if (k == c.SDLK_ESCAPE) {
                menu = if (menu == null) .resume_game else null;
            } else if (menu != null) {
                switch (k) {
                    c.SDLK_UP => move(-1),
                    c.SDLK_DOWN => move(1),
                    c.SDLK_LEFT => act(-1),
                    c.SDLK_RIGHT => act(1),
                    c.SDLK_RETURN, c.SDLK_SPACE => act(0),
                    else => {},
                }
            } else if (!e.key.repeat) {
                switch (k) {
                    c.SDLK_F5 => saveState(),
                    c.SDLK_F8 => loadState(),
                    c.SDLK_P => paused = !paused,
                    else => {},
                }
            }
        },
        else => {},
    }
}

fn toggleFullscreen() void {
    cfg.fullscreen = !cfg.fullscreen;
    _ = c.SDL_SetWindowFullscreen(win, cfg.fullscreen);
    saveSettings();
}

fn move(d: i8) void {
    const n: i8 = @typeInfo(Item).@"enum".field_names.len;
    menu = @fromBackingInt(@intCast(@mod(@as(i8, @backingInt(menu.?)) + d, n)));
}

// d is -1/+1 for left/right, 0 for confirm
fn act(d: i8) void {
    switch (menu.?) {
        .resume_game => menu = null,
        .save_state, .load_state, .reset => if (d == 0) {
            switch (menu.?) {
                .save_state => saveState(),
                .load_state => loadState(),
                else => if (rom != null) md.reset(),
            }
            menu = null;
        },
        .region => {
            cfg.region = @fromBackingInt(@intCast(@as(u2, @backingInt(cfg.region)) +% @as(u2, if (d < 0) 3 else 1)));
            if (rom != null) {
                flushSram();
                start();
            }
        },
        .controller => {
            cfg.six = !cfg.six;
            md.six_button = cfg.six;
        },
        .borders => cfg.borders = !cfg.borders,
        .scaling => cfg.fit = !cfg.fit,
        .fullscreen => return toggleFullscreen(),
        .volume => {
            cfg.volume = @intCast(std.math.clamp(@as(i8, cfg.volume) + d, 0, 10));
            _ = c.SDL_SetAudioStreamGain(stream, @as(f32, @floatFromInt(cfg.volume)) / 10);
        },
        .quit => running = false,
    }
    saveSettings();
}

fn label(buf: []u8, item: Item) [:0]const u8 {
    const on_off = [2][]const u8{ "Off", "On" };
    return switch (item) {
        .resume_game => "Resume",
        .save_state => "Save state  F5",
        .load_state => "Load state  F8",
        .reset => "Reset",
        .quit => "Quit",
        inline else => |i| printZ(buf, "{s:<12}{s}", .{ switch (i) {
            .region => "Region",
            .controller => "Controller",
            .borders => "Borders",
            .scaling => "Scaling",
            .fullscreen => "Fullscreen",
            else => "Volume",
        }, switch (i) {
            .region => ([_][]const u8{ "Auto", "Japan", "USA", "Europe" })[@backingInt(cfg.region)],
            .controller => if (cfg.six) "6-button" else "3-button",
            .borders => on_off[@intFromBool(cfg.borders)],
            .scaling => if (cfg.fit) "Fit 4:3" else "Integer",
            .fullscreen => on_off[@intFromBool(cfg.fullscreen)],
            else => ("||||||||||")[0..cfg.volume],
        } }) catch unreachable,
    };
}

const keys = [_][*:0]const u8{ "Move    arrows   Start  Enter", "A B C   Z X C    X Y Z  A S D", "Mode    RShift   Menu   Esc" };

fn draw() void {
    _ = c.SDL_SetRenderDrawColor(ren, 0, 0, 0, 255);
    _ = c.SDL_RenderClear(ren);
    var ow: c_int = 0;
    var oh: c_int = 0;
    _ = c.SDL_GetRenderOutputSize(ren, &ow, &oh);
    const w: f32 = @floatFromInt(ow);
    const h: f32 = @floatFromInt(oh);
    if (rom != null) {
        const s = md.screen(cfg.borders);
        const sw: f32 = @floatFromInt(s.width);
        const sh: f32 = @floatFromInt(s.height);
        _ = c.SDL_UpdateTexture(tex, &.{ .w = @intCast(s.width), .h = @intCast(s.height) }, s.pixels.ptr, @intCast(s.stride * 4));
        // interlaced pictures have twice the lines at the same display height
        const lines: f32 = if (s.height > 300) sh / 2 else sh;
        var dw = h * 4 / 3;
        var dh = h;
        if (cfg.fit) {
            if (dw > w) {
                dw = w;
                dh = w * 3 / 4;
            }
        } else {
            const k = @max(1, @floor(@min(w / sw, h / lines)));
            dw = sw * k;
            dh = lines * k;
        }
        _ = c.SDL_RenderTexture(ren, tex, &.{ .w = sw, .h = sh }, &.{ .x = @round((w - dw) / 2), .y = @round((h - dh) / 2), .w = dw, .h = dh });
    }
    const k = @max(1, @floor(h / 240));
    _ = c.SDL_SetRenderScale(ren, k, k);
    const cw = w / k;
    const ch = h / k;
    if (menu) |sel| {
        _ = c.SDL_SetRenderDrawColor(ren, 0, 0, 0, 200);
        _ = c.SDL_RenderFillRect(ren, null);
        const n = @typeInfo(Item).@"enum".field_names.len;
        const y0 = @round((ch - (n + 1 + keys.len) * 12) / 2);
        var buf: [32]u8 = undefined;
        for (0..n) |i| {
            const item: Item = @fromBackingInt(@intCast(i));
            const v: u8 = if (item == sel) 255 else 140;
            _ = c.SDL_SetRenderDrawColor(ren, v, v, v, 255);
            _ = c.SDL_RenderDebugText(ren, @round((cw - 22 * 8) / 2), y0 + @as(f32, @floatFromInt(i * 12)), label(&buf, item));
        }
        _ = c.SDL_SetRenderDrawColor(ren, 140, 140, 140, 255);
        for (keys, 0..) |line, i| _ = c.SDL_RenderDebugText(ren, @round((cw - 30 * 8) / 2), y0 + @as(f32, @floatFromInt((n + 1 + i) * 12)), line);
    } else if (rom == null or paused) {
        const text = if (rom == null) "Drop a ROM here" else "Paused";
        _ = c.SDL_SetRenderDrawColor(ren, 200, 200, 200, 255);
        _ = c.SDL_RenderDebugText(ren, @round((cw - @as(f32, @floatFromInt(text.len * 8))) / 2), @round(ch / 2 - 4), text);
    }
    _ = c.SDL_SetRenderScale(ren, 1, 1);
    _ = c.SDL_RenderPresent(ren);
}

fn printZ(buf: []u8, comptime f: []const u8, args: anytype) ![:0]u8 {
    return std.fmt.bufPrintSentinel(buf, f, args, 0);
}
