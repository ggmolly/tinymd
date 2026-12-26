// turns keyboards, mice and gamepads into the console's controllers
const std = @import("std");
const app = @import("app.zig");
const c = app.c;
const core = app.core;
const Device = core.port.Device;
const cfg = &app.cfg.controls;

comptime {
    std.debug.assert(@backingInt(Device.xe1ap) == c.DEV_XE1AP and @backingInt(Device.xband) == c.DEV_XBAND and @typeInfo(Device).@"enum".field_names.len == c.DEVICES);
}

const dead = 12000; // of 32767, a stick pushed further is a direction
const letters = "UDLRBCASZYXM"; // names of the buttons in a macro, in the bit order of Buttons
const steer = [4]u8{ axis(c.SDL_GAMEPAD_AXIS_LEFTY, true), axis(c.SDL_GAMEPAD_AXIS_LEFTY, false), axis(c.SDL_GAMEPAD_AXIS_LEFTX, true), axis(c.SDL_GAMEPAD_AXIS_LEFTX, false) };

const default_buttons = [_]u8{
    1 + c.SDL_GAMEPAD_BUTTON_DPAD_UP,        1 + c.SDL_GAMEPAD_BUTTON_DPAD_DOWN, 1 + c.SDL_GAMEPAD_BUTTON_DPAD_LEFT,     1 + c.SDL_GAMEPAD_BUTTON_DPAD_RIGHT,
    1 + c.SDL_GAMEPAD_BUTTON_SOUTH,          1 + c.SDL_GAMEPAD_BUTTON_EAST,      1 + c.SDL_GAMEPAD_BUTTON_WEST,          1 + c.SDL_GAMEPAD_BUTTON_START,
    1 + c.SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER, 1 + c.SDL_GAMEPAD_BUTTON_NORTH,     1 + c.SDL_GAMEPAD_BUTTON_LEFT_SHOULDER, 1 + c.SDL_GAMEPAD_BUTTON_BACK,
} ++ @as([c.MACROS]u8, @splat(0));
// two people fit on one keyboard, the others choose their keys
const default_keys = [2][c.BUTTONS]u8{
    .{ c.SDL_SCANCODE_UP, c.SDL_SCANCODE_DOWN, c.SDL_SCANCODE_LEFT, c.SDL_SCANCODE_RIGHT, c.SDL_SCANCODE_X, c.SDL_SCANCODE_C, c.SDL_SCANCODE_Z, c.SDL_SCANCODE_RETURN, c.SDL_SCANCODE_D, c.SDL_SCANCODE_S, c.SDL_SCANCODE_A, c.SDL_SCANCODE_RSHIFT },
    .{ c.SDL_SCANCODE_I, c.SDL_SCANCODE_K, c.SDL_SCANCODE_J, c.SDL_SCANCODE_L, c.SDL_SCANCODE_G, c.SDL_SCANCODE_H, c.SDL_SCANCODE_F, c.SDL_SCANCODE_1, c.SDL_SCANCODE_Y, c.SDL_SCANCODE_T, c.SDL_SCANCODE_R, c.SDL_SCANCODE_2 },
};

// a square of keys per ring of the activator, clockwise from the front, the low beams first
export const ring_keys = [16]u8{
    c.SDL_SCANCODE_W, c.SDL_SCANCODE_E, c.SDL_SCANCODE_D, c.SDL_SCANCODE_C,      c.SDL_SCANCODE_X,     c.SDL_SCANCODE_Z, c.SDL_SCANCODE_A, c.SDL_SCANCODE_Q,
    c.SDL_SCANCODE_I, c.SDL_SCANCODE_O, c.SDL_SCANCODE_L, c.SDL_SCANCODE_PERIOD, c.SDL_SCANCODE_COMMA, c.SDL_SCANCODE_M, c.SDL_SCANCODE_J, c.SDL_SCANCODE_U,
};
// the beam in each direction, by the bits up, down, left and right
const compass = [16]u8{ 0, 1, 16, 0, 64, 128, 32, 64, 4, 2, 8, 4, 0, 1, 16, 0 };

