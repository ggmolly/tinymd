// c abi for web/index.html: js writes the rom into romPtr(), calls load() and start(), then frame() per video frame
const std = @import("std");
const core = @import("md");

var md: core.Md = undefined;
var rom: [16 << 20]u8 = undefined;
var game: []u8 = &.{};
var state: [@sizeOf(core.Md)]u8 = undefined;
var scr: core.Screen = undefined;

export fn romPtr() [*]u8 {
    return &rom;
}

// apart from start(), as an .smd file must be decoded only once
export fn load(len: u32) void {
    game = core.smd.decode(rom[0..len]);
}

export fn start(region: u32, six: bool) void {
    md.init(game, .{ .region = std.enums.fromInt(core.Region, region) orelse .auto });
    setSix(six);
}

export fn setSix(six: bool) void {
    md.cfg.ports = @splat(if (six) .pad6 else .pad3);
}

export fn reset() void {
    md.reset();
}

export fn frame(p1: u32, p2: u32) void {
    md.input.pads[0] = @truncate(p1);
    md.input.pads[4] = @truncate(p2);
    md.runFrame();
}

export fn screen(borders: bool) [*]const u32 {
    scr = md.screen(borders);
    return scr.pixels.ptr;
}

export fn width() u32 {
    return @intCast(scr.width);
}

export fn height() u32 {
    return @intCast(scr.height);
}

export fn stride() u32 {
    return @intCast(scr.stride);
}

export fn audioPtr() [*]const [2]i16 {
    return md.audio().ptr;
}

export fn audioLen() u32 {
    return @intCast(md.audio().len);
}

export fn sampleRate() f64 {
    return md.sampleRate();
}

export fn statePtr() [*]u8 {
    return &state;
}

export fn stateLen() u32 {
    return state.len;
}

export fn saveState() void {
    @memcpy(&state, md.saveState());
}

export fn loadState() bool {
    return md.loadState(&state);
}

export fn sramPtr() [*]u8 {
    return md.saveRam().ptr;
}

export fn sramLen() u32 {
    return @intCast(md.saveRam().len);
}

// returns and clears the dirty flag so js knows when to persist
export fn sramDirty() bool {
    defer md.sram_dirty = false;
    return md.sram_dirty;
}

export fn frameRate() f64 {
    return md.mclk() / (3420 * @as(f64, if (md.pal) 313 else 262));
}
