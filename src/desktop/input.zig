// turns keyboards, mice and gamepads into the console's controllers
const std = @import("std");
const app = @import("app.zig");
const c = app.c;
const core = app.core;

pub const defaults: c.Controls = .{
    .ports = .{ @backingInt(core.port.Device.pad6), @backingInt(core.port.Device.pad6) },
    .keys = .{ c.SDL_SCANCODE_UP, c.SDL_SCANCODE_DOWN, c.SDL_SCANCODE_LEFT, c.SDL_SCANCODE_RIGHT, c.SDL_SCANCODE_X, c.SDL_SCANCODE_C, c.SDL_SCANCODE_Z, c.SDL_SCANCODE_RETURN, c.SDL_SCANCODE_D, c.SDL_SCANCODE_S, c.SDL_SCANCODE_A, c.SDL_SCANCODE_RSHIFT },
};

var pads: [2]?*c.SDL_Gamepad = .{ null, null };

pub fn ports() [2]core.port.Device {
    var out: [2]core.port.Device = undefined;
    for (&out, app.cfg.controls.ports) |*o, p| o.* = std.enums.fromInt(core.port.Device, p) orelse .pad6;
    return out;
}

pub fn event(e: *const c.SDL_Event) void {
    switch (e.type) {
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
            if ((b == c.SDL_GAMEPAD_BUTTON_START and c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_BACK)) or
                (b == c.SDL_GAMEPAD_BUTTON_BACK and c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_START))) c.ui_menu();
        },
        else => {},
    }
}

// called once before each frame of the game
pub fn read(in: *core.port.Input) void {
    in.pads[0] = controls_held();
    in.pads[4] = padButtons(pads[1]);
}

export fn controls_held() u16 {
    var held: u16 = padButtons(pads[0]);
    if (!c.ui_wants_keys()) {
        const k = c.SDL_GetKeyboardState(null);
        for (app.cfg.controls.keys, 0..) |s, i| held |= @as(u16, @intFromBool(k[s])) << @intCast(i);
    }
    return held;
}

fn padButtons(pad: ?*c.SDL_Gamepad) u12 {
    const g = pad orelse return 0;
    const dead = 12000;
    const x = c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_LEFTX);
    const y = c.SDL_GetGamepadAxis(g, c.SDL_GAMEPAD_AXIS_LEFTY);
    const back = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_BACK);
    const st = c.SDL_GetGamepadButton(g, c.SDL_GAMEPAD_BUTTON_START);
    return @bitCast(core.Buttons{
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
        // back+start opens the settings, so neither reaches the game while both are held
        .start = st and !back,
        .mode = back and !st,
    });
}