// two octaves and a half like a piano: the row of Z then the row of Q, their black keys above
const piano_keys = [29]u8{
    c.SDL_SCANCODE_Z, c.SDL_SCANCODE_S, c.SDL_SCANCODE_X, c.SDL_SCANCODE_D, c.SDL_SCANCODE_C, c.SDL_SCANCODE_V, c.SDL_SCANCODE_G, c.SDL_SCANCODE_B, c.SDL_SCANCODE_H, c.SDL_SCANCODE_N, c.SDL_SCANCODE_J, c.SDL_SCANCODE_M,
    c.SDL_SCANCODE_Q, c.SDL_SCANCODE_2, c.SDL_SCANCODE_W, c.SDL_SCANCODE_3, c.SDL_SCANCODE_E, c.SDL_SCANCODE_R, c.SDL_SCANCODE_5, c.SDL_SCANCODE_T, c.SDL_SCANCODE_6, c.SDL_SCANCODE_Y, c.SDL_SCANCODE_7, c.SDL_SCANCODE_U,
    c.SDL_SCANCODE_I, c.SDL_SCANCODE_9, c.SDL_SCANCODE_O, c.SDL_SCANCODE_0, c.SDL_SCANCODE_P,
};
const lowest_note = 36;
const highest_note = 84;

// what a player's buttons went through since the last frame
const Hands = struct {
    was: u16 = 0,
    age: [c.BUTTONS]u8 = @splat(0), // frames since the press, modulo the turbo period
    macro: ?u2 = null,
    frame: u32 = 0,

    // the buttons the game gets for one frame
    fn step(h: *Hands, p: *const c.Player, held: u16, half: u8) u12 {
        const started = (held & ~h.was) >> c.BUTTONS;
        h.was = held;
        if (started != 0) {
            h.macro = @intCast(@ctz(started));
            h.frame = 0;
        }
        if (h.macro) |m| {
            defer h.frame += 1;
            if (macroAt(textOf(&p.macros[m]), h.frame)) |b| return b;
            h.macro = null;
        }
        return h.turbo(@truncate(held), @truncate(p.turbo), half);
    }

    fn turbo(h: *Hands, held: u12, mask: u12, half: u8) u12 {
        var out = held;
        for (&h.age, 0..) |*age, i| {
            const one = @as(u12, 1) << @intCast(i);
            if (held & mask & one == 0) {
                age.* = 0;
                continue;
            }
            if (age.* >= half) out &= ~one;
            age.* = (age.* + 1) % (2 * half);
        }
        return out;
    }
};

const Bits = std.StaticBitSet(256);

var hands: [c.PLAYERS]Hands = @splat(.{});
var gamepads: [8]?*c.SDL_Gamepad = @splat(null);
var menu_chord: u8 = 0; // one bit per gamepad whose back+start opened the settings and are not up yet
var grabbed = false;
var motion: [2]f32 = undefined; // of the mouse, not sent yet
var aim: [2]f32 = .{ 160, 112 }; // of the second gun
var octave: u2 = 1;
var shifted: i8 = 0; // the octave moves once per press
var typed: Bits = .empty; // keys and notes the game knows to be down
var sounding: Bits = .empty;
pub var recording: ?Recorder = null;
// keys and gamepad buttons pressed in a dialog: the game gets them after their release only
var spent: Bits = .empty;
var spent_pad: [8]u32 = @splat(0);

pub fn defaults() void {
    cfg.ports = @splat(c.DEV_PAD6);
    cfg.turbo = 2;
    cfg.grab = c.SDL_SCANCODE_RCTRL;
    for (0..c.PLAYERS) |i| controls_reset(@intCast(i));
}

export fn controls_reset(player: c_int) void {
    const i: usize = @intCast(player);
    const p = &cfg.players[i];
    p.keyboard = i == 0;
    p.gamepad = @intCast(i + 1);
    p.three = false;
    p.keys = @splat(0);
    if (i < default_keys.len) p.keys[0..c.BUTTONS].* = default_keys[i];
    p.buttons = default_buttons;
    p.turbo = 0;
}

pub fn ports() [2]Device {
    var out: [2]Device = undefined;
    for (&out, cfg.ports) |*o, p| o.* = std.enums.fromInt(Device, p) orelse .pad6;
    return out;
}

