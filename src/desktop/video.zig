// what the video panels read and control
const app = @import("app.zig");
const c = app.c;
const md = &app.md;

pub fn update() void {}

export fn video_state() c.Video {
    return .{ .colors = &md.vdp.colors, .cram = &md.vdp.cram, .vram = &md.vdp.vram };
}
