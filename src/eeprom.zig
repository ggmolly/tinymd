// serial eeproms some cartridges save to instead of battery ram, two wires (scl and sda) drive them
const std = @import("std");

// `words` counts the address bytes that follow the device byte, 0 when the first byte is the address itself
const Chip = struct { size: u32, page: u8, words: u8 };

const x24c01: Chip = .{ .size = 0x80, .page = 4, .words = 0 };
const x24c02: Chip = .{ .size = 0x100, .page = 4, .words = 1 };
const c02: Chip = .{ .size = 0x100, .page = 8, .words = 1 };
const c04: Chip = .{ .size = 0x200, .page = 16, .words = 1 };
const c08: Chip = .{ .size = 0x400, .page = 16, .words = 1 };
const c16: Chip = .{ .size = 0x800, .page = 16, .words = 1 };
const c65: Chip = .{ .size = 0x2000, .page = 64, .words = 2 };

const Board = enum(u8) { sega, ea, nba_jam, acclaim, codemasters };

// data bits of the wires, the bytes that must be written for the board to see them, and where it answers
const Wires = struct {
    scl: u4,
    sda_in: u4,
    sda_out: u4,
    lanes: u16 = 0x00ff,
    write: [2]u32 = .{ 0x200000, 0x400000 },
    read: [2]u32 = .{ 0x200000, 0x400000 },
};

const wires = std.EnumArray(Board, Wires).init(.{
    .sega = .{ .scl = 1, .sda_in = 0, .sda_out = 0 },
    .ea = .{ .scl = 6, .sda_in = 7, .sda_out = 7 },
    .nba_jam = .{ .scl = 1, .sda_in = 0, .sda_out = 1, .lanes = 0xffff },
    .acclaim = .{ .scl = 8, .sda_in = 0, .sda_out = 0, .write = .{ 0x200000, 0x300000 }, .read = .{ 0x200000, 0x300000 } },
    .codemasters = .{ .scl = 1, .sda_in = 0, .sda_out = 7, .lanes = 0xffff, .write = .{ 0x300000, 0x380000 }, .read = .{ 0x380000, 0x400000 } },
});

const Game = struct { []const u8, Board, Chip };

// by the serial number at 183
const games = [_]Game{
    .{ "T-12046", .sega, x24c01 }, // Mega Man - The Wily Wars
    .{ "T-12053", .sega, x24c01 }, // Rockman Mega World, one of its two versions
    .{ "G-4060", .sega, x24c01 }, // Wonder Boy in Monster World
    .{ "MK-1215", .sega, x24c01 }, // Evander Holyfield's Real Deal Boxing
    .{ "MK-1228", .sega, x24c01 }, // Greatest Heavyweights
    .{ "G-5538", .sega, x24c01 }, // Greatest Heavyweights (Japan)
    .{ "PR-1993", .sega, x24c01 }, // Greatest Heavyweights (Europe)
    .{ "00001211", .sega, x24c01 }, // Sports Talk Baseball
    .{ "00004076", .sega, x24c01 }, // Honoo no Toukyuuji Dodge Danpei
    .{ "G-4524", .sega, x24c01 }, // Ninja Burai Densetsu
    .{ "00054503", .sega, x24c01 }, // Game Toshokan
    .{ "T-50176", .ea, x24c01 }, // Rings of Power
    .{ "T-50396", .ea, x24c01 }, // NHLPA Hockey 93
    .{ "T-50446", .ea, x24c01 }, // John Madden Football 93
    .{ "T-50516", .ea, x24c01 }, // John Madden Football 93 - Championship Edition
    .{ "T-50606", .ea, x24c01 }, // Bill Walsh College Football
    .{ "T-081326", .nba_jam, x24c02 }, // NBA Jam
    .{ "T-81033", .nba_jam, x24c02 }, // NBA Jam (Japan)
    .{ "T-081276", .acclaim, c02 }, // NFL Quarterback Club
    .{ "T-81406", .acclaim, c04 }, // NBA Jam TE, Blockbuster World Video Game Championship II
    .{ "T-081586", .acclaim, c16 }, // NFL Quarterback Club 96
    .{ "T-81476", .acclaim, c65 }, // Frank Thomas Big Hurt Baseball
    .{ "T-81576", .acclaim, c65 }, // College Slam
    .{ "T-120106", .codemasters, c08 }, // Brian Lara Cricket
    .{ "T-120096", .codemasters, c16 }, // Micro Machines 2
    .{ "T-120146", .codemasters, c65 }, // Brian Lara Cricket 96, Shane Warne Cricket
};