pub fn event(e: *const c.SDL_Event) void {
    switch (e.type) {
        c.SDL_EVENT_GAMEPAD_ADDED => for (&gamepads) |*g| if (g.* == null) {
            g.* = c.SDL_OpenGamepad(e.gdevice.which);
            break;
        },
        c.SDL_EVENT_GAMEPAD_REMOVED => if (find(e.gdevice.which)) |i| {
            c.SDL_CloseGamepad(gamepads[i]);
            gamepads[i] = null;
            menu_chord &= ~(@as(u8, 1) << i);
            spent_pad[i] = 0;
        },
        c.SDL_EVENT_GAMEPAD_BUTTON_DOWN, c.SDL_EVENT_GAMEPAD_BUTTON_UP => if (find(e.gbutton.which)) |i| {
            const one = @as(u8, 1) << i;
            const b = @as(u32, 1) << @intCast(e.gbutton.button & 31);
            spent_pad[i] = if (e.gbutton.down and c.ui_dialog()) spent_pad[i] | b else spent_pad[i] & ~b;
            const back = c.SDL_GetGamepadButton(gamepads[i], c.SDL_GAMEPAD_BUTTON_BACK);
            const start = c.SDL_GetGamepadButton(gamepads[i], c.SDL_GAMEPAD_BUTTON_START);
            if (!back and !start) menu_chord &= ~one;
            if (!back or !start or menu_chord & one != 0) return;
            menu_chord |= one;
            c.ui_menu();
        },
        c.SDL_EVENT_KEY_DOWN => {
            if (c.ui_dialog() and e.key.scancode < 256) spent.set(e.key.scancode);
            if (e.key.scancode == cfg.grab and !e.key.repeat and app.shell.rom and !c.ui_dialog()) controls_grab(!grabbed);
        },
        c.SDL_EVENT_KEY_UP => if (e.key.scancode < 256) spent.unset(e.key.scancode),
        c.SDL_EVENT_WINDOW_FOCUS_LOST => controls_grab(false),
        else => {},
    }
}

fn find(id: c.SDL_JoystickID) ?u3 {
    for (gamepads, 0..) |g, i| if (g != null and c.SDL_GetGamepadID(g) == id) return @intCast(i);
    return null;
}

// called once before each frame of the game
pub fn read(in: *core.port.Input) void {
    in.* = .{};
    for (0..c.PLAYERS) |i| {
        const s = seat(i) orelse break;
        const p = &cfg.players[i];
        const held = controls_held(@intCast(i));
        const mine = if (recording) |r| r.player == i else false;
        // the key of the macro ends its recording instead of playing it
        if (mine and (held & ~hands[i].was) & bit(true, c.BUTTONS + recording.?.macro) != 0) {
            hands[i].was = held;
            controls_record(-1, 0);
        }
        const out = hands[i].step(p, held, std.math.clamp(cfg.turbo, 1, 60));
        if (mine) if (recording) |*r| {
            app.notice("Recording macro {d}, Esc ends it", .{r.macro + 1});
            r.add(out) catch controls_record(-1, 0);
        };
        const b: core.Buttons = @bitCast(out);
        in.pads[s.slot] = out;
        switch (s.device) {
            .none, .pad3, .pad6 => {},
            .team_player, .four_way => in.pads[s.slot] |= bit(p.three, 12),
            .mouse => readMouse(in, b),
            .menacer, .justifier => readGun(in, s.slot & 3, p, b),
            .activator => in.ring[s.slot >> 2] = controls_ring(@intCast(i)),
            .xe1ap => readStick(in, s.slot >> 2, p, b),
            .keyboard, .xband => {
                var now: Bits = .empty;
                if (controls_typing()) for (keyboard()[0..256], 0..) |on, k| now.setValue(k, on and k != cfg.grab);
                while (in.nkeys < in.keys.len) : (in.nkeys += 1) {
                    const k = change(&typed, now) orelse break;
                    in.keys[in.nkeys] = .{ .code = k, .down = now.isSet(k) };
                }
            },
            .piano => {
                const now = if (controls_typing()) notes(keyboard()) else Bits.empty;
                while (in.nnotes < in.notes.len) : (in.nnotes += 1) {
                    const n = change(&sounding, now) orelse break;
                    in.notes[in.nnotes] = .{ .note = n, .velocity = if (now.isSet(n)) 100 else 0 };
                }
            },
        }
    }
}

