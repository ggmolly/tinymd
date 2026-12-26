// serial eeproms some cartridges save to instead of battery ram
pub const Eeprom = struct {
    size: u32 = 0, // in bytes, 0 when the cartridge has none

    // finds the chip and its wiring from the rom's header
    pub fn detect(rom: []const u8) Eeprom {
        _ = rom;
        return .{};
    }

    // a word read at `a` (even), null when the chip doesn't drive that address
    pub fn read(e: *const Eeprom, a: u32, open: u16) ?u16 {
        _ = .{ e, a, open };
        return null;
    }

    // a write to the word at `a`, `mask` covers the bytes written: 0xff00, 0x00ff or 0xffff
    // `mem` holds the saved bytes, true when they changed
    pub fn write(e: *Eeprom, mem: *[0x10000]u8, a: u32, v: u16, mask: u16) bool {
        _ = .{ e, mem, a, v, mask };
        return false;
    }
};
