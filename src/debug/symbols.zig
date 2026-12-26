// names of the addresses of a homebrew game, from its elf file or what nm, asm68k, as and vasm write
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Name = struct { text: []const u8, offset: u32 };
pub const Symbol = struct { addr: u32, text: []const u8 };

pub var list: []const Symbol = &.{}; // sorted by address
var values: std.StringHashMapUnmanaged(u32) = .empty; // what each name is worth, constants too
var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

// false when `text` holds no symbols, the names already known are then kept
pub fn load(text: []const u8) bool {
    var new: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    var l: Loader = .{ .gpa = new.allocator() };
    l.read(text) catch l.values.clearRetainingCapacity();
    if (l.values.count() == 0) {
        new.deinit();
        return false;
    }
    arena.deinit();
    arena = new;
    list = l.list.items;
    values = l.values;
    return true;
}

pub fn clear() void {
    _ = arena.reset(.free_all);
    list = &.{};
    values = .empty;
}

// the value as the tools wrote it: a ram address can be $FF8000, $FFFF8000 or $E0FF8000
pub fn find(name: []const u8) ?u32 {
    if (values.get(name)) |v| return v;
    // assemblers often change the case of all names
    var it = values.iterator();
    while (it.next()) |e| if (std.ascii.eqlIgnoreCase(e.key_ptr.*, name)) return e.value_ptr.*;
    return null;
}

// the closest symbol at or before `addr`
pub fn nameOf(addr: u32) ?Name {
    const a = onBus(addr);
    const n = std.sort.partitionPoint(Symbol, list, a + 1, before);
    if (n == 0 or a - list[n - 1].addr >= 0x10000) return null;
    // the first of an address is its best name
    const s = list[std.sort.partitionPoint(Symbol, list, list[n - 1].addr, before)];
    return .{ .text = s.text, .offset = a - s.addr };
}

// the name of exactly this address
pub fn at(addr: u32) ?[]const u8 {
    const n = nameOf(addr) orelse return null;
    return if (n.offset == 0) n.text else null;
}

fn before(a: u32, s: Symbol) bool {
    return s.addr < a;
}

// ram is mirrored from $E00000
fn onBus(v: u32) u32 {
    const a = v & 0xffffff;
    return if (a >= 0xe00000) a | 0xff0000 else a;
}