fn readMouse(in: *core.port.Input, b: core.Buttons) void {
    if (b.start) in.mouse.buttons = 8;
    if (!grabbed) return;
    var d: [2]f32 = undefined;
    const buttons = c.SDL_GetRelativeMouseState(&d[0], &d[1]);
    // the hand moves the game's cursor as far on screen as it would move the system's
    const v = view();
    for (&motion, d) |*m, x| m.* += x * v.size[0] / v.at.w;
    in.mouse.dx = whole(&motion[0]);
    in.mouse.dy = whole(&motion[1]);
    for ([_]u32{ c.SDL_BUTTON_LMASK, c.SDL_BUTTON_RMASK, c.SDL_BUTTON_MMASK, c.SDL_BUTTON_X1MASK }, 0..) |mask, i| in.mouse.buttons |= @truncate(bit(buttons & mask != 0, i));
}

fn readGun(in: *core.port.Input, n: u3, p: *const c.Player, b: core.Buttons) void {
    var trigger = b.z;
    var reload = b.x;
    var start = b.start;
    var side = b.a or b.c;
    var back = b.b;
    var at: ?[2]i16 = null;
    if (n != 0) {
        at = moveAim(p, b);
    } else if (app.shell.aimed) {
        var x: f32 = undefined;
        var y: f32 = undefined;
        const buttons = c.SDL_GetMouseState(&x, &y);
        at = view().texel(x, y);
        trigger = trigger or buttons & c.SDL_BUTTON_LMASK != 0;
        reload = reload or buttons & c.SDL_BUTTON_RMASK != 0;
        start = start or buttons & c.SDL_BUTTON_MMASK != 0;
        side = side or buttons & c.SDL_BUTTON_X1MASK != 0;
        back = back or buttons & c.SDL_BUTTON_X2MASK != 0;
    }
    // reloading is a shot off the screen
    in.gun[n].buttons = @truncate(bit(trigger or reload, 0) | bit(start, 1) | bit(side, 2) | bit(back, 3));
    if (reload) return;
    if (at) |a| {
        in.gun[n].x = a[0];
        in.gun[n].y = a[1];
    }
}

fn readStick(in: *core.port.Input, port: usize, p: *const c.Player, b: core.Buttons) void {
    const stick = &in.stick[port];
    if (gamepadOf(p)) |g| {
        stick.x = level(c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_LEFTX));
        stick.y = level(c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_LEFTY));
        stick.throttle = level(@as(i32, c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_RIGHT_TRIGGER)) - c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_LEFT_TRIGGER) - c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_RIGHTY));
    }
    if (b.left) stick.x = 0;
    if (b.right) stick.x = 255;
    if (b.up) stick.y = 0;
    if (b.down) stick.y = 255;
}

fn bit(on: bool, i: usize) u16 {
    return @as(u16, @intFromBool(on)) << @intCast(i);
}

const Place = struct { device: Device, slot: u3 };

fn seat(player: usize) ?Place {
    const dev = ports();
    var n = player;
    for (dev, 0..) |d, port| {
        const sockets: usize = switch (d) {
            .none => 0,
            .team_player => 4,
            .four_way => if (port == 0) 4 else 0,
            .justifier => 2,
            else => 1,
        };
        if (n < sockets) return .{ .device = d, .slot = @intCast(port * 4 + n) };
        n -= sockets;
    }
    // a j-cart is a multitap with sockets 2 and 3
    if (!app.shell.rom or !app.md.ports.jcart or n > 1 or dev[0] == .team_player or dev[0] == .four_way) return null;
    return .{ .device = .team_player, .slot = @intCast(2 + n) };
}

export fn controls_seat(player: c_int) c.Seat {
    const s = seat(@intCast(player)) orelse return .{ .device = c.DEV_NONE, .slot = 0 };
    return .{ .device = @backingInt(s.device), .slot = s.slot };
}

export fn controls_gamepad(n: c_int) ?*c.SDL_Gamepad {
    return gamepads[@intCast(n)];
}

