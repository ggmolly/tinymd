// names of the addresses of a homebrew game
pub const Name = struct { text: []const u8, offset: u32 };
pub const Symbol = struct { addr: u32, text: []const u8 };

pub var list: []const Symbol = &.{}; // sorted by address

// false when `text` holds no symbols
pub fn load(text: []const u8) bool {
    _ = text;
    return false;
}

pub fn clear() void {}

pub fn find(name: []const u8) ?u32 {
    _ = name;
    return null;
}

// the closest symbol at or before `addr`
pub fn nameOf(addr: u32) ?Name {
    _ = addr;
    return null;
}