const Loader = struct {
    gpa: Allocator,
    list: std.ArrayList(Symbol) = .empty,
    values: std.StringHashMapUnmanaged(u32) = .empty,

    fn read(l: *Loader, text: []const u8) Allocator.Error!void {
        if (std.mem.startsWith(u8, text, "\x7fELF\x01\x02")) try l.elf(text) else if (std.mem.startsWith(u8, text, "MND")) try l.asm68k(text) else try l.lines(text);
        std.mem.sortUnstable(Symbol, l.list.items, {}, order);
        // a local label only has a meaning after the label above it
        var parent: []const u8 = "";
        for (l.list.items) |*s| {
            if (rank(s.text) != 2) {
                parent = s.text;
                continue;
            }
            s.text = try std.fmt.allocPrint(l.gpa, "{s}.{s}", .{ parent, s.text[1..] });
            try l.values.put(l.gpa, s.text, s.addr);
        }
    }

    fn add(l: *Loader, name: []const u8, value: u64, constant: bool) Allocator.Error!void {
        if (name.len == 0 or name.len > 255) return;
        for (name) |c| if (c <= ' ' or c > '~') return;
        const v: u32 = @truncate(value);
        const text = try l.gpa.dupe(u8, name);
        // sizes and counts would name code, but constants above the cartridge are registers and variables
        if (!constant or v >= 0x400000) try l.list.append(l.gpa, .{ .addr = onBus(v), .text = text });
        if (rank(name) != 2) try l.values.put(l.gpa, text, v);
    }

    fn elf(l: *Loader, data: []const u8) Allocator.Error!void {
        const sections = be32(data, 32) orelse return;
        const count = (be32(data, 48) orelse return) >> 16;
        for (0..count) |i| {
            const table = part(data, sections + i * 40, 40) orelse return;
            if (be32(table, 4).? != 2) continue;
            const symbols = part(data, be32(table, 16).?, be32(table, 20).?) orelse return;
            const names = part(data, sections + @as(u64, be32(table, 24).?) * 40, 40) orelse return;
            const strings = part(data, be32(names, 16).?, be32(names, 20).?) orelse return;
            for (0..symbols.len / 16) |k| {
                const s = symbols[k * 16 ..][0..16];
                const section = s[14..16];
                const name = be32(s, 0).?;
                // undefined symbols, sections and files are not places
                if (section[0] | section[1] == 0 or s[12] & 15 > 2 or name >= strings.len) continue;
                const text = strings[name..@min(strings.len, name + 256)];
                try l.add(std.mem.sliceTo(text, 0), be32(s, 4).?, section[0] == 0xff and section[1] == 0xf1);
            }
            return;
        }
    }

    // records of a little endian value, a type, a length and a name, clownassembler writes them too
    fn asm68k(l: *Loader, data: []const u8) Allocator.Error!void {
        var i: usize = 8;
        while (part(data, i, 6)) |r| {
            const name = part(data, i + 6, r[5]) orelse return;
            if (r[4] == 0 or r[4] > 6) return;
            try l.add(name, std.mem.readInt(u32, r[0..4], .little), r[4] == 1);
            i += 6 + name.len;
        }
    }

    const Format = enum { free, as, vasm };

    fn lines(l: *Loader, text: []const u8) Allocator.Error!void {
        var format: Format = .free;
        var body = text;
        // listings have the source first
        if (std.ascii.findIgnoreCase(text, "symbol table (")) |i| {
            format = .as;
            body = text[i..];
        } else if (std.mem.find(u8, text, "Symbols by name:")) |i| {
            format = .vasm;
            body = text[i..];
            body = body[0 .. std.mem.find(u8, body, " by value:") orelse body.len];
        }
        var constants = false;
        var it = std.mem.tokenizeAny(u8, body, if (format == .as) "|\n" else "\n");
        while (it.next()) |line| {
            // map files of as
            if (std.mem.cutPrefix(u8, line, "Symbols in Segment ")) |s| constants = std.mem.startsWith(u8, s, "NOTHING");
            try l.entry(line, format, constants);
        }
    }

    fn entry(l: *Loader, line: []const u8, format: Format, constants: bool) Allocator.Error!void {
        var it = std.mem.tokenizeAny(u8, line, " \t\r:=*");
        const a = it.next() orelse return;
        const b = it.next() orelse return;
        const c = it.next() orelse "";
        switch (format) {
            // `MAIN : 200 C`, or - after a constant
            .as => if (hex(b)) |v| if (c.len == 1) try l.add(a, v, c[0] == '-'),
            // `main A:00000200`, E for a constant and R for a list of registers
            .vasm => if (hex(c)) |v| if (b.len <= 2) try l.add(a, v, b[0] == 'E' or b[0] == 'R'),
            .free => if (number(a)) |v| {
                // `00000200 T main` from nm, or no type
                if (b.len == 1 and named(c)) return l.add(c, v, b[0] | 0x20 == 'a');
                if (named(b)) return l.add(b, v, false);
            } else if (named(a)) {
                // `main Int 200` in a map file, `main equ $200`, `main = $200`
                if (std.mem.eql(u8, b, "Int")) return if (hex(c)) |v| l.add(a, v, constants);
                if (number(if (std.ascii.eqlIgnoreCase(b, "equ")) c else b)) |v| try l.add(a, v, false);
            },
        }
    }
};

fn named(s: []const u8) bool {
    return s.len != 0 and (std.ascii.isAlphabetic(s[0]) or s[0] == '_' or s[0] == '@');
}

fn hex(s: []const u8) ?u64 {
    return std.fmt.parseInt(u64, s, 16) catch null;
}

// as free text has words made of a to f: a prefix, or the width of an address
fn number(s: []const u8) ?u64 {
    if (std.mem.cutPrefix(u8, s, "$") orelse std.mem.cutPrefix(u8, s, "0x")) |digits| return hex(digits);
    return if (s.len == 6 or s.len == 8 or s.len == 16) hex(s) else null;
}

// 2 for local labels, 1 for the names linkers and compilers add
fn rank(name: []const u8) u8 {
    return switch (name[0]) {
        '@', '.' => 2,
        '_' => 1,
        else => 0,
    };
}

fn order(_: void, a: Symbol, b: Symbol) bool {
    if (a.addr != b.addr) return a.addr < b.addr;
    if (rank(a.text) != rank(b.text)) return rank(a.text) < rank(b.text);
    return std.mem.lessThan(u8, a.text, b.text);
}

fn part(data: []const u8, start: u64, len: u32) ?[]const u8 {
    return if (start + len <= data.len) data[@intCast(start)..][0..len] else null;
}

fn be32(data: []const u8, i: u64) ?u32 {
    return std.mem.readInt(u32, (part(data, i, 4) orelse return null)[0..4], .big);
}

fn expectNames(text: []const u8, names: []const struct { u32, []const u8, u32 }) !void {
    try std.testing.expect(load(text));
    for (names) |n| {
        const s = nameOf(n[0]) orelse return error.NoName;
        try std.testing.expectEqualStrings(n[1], s.text);
        try std.testing.expectEqual(n[2], s.offset);
    }
}