pub const Eeprom = struct {
    size: u32 = 0, // in bytes, 0 when the cartridge has none
    page: u8 = 0,
    words: u8 = 0,
    board: Board = .sega,
    alone: bool = false, // no rom at the chip's address
    on: bool = false, // chosen over that rom

    scl: u1 = 0,
    sda: u1 = 0,
    out: u1 = 0, // what the chip puts on sda, 0 wins over the console
    phase: enum(u8) { idle, device, high, low, write, read } = .idle,
    bits: u8 = 0,
    shift: u8 = 0,
    addr: u16 = 0,
    buf: [128]u8 = @splat(0), // the page being written, stored by the stop

    // finds the chip and its wiring from the rom's header
    pub fn detect(rom: []const u8) Eeprom {
        if (rom.len < 0x200) return .{};
        const ram = std.mem.eql(u8, rom[0x1b0..0x1b2], "RA");
        const span = std.mem.readInt(u32, rom[0x1b8..0x1bc], .big) -% std.mem.readInt(u32, rom[0x1b4..0x1b8], .big);
        const serial = rom[0x1b2] == 0xe8 or span < 2;

        for (games) |g| {
            // some sega boards were also sold, or patched, with battery ram under the same number
            if (std.mem.startsWith(u8, rom[0x183..], g[0]) and !(g[1] == .sega and ram and !serial)) return plug(rom, g[1], g[2]);
        }
        // these two have no number
        if (std.mem.eql(u8, rom[0..4], "DNLD")) switch (std.mem.readInt(u16, rom[0x18e..0x190], .big)) {
            0x168b => return plug(rom, .codemasters, c08), // Micro Machines Military
            0x165e => return plug(rom, .codemasters, c16), // Micro Machines Turbo Tournament 96
            else => {},
        };
        // the only chip the sega manual describes
        return if (ram and serial) plug(rom, .sega, x24c01) else .{};
    }

    fn plug(rom: []const u8, board: Board, chip: Chip) Eeprom {
        return .{
            .size = chip.size,
            .page = chip.page,
            .words = chip.words,
            .board = board,
            .alone = rom.len <= 0x200000,
            .scl = 1,
            .sda = 1,
            .out = 1,
        };
    }

    // a word read at `a` (even), null when the chip doesn't drive that address
    pub fn read(e: *const Eeprom, a: u32, open: u16) ?u16 {
        const w = wires.getPtrConst(e.board);
        if (a < w.read[0] or a >= w.read[1] or !(e.alone or e.on)) return null;
        return open & ~(@as(u16, 1) << w.sda_out) | @as(u16, e.sda & e.out) << w.sda_out;
    }

    // a write to the word at `a`, `mask` covers the bytes written: 0xff00, 0x00ff or 0xffff
    // `mem` holds the saved bytes, true when they changed
    pub fn write(e: *Eeprom, mem: *[0x10000]u8, a: u32, v: u16, mask: u16) bool {
        const w = wires.getPtrConst(e.board);
        if (a < w.write[0] or a >= w.write[1]) return false;
        var scl: u1 = @truncate(v >> w.scl);
        var sda: u1 = @truncate(v >> w.sda_in);
        if (e.board == .acclaim) switch (mask) {
            0xff00 => sda = e.sda,
            0x00ff => scl = e.scl,
            else => {
                e.on = v & 1 == 0;
                return false;
            },
        } else if (mask & w.lanes == 0 or !(e.alone or e.on)) return false;
        return e.pins(mem, scl, sda);
    }

    // sda moves while scl stays high: a start when it falls, a stop when it rises
    fn pins(e: *Eeprom, mem: *[0x10000]u8, scl: u1, sda: u1) bool {
        defer {
            e.scl = scl;
            e.sda = sda;
        }
        if (scl > e.scl) {
            e.rise(sda);
        } else if (scl < e.scl) {
            e.fall(mem);
        } else if (scl == 1 and sda != e.sda) {
            const writing = e.phase == .write;
            e.phase = if (sda == 0) .device else .idle;
            e.bits = 0;
            e.out = 1;
            return sda == 1 and writing and e.store(mem);
        }
        return false;
    }

    // the receiver samples sda: 8 bits, then the acknowledge
    fn rise(e: *Eeprom, sda: u1) void {
        if (e.phase == .idle) return;
        if (e.bits < 8) e.shift = e.shift << 1 | sda else if (e.phase == .read and sda & e.out == 1) e.phase = .idle;
        e.bits += 1;
    }

    // the sender changes sda
    fn fall(e: *Eeprom, mem: *const [0x10000]u8) void {
        if (e.phase == .idle) return;
        if (e.bits == 8) {
            e.out = if (e.phase == .read) 1 else @intFromBool(!e.take(mem));
        } else if (e.bits == 9) {
            e.bits = 0;
            e.out = 1;
            if (e.phase == .read) {
                e.shift = mem[e.addr];
                e.addr = @intCast((@as(u32, e.addr) + 1) & (e.size - 1));
            }
        }
        if (e.phase == .read and e.bits < 8) e.out = @truncate(e.shift >> 7);
    }

    // a whole byte came in, true to acknowledge it
    fn take(e: *Eeprom, mem: *const [0x10000]u8) bool {
        const in: u16 = e.shift;
        const reading = in & 1 != 0;
        switch (e.phase) {
            .device => if (e.words == 0) {
                e.addr = in >> 1;
                if (reading) e.phase = .read else e.load(mem);
            } else {
                if (in >> 4 != 0b1010) {
                    e.phase = .idle;
                    return false;
                }
                // chips with one address byte take the upper bits from here
                if (e.words == 1) e.setAddr((in & 0xe) << 7 | (e.addr & 0xff));
                e.phase = if (reading) .read else if (e.words == 1) .low else .high;
            },
            .high => {
                e.setAddr(in << 8 | (e.addr & 0xff));
                e.phase = .low;
            },
            .low => {
                e.setAddr((e.addr & 0xff00) | in);
                e.load(mem);
            },
            .write => {
                const last: u16 = e.page - 1;
                e.buf[e.addr & last] = e.shift;
                e.addr = (e.addr & ~last) | ((e.addr +% 1) & last);
            },
            .idle, .read => unreachable,
        }
        return true;
    }

    fn setAddr(e: *Eeprom, a: u16) void {
        e.addr = @intCast(a & (e.size - 1));
    }

    fn load(e: *Eeprom, mem: *const [0x10000]u8) void {
        @memcpy(e.buf[0..e.page], mem[e.addr & ~@as(u16, e.page - 1) ..][0..e.page]);
        e.phase = .write;
    }

    fn store(e: *Eeprom, mem: *[0x10000]u8) bool {
        const old = mem[e.addr & ~@as(u16, e.page - 1) ..][0..e.page];
        if (std.mem.eql(u8, old, e.buf[0..e.page])) return false;
        @memcpy(old, e.buf[0..e.page]);
        return true;
    }
};

