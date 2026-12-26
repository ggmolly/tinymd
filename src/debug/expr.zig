// evaluates "d0 == $10 && [player_x].w > 3" for conditions, watches and address boxes, unsigned on 32 bits like c
// $ or 0x is hexadecimal, % binary; z.hl is a z80 register, d0.w a part of one; [a] reads a word of the 68000 bus
const std = @import("std");
const debug = @import("../debug.zig");
const symbols = @import("symbols.zig");

// null when the text is wrong, or the value depends on memory that can't be read
pub fn eval(text: []const u8) ?u32 {
    var p: Parser = .{ .rest = text };
    const v = p.binary(0) catch return null;
    return if (p.rest.len == 0) v else null;
}

// what a cpu would read, null where a read has side effects or finds nothing

pub fn peek8(addr: u32) ?u8 {
    return if (debug.md.byteAt(addr)) |b| b.* else null;
}

pub fn peek16(addr: u32) ?u16 {
    return @as(u16, peek8(addr) orelse return null) << 8 | (peek8(addr +% 1) orelse return null);
}

pub fn peekZ80(addr: u16) ?u8 {
    const sub = &debug.md.sub;
    if (addr < 0x4000) return sub.ram[addr & 0x1fff];
    // its window on the 68000 bus can't show its own area
    return if (addr < 0x8000 or sub.bank >> 16 == 0xa0) null else peek8(sub.bank | (addr & 0x7fff));
}

const Op = enum { shl, shr, le, ge, eq, ne, all, any, lt, gt, add, sub, mul, div, rem, and_, xor, or_ };
const ops = [_]struct { []const u8, u8 }{
    .{ "<<", 8 }, .{ ">>", 8 }, .{ "<=", 7 }, .{ ">=", 7 }, .{ "==", 6 }, .{ "!=", 6 }, .{ "&&", 2 }, .{ "||", 1 }, .{ "<", 7 },
    .{ ">", 7 },  .{ "+", 9 },  .{ "-", 9 },  .{ "*", 10 }, .{ "/", 10 }, .{ "%", 10 }, .{ "&", 5 },  .{ "^", 4 },  .{ "|", 3 },
};

const Parser = struct {
    rest: []const u8,

    const Error = error{Syntax};

    fn eat(p: *Parser, s: []const u8) bool {
        p.rest = std.mem.trimStart(u8, p.rest, " \t");
        p.rest = std.mem.cutPrefix(u8, p.rest, s) orelse return false;
        return true;
    }

    fn expect(p: *Parser, s: []const u8) Error!void {
        if (!p.eat(s)) return error.Syntax;
    }

    // operators that bind at least as much as `min`
    fn binary(p: *Parser, min: u8) Error!?u32 {
        var a = try p.unary();
        while (true) {
            const rest = p.rest;
            const i = for (ops, 0..) |o, i| {
                if (p.eat(o[0])) break i;
            } else return a;
            if (ops[i][1] < min) {
                p.rest = rest;
                return a;
            }
            a = apply(@fromBackingInt(@as(@typeInfo(Op).@"enum".tag_type, @intCast(i))), a, try p.binary(ops[i][1] + 1));
        }
    }

    fn unary(p: *Parser) Error!?u32 {
        if (p.eat("-")) return if (try p.unary()) |v| 0 -% v else null;
        if (p.eat("~")) return if (try p.unary()) |v| ~v else null;
        if (p.eat("!")) return if (try p.unary()) |v| @intFromBool(v == 0) else null;
        if (p.eat("(")) {
            const v = try p.binary(0);
            try p.expect(")");
            return v;
        }
        if (p.eat("[")) {
            const a = try p.binary(0);
            try p.expect("]");
            const size = sizeOf(p.rest);
            if (size != null) p.rest = p.rest[2..];
            return peek(a orelse return null, size orelse 2);
        }
        if (p.eat("$") or p.eat("0x")) return try p.number(16);
        if (p.eat("%")) return try p.number(2);
        const name = p.word();
        if (name.len == 0) return error.Syntax;
        if (std.ascii.isDigit(name[0])) return std.fmt.parseInt(u32, name, 10) catch error.Syntax;
        if (named(name)) |v| return v;
        const dot = name.len -| 2;
        const size = sizeOf(name[dot..]) orelse return error.Syntax;
        const v = named(name[0..dot]) orelse return error.Syntax;
        return if (size == 4) v else v & (@as(u32, 1) << @intCast(size * 8)) - 1;
    }

    fn number(p: *Parser, base: u8) Error!u32 {
        return std.fmt.parseInt(u32, p.word(), base) catch error.Syntax;
    }

    fn word(p: *Parser) []const u8 {
        const n = for (p.rest, 0..) |c, i| {
            if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "_.@$'", c) == null) break i;
        } else p.rest.len;
        defer p.rest = p.rest[n..];
        return p.rest[0..n];
    }
};