test "text files" {
    defer clear();
    // nm -n -l of sgdk
    try expectNames(
        \\         U missing
        \\00000000 T _start
        \\00000100 a SIZE
        \\00000200 T __text
        \\00000200 T main /home/me/src/main.c:12
        \\e0ff0000 B player
        \\e0ff0004 b count.3
        \\
    , &.{ .{ 0x200, "main", 0 }, .{ 0x1fe, "_start", 0x1fe }, .{ 0xff0002, "player", 2 }, .{ 0xffff0004, "count.3", 0 }, .{ 0xe10000, "player", 0 } });
    try std.testing.expectEqual(null, nameOf(0x20000));
    try std.testing.expectEqual(0x100, find("SIZE"));
    try std.testing.expectEqual(0xe0ff0000, find("Player"));
    try std.testing.expectEqual(5, list.len);
    // the listing of vasm
    try expectNames(
        \\00:00000200 4E71                 3: main: nop
        \\
        \\Symbols by name:
        \\SCREEN_W                         E:00000140
        \\main                             A:00000200
        \\player_x                         A:FFFF8000
        \\
        \\Symbols by value:
        \\00000140 SCREEN_W
    , &.{ .{ 0x200, "main", 0 }, .{ 0xff8000, "player_x", 0 } });
    try std.testing.expectEqual(null, at(0x140));
    // the listing of as
    try expectNames(
        \\       4/       0 : 4E71                main: nop
        \\  Symbol Table (* = unused):
        \\*DATE :                  "12/26/26" - | *CONSTPI :        3.141592653589793 - |
        \\*MAIN :                           0 C |  MAIN.LOOP :                     1C C |
        \\*PLAYER_X :        FFFFFFFFFFFF8000 C | *SCREEN_W :                     140 - |
        \\     27 symbols
    , &.{ .{ 0x1c, "MAIN.LOOP", 0 }, .{ 2, "MAIN", 2 }, .{ 0xff8000, "PLAYER_X", 0 } });
    try std.testing.expectEqual(0x140, find("screen_w"));
    try std.testing.expectEqual(3, list.len);
    // the map file of as
    try expectNames(
        \\    4:00000000     5:00000002
        \\Symbols in Segment NOTHING
        \\DATE                                  String 12/26/26                  -1  0 1
        \\SCREEN_W                              Int    140                       -1  0 0
        \\VDP_CTRL                              Int    C00004                    -1  0 0
        \\
        \\Symbols in Segment CODE
        \\OTHER                                 Int    4                         -1  0 0
    , &.{ .{ 4, "OTHER", 0 }, .{ 0xc00004, "VDP_CTRL", 0 } });
    try std.testing.expectEqual(2, list.len);
    // equates, and the names of blastem
    try expectNames("main: equ $200\r\nplayer = $ff8000\r\n000300=other\r\n", &.{ .{ 0x200, "main", 0 }, .{ 0xff8000, "player", 0 }, .{ 0x300, "other", 0 } });
    // the names stay when a file has none
    try std.testing.expect(!load("nothing here\n1234 abcd\n"));
    try std.testing.expectEqual(0x200, find("main"));
}

test "asm68k symbols" {
    defer clear();
    const file = "MND\x01\x00\x00\x00\x00" ++ "\x00\x02\x00\x00\x02\x04main" ++ "\x00\x02\x00\x00\x06\x05@loop" ++ "\x40\x01\x00\x00\x01\x05WIDTH" ++ "\x00\x80\xff\xff\x02\x06player";
    try expectNames(file, &.{ .{ 0x200, "main", 0 }, .{ 0xff8001, "player", 1 } });
    try std.testing.expectEqual(0x200, find("main.loop"));
    try std.testing.expectEqual(0x140, find("WIDTH"));
    try std.testing.expectEqual(null, find("@loop"));
    // cut anywhere it still loads what is whole
    for (0..file.len) |n| _ = load(file[0..n]);
}

test "elf file" {
    defer clear();
    // strings at 52, symbols at 64, then the sections of both
    var file: [192]u8 = @splat(0);
    const words = [_]struct { u8, u32 }{
        .{ 0, 0x7f454c46 }, .{ 4, 0x01020100 }, .{ 32, 112 }, .{ 48, 0x00020000 },
        .{ 64, 1 }, .{ 68, 0x204 - 4 }, .{ 76, 0x12000001 }, // main, a function
        .{ 80, 6 }, .{ 84, 0xe0ff0010 }, .{ 92, 0x11000002 }, // buf, an object
        .{ 96, 1 },        .{ 100, 0x900 }, // main again, undefined
        .{ 112 + 4, 3 },   .{ 112 + 16, 52 },
        .{ 112 + 20, 12 }, .{ 152 + 4, 2 },
        .{ 152 + 16, 64 }, .{ 152 + 20, 48 },
    };
    for (words) |w| std.mem.writeInt(u32, file[w[0]..][0..4], w[1], .big);
    file[53..61].* = "main\x00buf".*;
    try expectNames(&file, &.{ .{ 0x204, "main", 4 }, .{ 0xff0010, "buf", 0 } });
    try std.testing.expectEqual(2, list.len);
    var bad: [file.len]u8 = undefined;
    for (0..file.len) |i| {
        bad = file;
        bad[i] = 0xff;
        _ = load(&bad);
        _ = load(file[0..i]);
    }
}