const Md = @import("md.zig").Md;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;

// a console that talks to the cartridge with the accesses the games of each board use
const Rig = struct {
    md: *Md,
    rom: []u8,

    fn init(serial: []const u8, len: usize) !Rig {
        const rom = try std.testing.allocator.alloc(u8, len);
        errdefer std.testing.allocator.free(rom);
        @memset(rom, 0);
        @memcpy(rom[0x183..][0..serial.len], serial);
        const md = try std.testing.allocator.create(Md);
        md.init(rom, .{});
        return .{ .md = md, .rom = rom };
    }

    fn deinit(r: Rig) void {
        std.testing.allocator.destroy(r.md);
        std.testing.allocator.free(r.rom);
    }

    fn line(r: Rig, scl: u1, sda: u1) void {
        const low = @as(u8, scl) << 1 | sda;
        switch (r.md.eeprom.board) {
            .sega => r.md.write8(0x200001, low),
            .ea => r.md.write16(0x200000, @as(u16, sda) << 7 | @as(u16, scl) << 6),
            .nba_jam => r.md.write8(0x200000, low),
            .codemasters => r.md.write8(0x300000, low),
            .acclaim => {
                if (scl == 0) r.md.write8(0x200000, 0);
                r.md.write8(0x200001, sda);
                if (scl == 1) r.md.write8(0x200000, 1);
            },
        }
    }

    fn seen(r: Rig) u1 {
        return @truncate(switch (r.md.eeprom.board) {
            .sega, .acclaim => r.md.read8(0x200001),
            .ea => r.md.read16(0x200000) >> 7,
            .nba_jam => r.md.read16(0x200000) >> 1,
            .codemasters => r.md.read8(0x380001) >> 7,
        });
    }

    fn start(r: Rig) void {
        for ([_][2]u1{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } }) |l| r.line(l[0], l[1]);
    }

    fn stop(r: Rig) void {
        for ([_][2]u1{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 } }) |l| r.line(l[0], l[1]);
    }

    fn clock(r: Rig, bit: u1) u1 {
        r.line(0, bit);
        const v = r.seen();
        r.line(1, bit);
        r.line(0, bit);
        return v;
    }

    fn send(r: Rig, bytes: []const u8) !void {
        for (bytes) |b| try expectEqual(0, r.put(b));
    }

    // gives back the acknowledge bit
    fn put(r: Rig, b: u8) u1 {
        for (0..8) |i| _ = r.clock(@truncate(b >> @intCast(7 - i)));
        return r.clock(1);
    }

    // the master refuses the last byte to end the read
    fn get(r: Rig, comptime n: usize) [n]u8 {
        var bytes: [n]u8 = undefined;
        for (&bytes, 1..) |*b, i| {
            b.* = 0;
            for (0..8) |_| b.* = b.* << 1 | r.clock(1);
            _ = r.clock(@intFromBool(i == n));
        }
        r.stop();
        return bytes;
    }
};

