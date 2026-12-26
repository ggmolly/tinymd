// reads a game from a file, whatever its format
const core = @import("md");
const c = @import("c");

// memory from SDL_malloc, null when the file can't be read or isn't a game
pub fn open(path: [:0]const u8) ?[]u8 {
    var size: usize = 0;
    const data = c.SDL_LoadFile(path, &size) orelse return null;
    const file = @as([*]u8, @ptrCast(data))[0..size];
    const rom = core.smd.decode(file);
    // the caller frees the first byte, so the rom moves over the header
    @memmove(file[0..rom.len], rom);
    return file[0..rom.len];
}