// bytes of a .b .w .l suffix
fn sizeOf(s: []const u8) ?u8 {
    if (s.len < 2 or s[0] != '.' or (s.len > 2 and std.ascii.isAlphanumeric(s[2]))) return null;
    return switch (s[1] | 0x20) {
        'b' => 1,
        'w' => 2,
        'l' => 4,
        else => null,
    };
}

fn peek(addr: u32, size: u8) ?u32 {
    var v: u32 = 0;
    for (0..size) |i| v = v << 8 | (peek8(addr +% @as(u32, @intCast(i))) orelse return null);
    return v;
}

fn apply(o: Op, left: ?u32, right: ?u32) ?u32 {
    // one side can be enough when the other can't be read
    if (o == .all and (left == 0 or right == 0)) return 0;
    if (o == .any and ((left orelse 0) != 0 or (right orelse 0) != 0)) return 1;
    const a = left orelse return null;
    const b = right orelse return null;
    return switch (o) {
        .shl => if (b < 32) a << @intCast(b) else 0,
        .shr => if (b < 32) a >> @intCast(b) else 0,
        .le => @intFromBool(a <= b),
        .ge => @intFromBool(a >= b),
        .lt => @intFromBool(a < b),
        .gt => @intFromBool(a > b),
        .eq => @intFromBool(a == b),
        .ne => @intFromBool(a != b),
        .all => 1,
        .any => 0,
        .add => a +% b,
        .sub => a -% b,
        .mul => a *% b,
        .div => if (b != 0) a / b else null,
        .rem => if (b != 0) a % b else null,
        .and_ => a & b,
        .xor => a ^ b,
        .or_ => a | b,
    };
}

fn named(name: []const u8) ?u32 {
    var buf: [6]u8 = undefined;
    if (name.len <= buf.len) {
        const s = std.ascii.lowerString(&buf, name);
        if (if (std.mem.cutPrefix(u8, s, "z.")) |r| z80(r) else m68k(s)) |v| return v;
    }
    return symbols.find(name);
}

fn m68k(s: []const u8) ?u32 {
    const cpu = &debug.md.cpu;
    if (s.len == 2 and s[1] >= '0' and s[1] <= '7') {
        if (s[0] == 'd') return cpu.d[s[1] - '0'];
        if (s[0] == 'a') return cpu.a[s[1] - '0'];
    }
    if (std.mem.eql(u8, s, "sp")) return cpu.a[7];
    // the cpu is always two words ahead
    if (std.mem.eql(u8, s, "pc")) return cpu.pc -% 4 & 0xffffff;
    if (std.mem.eql(u8, s, "sr")) return cpu.sr;
    if (std.mem.eql(u8, s, "ccr")) return cpu.sr & 0xff;
    return null;
}

// a quote after the name is for the other set, like z.af'
fn z80(s: []const u8) ?u32 {
    const cpu = &debug.md.sub.cpu;
    const name = std.mem.cutSuffix(u8, s, "'") orelse s;
    const r: []const u8 = if (name.len < s.len) &cpu.alt else &cpu.r;
    const single = [_][]const u8{ "b", "c", "d", "e", "h", "l", "f", "a", "ixh", "ixl", "iyh", "iyl" };
    for (single[0..r.len], r) |n, v| if (std.mem.eql(u8, name, n)) return v;
    const pair = [_][]const u8{ "bc", "de", "hl", "af", "ix", "iy" };
    for (pair[0 .. r.len / 2], 0..) |n, i| if (std.mem.eql(u8, name, n)) {
        // f is stored before a
        const hi = if (i == 3) 7 else i * 2;
        return @as(u32, r[hi]) << 8 | r[hi ^ 1];
    };
    if (std.mem.eql(u8, s, "sp")) return cpu.sp;
    if (std.mem.eql(u8, s, "pc")) return cpu.pc;
    if (std.mem.eql(u8, s, "i")) return cpu.i;
    if (std.mem.eql(u8, s, "r")) return cpu.rfsh;
    return null;
}