test "x24c01 on the sega and ea boards, as in its datasheet" {
    for ([_][]const u8{ "G-4060 ", "T-50396 " }) |serial| {
        const r = try Rig.init(serial, 0x100000);
        defer r.deinit();
        const save = r.md.saveRam();
        try expectEqual(128, save.len);
        try std.testing.expect(std.mem.allEqual(u8, save, 0xff));

        // six bytes from 7e: the last four stay, turning inside the page 7c-7f
        r.start();
        try r.send(&.{ 0x7e << 1, 1, 2, 3, 4, 5, 6 });
        try std.testing.expect(!r.md.sram_dirty and save[0x7e] == 0xff);
        r.stop();
        try std.testing.expect(r.md.sram_dirty);
        try expectEqualSlices(u8, &.{ 0xff, 3, 4, 5, 6 }, save[0x7b..]);
        r.start();
        try r.send(&.{ 0, 0xa5 });
        r.stop();

        // reads go on past the end of the chip
        r.start();
        try r.send(&.{0x7d << 1 | 1});
        try expectEqualSlices(u8, &.{ 4, 5, 6, 0xa5, 0xff }, &r.get(5));

        // a write cut by another start is lost
        r.start();
        try r.send(&.{ 0, 0x11 });
        r.start();
        try r.send(&.{1});
        try expectEqualSlices(u8, &.{0xa5}, &r.get(1));

        // the saved file brings the game back after a power cycle
        const file = save[0..128].*;
        r.md.init(r.rom, .{});
        @memcpy(r.md.saveRam(), &file);
        r.start();
        try r.send(&.{0x7c << 1 | 1});
        try expectEqualSlices(u8, &.{ 3, 4, 5, 6 }, &r.get(4));
    }
}

