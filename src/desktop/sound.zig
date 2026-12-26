// sound settings, and what the sound panels read
const app = @import("app.zig");
const c = app.c;
const core = app.core;

pub const defaults: c.Sound = .{ .unused = 0 };

pub fn update() void {}

pub fn config() core.mixer.Config {
    return .{};
}