fn gamepadOf(p: *const c.Player) ?*c.SDL_Gamepad {
    return if (p.gamepad == 0 or p.gamepad > gamepads.len) null else gamepads[p.gamepad - 1];
}

fn keyboard() [*c]const bool {
    return c.SDL_GetKeyboardState(null);
}

// the game keeps the keys its players chose, even those of a shortcut
pub fn uses(key: c.SDL_Scancode) bool {
    if (key == 0 or key > 255) return false;
    for (&cfg.players, 0..) |*p, i| {
        const s = seat(i) orelse return false;
        if (!p.keyboard) continue;
        if (std.mem.indexOfScalar(u8, &p.keys, @intCast(key)) != null) return true;
        if (s.device == .activator and std.mem.indexOfScalar(u8, &ring_keys, @intCast(key)) != null) return true;
    }
    return false;
}

export fn controls_held(player: c_int) u16 {
    const p = &cfg.players[@intCast(player)];
    var held: u16 = 0;
    if (p.keyboard and !c.ui_wants_keys()) {
        const k = keyboard();
        for (p.keys, 0..) |s, i| held |= bit(s != 0 and k[s] and !spent.isSet(s), i);
    }
    return held | gamepadHeld(p, @intCast(player));
}

fn gamepadHeld(p: *const c.Player, player: usize) u16 {
    const g = gamepadOf(p) orelse return 0;
    var held: u16 = 0;
    const chord = menu_chord >> @intCast(p.gamepad - 1) & 1 != 0;
    for (p.buttons, 0..) |code, i| {
        if (chord and (code == 1 + c.SDL_GAMEPAD_BUTTON_BACK or code == 1 + c.SDL_GAMEPAD_BUTTON_START)) continue;
        if (code != 0 and code <= 32 and spent_pad[p.gamepad - 1] >> @intCast(code - 1) & 1 != 0) continue;
        held |= bit(down(g, code), i);
    }
    // the left stick steers too, the analog pad and the second gun read it themselves
    const s = seat(player) orelse return held;
    if (s.device == .xe1ap or s.device == .justifier) return held;
    for (steer, 0..) |code, i| if (std.mem.indexOfScalar(u8, &p.buttons, code) == null) {
        held |= bit(down(g, code), i);
    };
    return held;
}

export fn controls_sent(player: c_int) u16 {
    const s = seat(@intCast(player)) orelse return 0;
    return app.md.input.pads[s.slot];
}

export fn controls_ring(player: c_int) u16 {
    const p = &cfg.players[@intCast(player)];
    var ring: u16 = compass[gamepadHeld(p, @intCast(player)) & 15];
    if (gamepadOf(p)) |g| {
        const x = c.SDL_GAMEPAD_AXIS_RIGHTX;
        const y = c.SDL_GAMEPAD_AXIS_RIGHTY;
        var high: u16 = 0;
        for ([4]u8{ axis(y, true), axis(y, false), axis(x, true), axis(x, false) }, 0..) |code, i| high |= bit(down(g, code), i);
        ring |= @as(u16, compass[high]) << 8;
    }
    if (p.keyboard and !c.ui_wants_keys()) for (ring_keys, 0..) |k, i| {
        ring |= bit(keyboard()[k], i);
    };
    return ring;
}

fn axis(a: u8, negative: bool) u8 {
    return @as(u8, c.PAD_AXIS) | a << 1 | @intFromBool(negative);
}

fn down(g: *c.SDL_Gamepad, code: u8) bool {
    if (code & c.PAD_AXIS == 0) return code != 0 and c.SDL_GetGamepadButton(g, code - 1);
    const v = c.SDL_GetGamepadAxis(g, code >> 1 & 0x3f);
    return if (code & 1 != 0) v < -dead else v > dead;
}

// an axis as the analog pad's 0 to 255
fn level(v: i32) u8 {
    return @intCast((std.math.clamp(v, -32768, 32767) + 32768) >> 8);
}

// takes the whole part of what moved
fn whole(v: *f32) i16 {
    const n = std.math.clamp(@trunc(v.*), -32768, 32767);
    v.* -= n;
    return @intFromFloat(n);
}

// finds a bit that differs and flips it, the last ones first as they are the shift keys
fn change(was: *Bits, now: Bits) ?u8 {
    const i = was.xorWith(now).findLastSet() orelse return null;
    was.toggle(i);
    return @intCast(i);
}