test eval {
    const gpa = std.testing.allocator;
    const md = try gpa.create(@import("../md.zig").Md);
    defer gpa.destroy(md);
    var rom: [0x400]u8 = @splat(0);
    rom[0x200..0x204].* = .{ 0x12, 0x34, 0x56, 0x78 };
    md.init(&rom, .{});
    debug.md = md;
    try std.testing.expect(symbols.load("00000200 T table\ne0ff0010 B player.x\n"));
    defer symbols.clear();
    md.cpu.d[0] = 0xffff0010;
    md.cpu.a[7] = 0xfffffe00;
    md.cpu.pc = 0x208;
    md.cpu.sr = 0x2704;
    md.ram[0x10..0x12].* = .{ 0xab, 0xcd };
    md.sub.cpu.r = .{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 };
    md.sub.cpu.alt[7] = 0x55;
    md.sub.ram[5] = 0x99;
    const expect = [_]struct { []const u8, ?u32 }{
        .{ "12", 12 },
        .{ " $fF + 0x10+%101 ", 0x114 },
        .{ "2+3*4", 14 },
        .{ "(2+3)*4", 20 },
        .{ "10-3-2", 5 },
        .{ "-1", 0xffffffff },
        .{ "~0 >> 28", 15 },
        .{ "!0 + !7", 1 },
        .{ "1 << 4 | 3 ^ 1 & 1", 0x12 },
        .{ "1 + 1 << 2 == 8", 1 },
        .{ "7 % 4 - 7 / 4", 2 },
        .{ "1 << 32", 0 },
        .{ "3 >= 3 && 2 < 3 && !(3 > 3) && 3 <= 3 && 1 != 2", 1 },
        .{ "D0", 0xffff0010 },
        .{ "d0.w == $10 && d0.b == 16 && d0.l != 16", 1 },
        .{ "sp", 0xfffffe00 },
        .{ "pc", 0x204 },
        .{ "sr", 0x2704 },
        .{ "ccr", 4 },
        .{ "z.a", 8 },
        .{ "z.af", 0x0807 },
        .{ "z.hl", 0x0506 },
        .{ "z.ix+z.iyl", 0x090a + 12 },
        .{ "z.a'", 0x55 },
        .{ "table", 0x200 },
        .{ "[table]", 0x1234 },
        .{ "[table+1].b", 0x34 },
        .{ "[table].l", 0x12345678 },
        .{ "[$ff0000 + [table + 2].b - $46].b", 0xab },
        .{ "[player.x].w == $abcd && [PLAYER.X].b > 3", 1 },
        .{ "[$a00005].b", 0x99 },
        .{ "[$c00004].w", null },
        .{ "[$a10003].b == 0", null },
        .{ "0 && [$c00004].w", 0 },
        .{ "[$c00004].w || 1", 1 },
        .{ "1/0", null },
        .{ "1 +", null },
        .{ "(1", null },
        .{ "1 2", null },
        .{ "nobody", null },
        .{ "z.", null },
        .{ "", null },
        .{ "$100000000", null },
        .{ "0 && nobody", null },
    };
    for (expect) |e| {
        errdefer std.debug.print("{s}\n", .{e[0]});
        try std.testing.expectEqual(e[1], eval(e[0]));
    }
    try std.testing.expectEqual(0x99, peekZ80(0x2005));
    md.sub.bank = 0xff8000;
    md.ram[0x8003] = 0x42;
    try std.testing.expectEqual(0x42, peekZ80(0x8003));
    try std.testing.expectEqual(null, peekZ80(0x4000));
}
