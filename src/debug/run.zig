// stops and steps the two cpus
const debug = @import("../debug.zig");

pub const Reason = enum(u8) { none, user, step, breakpoint, watchpoint, alert };
// why the last frame ended early, the host pauses and sets it back to none
pub var stopped: Reason = .none;

pub fn wants() debug.Want {
    return .{};
}

// asks both cpus to stop before their next instruction
pub fn stop(why: Reason) void {
    stopped = why;
    debug.want.exec = true;
}

// the host calls it while the console is paused, the breakpoint it stopped on is not checked again
pub fn hold() void {}

pub fn exec() bool {
    return stopped != .none;
}

pub fn execZ80() bool {
    return stopped != .none;
}