fn notes(keys: [*c]const bool) Bits {
    const shift = @as(i8, @intFromBool(keys[c.SDL_SCANCODE_RIGHT])) - @intFromBool(keys[c.SDL_SCANCODE_LEFT]);
    if (shift != shifted) octave = @intCast(std.math.clamp(@as(i8, octave) + shift, 0, 2));
    shifted = shift;
    var out: Bits = .empty;
    for (piano_keys, lowest_note + @as(usize, octave) * 12..) |k, n| if (n <= highest_note) out.setValue(n, keys[k]);
    // the buttons of the piano's panel and its pedal, numbered as src/port.zig wants them
    for (0..8) |i| out.setValue(0x58 + i, keys[c.SDL_SCANCODE_F1 + i]);
    out.setValue(0xc0, keys[c.SDL_SCANCODE_SPACE]);
    return out;
}

// what the game shows, in the picture and in the window
const View = struct {
    at: c.SDL_FRect,
    size: [2]f32, // of the picture with its borders
    skip: [2]f32, // the left and top borders
    active: [2]f32,
    double: f32, // 2 when interlaced

    fn texel(v: View, x: f32, y: f32) ?[2]i16 {
        const px = @floor((x - v.at.x) * v.size[0] / v.at.w) - v.skip[0];
        const py = @floor((y - v.at.y) * v.size[1] / v.at.h) - v.skip[1];
        if (px < 0 or py < 0 or px >= v.active[0] or py >= v.active[1]) return null;
        return .{ @intFromFloat(px), @intFromFloat(@floor(py / v.double)) };
    }

    fn point(v: View, x: f32, y: f32) c.SDL_FPoint {
        return .{ .x = v.at.x + (x + v.skip[0] + 0.5) * v.at.w / v.size[0], .y = v.at.y + ((y + 0.5) * v.double + v.skip[1]) * v.at.h / v.size[1] };
    }
};

fn view() View {
    const all = app.md.screen(app.cfg.borders);
    const active = app.md.screen(false);
    const skip = active.pixels.ptr - all.pixels.ptr;
    return .{
        .at = app.shell.picture,
        .size = .{ @floatFromInt(all.width), @floatFromInt(all.height) },
        .skip = .{ @floatFromInt(skip % all.stride), @floatFromInt(skip / all.stride) },
        .active = .{ @floatFromInt(active.width), @floatFromInt(active.height) },
        .double = if (active.height > 300) 2 else 1,
    };
}

fn moveAim(p: *const c.Player, b: core.Buttons) [2]i16 {
    const v = view();
    var push = [2]f32{ @floatFromInt(@as(i8, @intFromBool(b.right)) - @intFromBool(b.left)), @floatFromInt(@as(i8, @intFromBool(b.down)) - @intFromBool(b.up)) };
    if (gamepadOf(p)) |g| for (&push, [2]c.SDL_GamepadAxis{ c.SDL_GAMEPAD_AXIS_LEFTX, c.SDL_GAMEPAD_AXIS_LEFTY }) |*d, a| {
        const s: f32 = @floatFromInt(c.SDL_GetGamepadAxis(g, a));
        if (@abs(s) > dead / 4) d.* = s / 32767;
    };
    for (&aim, push, v.active, [2]f32{ 1, v.double }) |*a, d, size, double| a.* = std.math.clamp(a.* + d * 4, 0, size / double - 1);
    return .{ @intFromFloat(aim[0]), @intFromFloat(aim[1]) };
}

export fn controls_aim(at: *c.SDL_FPoint) bool {
    for (ports()) |d| if (d == .justifier) {
        at.* = view().point(aim[0], aim[1]);
        return true;
    };
    return false;
}

fn plugged(list: []const Device) bool {
    for (ports()) |d| if (std.mem.indexOfScalar(Device, list, d) != null) return true;
    return false;
}