test "chips with a device byte, on their boards" {
    const all = [_]struct { []const u8, usize, Chip }{
        .{ "T-081326 ", 0x200000, x24c02 },
        .{ "T-081276 ", 0x400000, c02 },
        .{ "T-81406 ", 0x300000, c04 },
        .{ "T-120106-", 0x100000, c08 },
        .{ "T-081586-", 0x400000, c16 },
        .{ "T-120096-", 0x100000, c16 },
        .{ "T-81576 ", 0x400000, c65 },
        .{ "T-120146-", 0x100000, c65 },
        // no game is known to use these
        .{ "T-120096-", 0x100000, .{ .size = 0x80, .page = 8, .words = 1 } }, // 24C01
        .{ "T-120096-", 0x100000, .{ .size = 0x1000, .page = 32, .words = 2 } }, // 24C32
        .{ "T-120096-", 0x100000, .{ .size = 0x10000, .page = 128, .words = 2 } }, // 24C512
    };
    for (all) |t| {
        const r = try Rig.init(t[0], t[1]);
        defer r.deinit();
        const e = &r.md.eeprom;
        if (t[2].size == 0x80 or t[2].size == 0x1000 or t[2].size == 0x10000) {
            e.* = .plug(r.rom, .codemasters, t[2]);
            @memset(r.md.saveRam(), 0xff);
        }
        try expectEqual(t[2], Chip{ .size = e.size, .page = e.page, .words = e.words });
        const save = r.md.saveRam();
        try std.testing.expect(std.mem.allEqual(u8, save, 0xff));
        if (e.board == .acclaim) r.md.write16(0x200000, 0);

        // two bytes from the last one of the chip: the second goes to the start of its page
        const last: u16 = @intCast(save.len - 1);
        const high: u8 = @truncate(last >> 8);
        const dev: u8 = if (t[2].words == 1) 0xa0 | high << 1 else 0xa0;
        const at = [_]u8{ dev, high, @truncate(last) };
        const address: []const u8 = if (t[2].words == 1) &.{ at[0], at[2] } else &at;
        r.start();
        try r.send(address);
        try r.send(&.{ 0x12, 0x34 });
        r.stop();
        try expectEqual(0x12, save[last]);
        try expectEqual(0x34, save[save.len - t[2].page]);
        try expectEqual(save.len - 2, std.mem.countScalar(u8, save, 0xff));

        // a random read sends the address as a write first, then the next read goes on from there
        save[0] = 0x56;
        save[1] = 0x78;
        r.start();
        try r.send(address);
        r.start();
        try r.send(&.{dev | 1});
        try expectEqualSlices(u8, &.{ 0x12, 0x56 }, &r.get(2));
        r.start();
        try r.send(&.{0xa1});
        try expectEqualSlices(u8, &.{0x78}, &r.get(1));

        // another device on the bus is called
        r.start();
        try expectEqual(1, r.put(0x60));
        r.stop();
    }
}

test "the rom shares the chip's address" {
    const r = try Rig.init("T-81406 ", 0x300000);
    defer r.deinit();
    @memset(r.rom[0x200000..], 0x5a);
    // acclaim: a word write chooses, bytes only drive the wires
    try expectEqual(0x5a5a, r.md.read16(0x200000));
    r.md.write16(0x200000, 0);
    try expectEqual(1, r.md.read16(0x200000) & 0xff);
    r.line(0, 0);
    try expectEqual(0, r.md.read16(0x2ffffe) & 0xff);
    r.md.write16(0x200000, 1);
    try expectEqual(0x5a5a, r.md.read16(0x200000));
    r.md.write16(0x200000, 0);
    r.md.reset();
    try expectEqual(0x5a5a, r.md.read16(0x200000));

    // sega: a130f1 does
    @memcpy(r.rom[0x183..][0..8], "00000000");
    @memcpy(r.rom[0x1b0..][0..12], "RA\xe8\x40\x00\x20\x00\x01\x00\x20\x00\x01");
    r.md.init(r.rom, .{});
    try expectEqual(0x5a5a, r.md.read16(0x200000));
    r.md.write8(0xa130f1, 1);
    try expectEqual(1, r.md.read8(0x200001));
    r.md.write8(0xa130f1, 0);
    try expectEqual(0x5a5a, r.md.read16(0x200000));
}

test "which cartridges have a chip" {
    var rom: [0x200]u8 = @splat(' ');
    try expectEqual(0, Eeprom.detect(&rom).size);
    // Rockman Mega World exists with battery ram too
    @memcpy(rom[0x180..0x18e], "GM T-12053 -00");
    try expectEqual(0x80, Eeprom.detect(&rom).size);
    @memcpy(rom[0x1b0..][0..12], "RA\xf8\x20\x00\x20\x00\x00\x00\x20\x3f\xff");
    try expectEqual(0, Eeprom.detect(&rom).size);
    // the header of the sega manual, for a game that isn't in the list
    @memcpy(rom[0x180..0x18e], "GM 00000000-00");
    try expectEqual(0, Eeprom.detect(&rom).size);
    @memcpy(rom[0x1b0..][0..12], "RA\xe8\x40\x00\x20\x00\x01\x00\x20\x00\x01");
    try expectEqual(0x80, Eeprom.detect(&rom).size);
    // Micro Machines Military and 96 only differ by their checksum
    @memset(rom[0x1b0..][0..12], ' ');
    rom[0x18e..0x190].* = .{ 0x16, 0x8b };
    try expectEqual(0, Eeprom.detect(&rom).size);
    rom[0..4].* = "DNLD".*;
    try expectEqual(0x400, Eeprom.detect(&rom).size);
    rom[0x18f] = 0x5e;
    try expectEqual(0x800, Eeprom.detect(&rom).size);
}