export fn controls_grab(on: bool) void {
    const mouse = plugged(&.{.mouse});
    if (on == grabbed or (on and !mouse and !plugged(&.{ .keyboard, .piano, .xband }))) return;
    grabbed = on;
    if (mouse) _ = c.SDL_SetWindowRelativeMouseMode(c.SDL_GetRenderWindow(c.SDL_GetRendererFromTexture(app.shell.tex)), on);
    if (!on) return;
    _ = c.SDL_GetRelativeMouseState(null, null);
    motion = .{ 0, 0 };
    app.notice("{s} takes the {s} back", .{ c.SDL_GetKeyName(c.SDL_GetKeyFromScancode(cfg.grab, 0, false)), if (controls_typing()) "keyboard" else "mouse" });
}

export fn controls_typing() bool {
    return grabbed and plugged(&.{ .keyboard, .piano, .xband });
}

// two buttons never share a key: the other one takes the old key
export fn controls_bind(list: [*]u8, i: c_int, code: u8) void {
    const at = &list[@intCast(i)];
    for (list[0 .. c.BUTTONS + c.MACROS]) |*other| if (other.* == code) {
        other.* = at.*;
    };
    at.* = code;
}

fn textOf(t: *const c.Text) []const u8 {
    return std.mem.sliceTo(std.mem.asBytes(t), 0);
}

// the buttons a macro holds in one of its frames, null after the last one
fn macroAt(text: []const u8, frame: u32) ?u12 {
    var left = frame;
    var steps = std.mem.tokenizeScalar(u8, text, ' ');
    while (steps.next()) |s| {
        const digits = std.mem.indexOfNone(u8, s, "0123456789") orelse s.len;
        const frames = std.fmt.parseInt(u32, s[0..digits], 10) catch continue;
        if (left >= frames) {
            left -= frames;
            continue;
        }
        var held: u12 = 0;
        for (s[digits..]) |l| if (std.mem.indexOfScalar(u8, letters, std.ascii.toUpper(l))) |i| {
            held |= @as(u12, 1) << @intCast(i);
        };
        return held;
    }
    return null;
}

// writes what a player does as the steps of a macro
const Recorder = struct {
    player: usize,
    macro: usize,
    held: u12 = 0,
    frames: u32 = 0,
    out: std.Io.Writer,

    fn add(r: *Recorder, held: u12) !void {
        if (held != r.held) {
            try r.flush();
            r.held = held;
            r.frames = 0;
        }
        r.frames += 1;
    }

    fn flush(r: *Recorder) !void {
        const w = &r.out;
        // the macro starts at the first press, the old one stays until then
        if (w.end == 0) {
            if (r.held == 0) return;
            @memset(w.buffer, 0);
        }
        const start = w.end;
        errdefer @memset(w.buffer[start..], 0);
        try w.print("{s}{d}", .{ if (start == 0) "" else " ", r.frames });
        for (letters, 0..) |l, i| if (r.held >> @intCast(i) & 1 != 0) try w.writeByte(l);
    }
};

pub export fn controls_record(player: c_int, macro: c_int) void {
    if (player >= 0) {
        const text = std.mem.asBytes(&cfg.players[@intCast(player)].macros[@intCast(macro)]);
        recording = .{ .player = @intCast(player), .macro = @intCast(macro), .out = .fixed(text[0 .. text.len - 1]) };
        return;
    }
    var r = recording orelse return;
    recording = null;
    if (r.held != 0) r.flush() catch {};
    if (r.out.end == 0) return;
    app.notice("Macro {d} recorded", .{r.macro + 1});
    c.app_changed();
}

test "turbo starts with the press and keeps its period" {
    var h: Hands = .{};
    var got: [10]u12 = undefined;
    for (&got) |*g| g.* = h.turbo(0x030, 0x010, 2);
    try std.testing.expectEqualSlices(u12, &.{ 0x30, 0x30, 0x20, 0x20, 0x30, 0x30, 0x20, 0x20, 0x30, 0x30 }, &got);
    _ = h.turbo(0, 0x010, 2);
    try std.testing.expectEqual(0x10, h.turbo(0x010, 0x010, 2));
}

test "a macro plays once per press, frame by frame" {
    var p = std.mem.zeroes(c.Player);
    const text = "2D 1dr x 0B 2 1RA";
    @memcpy(p.macros[1].s[0..text.len], text);
    var h: Hands = .{};
    const key = 1 << c.BUTTONS + 1;
    const start = 0x080;
    // down is 2, right is 8, a is 40, what the player holds waits for the end
    for ([_]u12{ 2, 2, 10, 0, 0, 0x48, start, start }) |want| try std.testing.expectEqual(want, h.step(&p, key | start, 2));
    try std.testing.expectEqual(start, h.step(&p, start, 2));
    try std.testing.expectEqual(2, h.step(&p, key, 2));
}

test "a recording reads back as it was played" {
    var buf: [40]u8 = @splat('9');
    var r: Recorder = .{ .player = 0, .macro = 0, .out = .fixed(&buf) };
    const played = [_]u12{ 0, 0, 2, 2, 10, 0, 0, 0, 0x48, 0x48 };
    for (played) |b| try r.add(b);
    try r.flush();
    try std.testing.expectEqualStrings("2D 1DR 3 2RA", std.mem.sliceTo(&buf, 0));
    for (played[2..], 0..) |b, i| try std.testing.expectEqual(b, macroAt(std.mem.sliceTo(&buf, 0), @intCast(i)));
    try std.testing.expectEqual(null, macroAt(std.mem.sliceTo(&buf, 0), played.len - 2));
    // a full slot ends with a whole step
    r = .{ .player = 0, .macro = 0, .out = .fixed(&buf) };
    const full = while (true) {
        r.add(0xfff) catch break true;
        r.add(0) catch break true;
    };
    try std.testing.expect(full);
    try std.testing.expectEqualStrings("1UDLRBCASZYXM 1 1UDLRBCASZYXM 1", std.mem.sliceTo(&buf, 0));
}

test "a key taken from another button is swapped" {
    var keys: [c.BUTTONS + c.MACROS]u8 = undefined;
    for (&keys, 10..) |*k, i| k.* = @intCast(i);
    controls_bind(&keys, 2, 15);
    try std.testing.expectEqual(15, keys[2]);
    try std.testing.expectEqual(12, keys[5]);
    controls_bind(&keys, 2, 99);
    try std.testing.expectEqual(99, keys[2]);
}

test "the gun hits the texel under the pointer" {
    // a 3x picture with ntsc borders, then the same lines interlaced
    var v: View = .{ .at = .{ .x = 100, .y = 50, .w = 347 * 3, .h = 243 * 3 }, .size = .{ 347, 243 }, .skip = .{ 13, 11 }, .active = .{ 320, 224 }, .double = 1 };
    try std.testing.expectEqual([2]i16{ 0, 0 }, v.texel(100 + 39, 50 + 33).?);
    try std.testing.expectEqual([2]i16{ 319, 223 }, v.texel(100 + 39 + 959, 50 + 33 + 671).?);
    try std.testing.expectEqual(null, v.texel(100 + 38, 50 + 33));
    try std.testing.expectEqual(null, v.texel(100 + 39, 50 + 33 + 672));
    v.size[1] = 486;
    v.skip[1] = 22;
    v.active[1] = 448;
    v.double = 2;
    const p = v.point(200, 100);
    try std.testing.expectEqual([2]i16{ 200, 100 }, v.texel(p.x, p.y).?);
}

test "notes and beams" {
    var keys: [c.SDL_SCANCODE_COUNT]bool = @splat(false);
    keys[c.SDL_SCANCODE_Z] = true;
    keys[c.SDL_SCANCODE_Q] = true;
    keys[c.SDL_SCANCODE_P] = true;
    for ([_]u2{ 0, 1, 2 }, [_][3]u8{ .{ 36, 48, 64 }, .{ 48, 60, 76 }, .{ 60, 72, 0 } }) |o, want| {
        octave = o;
        var got = notes(&keys);
        for (want) |n| if (n != 0) got.toggle(n);
        try std.testing.expectEqual(0, got.count());
    }
    octave = 1;
    // up and right is the second beam, clockwise from the front
    try std.testing.expectEqual(1 << 1, compass[@as(u12, @bitCast(core.Buttons{ .up = true, .right = true }))]);
    var was: Bits = .empty;
    var now: Bits = .empty;
    was.set(4);
    now.set(5);
    now.set(0xe1);
    for ([_]?u8{ 0xe1, 5, 4, null }) |want| try std.testing.expectEqual(want, change(&was, now));
}
