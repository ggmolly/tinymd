// 68000 disassembler, motorola syntax as asm68k reads it
const std = @import("std");
const m68k = @import("../m68k.zig");
const symbols = @import("symbols.zig");

// a call comes back to the next instruction, a jump does not and neither does an illegal opcode
pub const Flow = enum(u8) { next, branch, jump, call, ret };
pub const Ins = struct {
    len: u8, // in bytes
    text: []const u8, // points into buf
    flow: Flow = .next,
    target: ?u32 = null, // where a branch, jump or call goes when the code says it
};

const Op = struct { mask: u16, value: u16, ea: u12, flow: Flow, text: []const u8 };

// bits of an opcode that have to match, letters are operands
pub fn bits(comptime pattern: []const u8) struct { u16, u16 } {
    var mask: u16 = 0;
    var value: u16 = 0;
    for (pattern) |c| if (c != ' ') {
        mask = mask << 1 | @intFromBool(c == '0' or c == '1');
        value = value << 1 | @intFromBool(c == '1');
    };
    return .{ mask, value };
}

// `ea` is the set of modes the instruction takes, 0 when it has none
fn op(comptime pattern: []const u8, ea: u12, flow: Flow, text: []const u8) Op {
    const mask, const value = bits(pattern);
    return .{ .mask = mask, .value = value, .ea = ea, .flow = flow, .text = text };
}

const all = m68k.ea_all;
const data = m68k.ea_data;
const alt = m68k.ea_alt;
const dalt = m68k.ea_dalt;
const malt = m68k.ea_malt;
const ctrl = m68k.ea_ctrl;

// capitals in the text: S size in bits 7-6, E operand in bits 5-0, M destination of move, D A register in bits 11-9,
// Y X data or address register in bits 2-0, others in operand()
const table = blk: {
    @setEvalBranchQuota(20000);
    break :blk [_]Op{
        op("0000 000 000 111 100", 0, .next, "ori.b I,ccr"),
        op("0000 000 001 111 100", 0, .next, "ori.w I,sr"),
        op("0000 001 000 111 100", 0, .next, "andi.b I,ccr"),
        op("0000 001 001 111 100", 0, .next, "andi.w I,sr"),
        op("0000 101 000 111 100", 0, .next, "eori.b I,ccr"),
        op("0000 101 001 111 100", 0, .next, "eori.w I,sr"),
        op("0000 000 0ss mmm rrr", dalt, .next, "oriS I,E"),
        op("0000 001 0ss mmm rrr", dalt, .next, "andiS I,E"),
        op("0000 010 0ss mmm rrr", dalt, .next, "subiS I,E"),
        op("0000 011 0ss mmm rrr", dalt, .next, "addiS I,E"),
        op("0000 101 0ss mmm rrr", dalt, .next, "eoriS I,E"),
        op("0000 110 0ss mmm rrr", dalt, .next, "cmpiS I,E"),
        op("0000 100 000 mmm rrr", data & ~@as(u12, 0x800), .next, "btst I,E"),
        op("0000 100 001 mmm rrr", dalt, .next, "bchg I,E"),
        op("0000 100 010 mmm rrr", dalt, .next, "bclr I,E"),
        op("0000 100 011 mmm rrr", dalt, .next, "bset I,E"),
        op("0000 ddd 100 mmm rrr", data, .next, "btst D,E"),
        op("0000 ddd 101 mmm rrr", dalt, .next, "bchg D,E"),
        op("0000 ddd 110 mmm rrr", dalt, .next, "bclr D,E"),
        op("0000 ddd 111 mmm rrr", dalt, .next, "bset D,E"),
        op("0000 ddd 100 001 aaa", 0, .next, "movep.w P,D"),
        op("0000 ddd 101 001 aaa", 0, .next, "movep.l P,D"),
        op("0000 ddd 110 001 aaa", 0, .next, "movep.w D,P"),
        op("0000 ddd 111 001 aaa", 0, .next, "movep.l D,P"),
        op("0010 aaa 001 mmm rrr", all, .next, "movea.l E,A"),
        op("0011 aaa 001 mmm rrr", all, .next, "movea.w E,A"),
        op("0001 rrr mmm mmm rrr", all, .next, "move.b E,M"),
        op("0010 rrr mmm mmm rrr", all, .next, "move.l E,M"),
        op("0011 rrr mmm mmm rrr", all, .next, "move.w E,M"),
        op("0100 000 011 mmm rrr", dalt, .next, "move.w sr,E"),
        op("0100 010 011 mmm rrr", data, .next, "move.w E,ccr"),
        op("0100 011 011 mmm rrr", data, .next, "move.w E,sr"),
        op("0100 000 0ss mmm rrr", dalt, .next, "negxS E"),
        op("0100 001 0ss mmm rrr", dalt, .next, "clrS E"),
        op("0100 010 0ss mmm rrr", dalt, .next, "negS E"),
        op("0100 011 0ss mmm rrr", dalt, .next, "notS E"),
        op("0100 101 0ss mmm rrr", dalt, .next, "tstS E"),
        op("0100 101 011 mmm rrr", dalt, .next, "tas E"),
        op("0100 101 011 111 100", 0, .jump, "illegal"),
        op("0100 100 000 mmm rrr", dalt, .next, "nbcd E"),
        op("0100 100 001 000 ddd", 0, .next, "swap Y"),
        op("0100 100 001 mmm rrr", ctrl, .next, "pea E"),
        op("0100 100 010 000 ddd", 0, .next, "ext.w Y"),
        op("0100 100 011 000 ddd", 0, .next, "ext.l Y"),
        op("0100 100 010 mmm rrr", 0x1f4, .next, "movem.w L,E"),
        op("0100 100 011 mmm rrr", 0x1f4, .next, "movem.l L,E"),
        op("0100 110 010 mmm rrr", ctrl | 8, .next, "movem.w E,L"),
        op("0100 110 011 mmm rrr", ctrl | 8, .next, "movem.l E,L"),
        op("0100 111 001 00v vvv", 0, .call, "trap V"),
        op("0100 111 001 010 aaa", 0, .next, "link X,N"),
        op("0100 111 001 011 aaa", 0, .next, "unlk X"),
        op("0100 111 001 100 aaa", 0, .next, "move.l X,usp"),
        op("0100 111 001 101 aaa", 0, .next, "move.l usp,X"),
        op("0100 111 001 110 000", 0, .next, "reset"),
        op("0100 111 001 110 001", 0, .next, "nop"),
        op("0100 111 001 110 010", 0, .next, "stop W"),
        op("0100 111 001 110 011", 0, .ret, "rte"),
        op("0100 111 001 110 101", 0, .ret, "rts"),
        op("0100 111 001 110 110", 0, .next, "trapv"),
        op("0100 111 001 110 111", 0, .ret, "rtr"),
        op("0100 111 010 mmm rrr", ctrl, .call, "jsr E"),
        op("0100 111 011 mmm rrr", ctrl, .jump, "jmp E"),
        op("0100 aaa 111 mmm rrr", ctrl, .next, "lea E,A"),
        op("0100 ddd 110 mmm rrr", data, .next, "chk.w E,D"),
        op("0101 ccc c11 001 ddd", 0, .branch, "dbC Y,T"),
        op("0101 ccc c11 mmm rrr", dalt, .next, "sC E"),
        op("0101 qqq 0ss mmm rrr", alt, .next, "addqS Q,E"),
        op("0101 qqq 1ss mmm rrr", alt, .next, "subqS Q,E"),
        op("0110 000 0dd ddd ddd", 0, .jump, "braB"),
        op("0110 000 1dd ddd ddd", 0, .call, "bsrB"),
        op("0110 ccc cdd ddd ddd", 0, .branch, "bCB"),
        op("0111 ddd 0nn nnn nnn", 0, .next, "moveq K,D"),
        op("1000 ddd 011 mmm rrr", data, .next, "divu.w E,D"),
        op("1000 ddd 111 mmm rrr", data, .next, "divs.w E,D"),
        op("1000 ddd 100 000 ddd", 0, .next, "sbcd Y,D"),
        op("1000 aaa 100 001 aaa", 0, .next, "sbcd -(X),-(A)"),
        op("1000 ddd 0ss mmm rrr", data, .next, "orS E,D"),
        op("1000 ddd 1ss mmm rrr", malt, .next, "orS D,E"),
        op("1001 aaa 011 mmm rrr", all, .next, "suba.w E,A"),
        op("1001 aaa 111 mmm rrr", all, .next, "suba.l E,A"),
        op("1001 ddd 1ss 000 ddd", 0, .next, "subxS Y,D"),
        op("1001 aaa 1ss 001 aaa", 0, .next, "subxS -(X),-(A)"),
        op("1001 ddd 0ss mmm rrr", all, .next, "subS E,D"),
        op("1001 ddd 1ss mmm rrr", malt, .next, "subS D,E"),
        op("1011 aaa 011 mmm rrr", all, .next, "cmpa.w E,A"),
        op("1011 aaa 111 mmm rrr", all, .next, "cmpa.l E,A"),
        op("1011 aaa 1ss 001 aaa", 0, .next, "cmpmS (X)+,(A)+"),
        op("1011 ddd 0ss mmm rrr", all, .next, "cmpS E,D"),
        op("1011 ddd 1ss mmm rrr", dalt, .next, "eorS D,E"),
        op("1100 ddd 011 mmm rrr", data, .next, "mulu.w E,D"),
        op("1100 ddd 111 mmm rrr", data, .next, "muls.w E,D"),
        op("1100 ddd 100 000 ddd", 0, .next, "abcd Y,D"),
        op("1100 aaa 100 001 aaa", 0, .next, "abcd -(X),-(A)"),
        op("1100 ddd 101 000 ddd", 0, .next, "exg D,Y"),
        op("1100 aaa 101 001 aaa", 0, .next, "exg A,X"),
        op("1100 ddd 110 001 aaa", 0, .next, "exg D,X"),
        op("1100 ddd 0ss mmm rrr", data, .next, "andS E,D"),
        op("1100 ddd 1ss mmm rrr", malt, .next, "andS D,E"),
        op("1101 aaa 011 mmm rrr", all, .next, "adda.w E,A"),
        op("1101 aaa 111 mmm rrr", all, .next, "adda.l E,A"),
        op("1101 ddd 1ss 000 ddd", 0, .next, "addxS Y,D"),
        op("1101 aaa 1ss 001 aaa", 0, .next, "addxS -(X),-(A)"),
        op("1101 ddd 0ss mmm rrr", all, .next, "addS E,D"),
        op("1101 ddd 1ss mmm rrr", malt, .next, "addS D,E"),
        op("1110 000 g11 mmm rrr", malt, .next, "asG.w E"),
        op("1110 001 g11 mmm rrr", malt, .next, "lsG.w E"),
        op("1110 010 g11 mmm rrr", malt, .next, "roxG.w E"),
        op("1110 011 g11 mmm rrr", malt, .next, "roG.w E"),
        op("1110 qqq gss 000 ddd", 0, .next, "asGS Q,Y"),
        op("1110 qqq gss 001 ddd", 0, .next, "lsGS Q,Y"),
        op("1110 qqq gss 010 ddd", 0, .next, "roxGS Q,Y"),
        op("1110 qqq gss 011 ddd", 0, .next, "roGS Q,Y"),
        op("1110 ddd gss 100 ddd", 0, .next, "asGS D,Y"),
        op("1110 ddd gss 101 ddd", 0, .next, "lsGS D,Y"),
        op("1110 ddd gss 110 ddd", 0, .next, "roxGS D,Y"),
        op("1110 ddd gss 111 ddd", 0, .next, "roGS D,Y"),
    };
};

// what both disassemblers write
pub const Text = struct {
    w: std.Io.Writer,

    // a line too long for its buffer is cut
    pub fn str(t: *Text, s: []const u8) void {
        t.w.writeAll(s) catch {};
    }

    pub fn char(t: *Text, c: u8) void {
        t.w.writeByte(c) catch {};
    }

    // hexadecimal with at least `digits` digits
    pub fn hex(t: *Text, v: u32, digits: usize) void {
        t.char('$');
        t.w.printInt(v, 16, .upper, .{ .width = digits, .fill = '0' }) catch {};
    }

    pub fn num(t: *Text, v: u32) void {
        if (v < 10) t.char('0' + @as(u8, @intCast(v))) else t.hex(v, 1);
    }

    // `at` is the address on the 68000 bus
    pub fn addr(t: *Text, v: u32, digits: usize, at: u32) void {
        if (symbols.at(at)) |name| t.str(name[0..@min(name.len, 36)]) else t.hex(v, digits);
    }
};

const Decoder = struct {
    read: *const fn (u32) u16,
    pc: u32, // of the next word
    op: u16,
    t: Text,
    size: u8 = 'w', // b w l
    list: u16 = 0, // registers of movem
    target: ?u32 = null,

    fn next(d: *Decoder) u16 {
        defer d.pc +%= 2;
        return d.read(d.pc & 0xffffff);
    }

    fn long(d: *Decoder) u32 {
        const hi: u32 = d.next();
        return hi << 16 | d.next();
    }

    fn reg(d: *Decoder, kind: u8, shift: u4) void {
        const n: u8 = @as(u3, @truncate(d.op >> shift));
        d.name(if (kind == 'a') n + 8 else n);
    }

    // d0-d7 then a0-a7
    fn name(d: *Decoder, n: u8) void {
        if (n == 15) return d.t.str("sp");
        d.t.str(&.{ @as(u8, if (n < 8) 'd' else 'a'), '0' + (n & 7) });
    }

    fn signed(d: *Decoder, v: i32) void {
        if (v < 0) d.t.char('-');
        d.t.num(@abs(v));
    }

    fn imm(d: *Decoder) void {
        d.t.char('#');
        d.t.num(switch (d.size) {
            'b' => d.next() & 0xff,
            'w' => d.next(),
            else => d.long(),
        });
    }

    fn jump(d: *Decoder, to: u32) void {
        d.target = to & 0xffffff;
        d.t.addr(to & 0xffffff, 6, to);
    }

    // ,xn.s) after the base of an indexed mode
    fn index(d: *Decoder, ext: u16) void {
        d.t.char(',');
        d.name(@intCast(ext >> 12));
        d.t.str(if (ext & 0x800 != 0) ".l)" else ".w)");
    }

    fn ea(d: *Decoder, mode: u3, r: u3) void {
        const a = @as(u8, r) + 8;
        const base = d.pc;
        switch (mode) {
            0 => return d.name(r),
            1 => return d.name(a),
            2, 3, 4 => if (mode == 4) d.t.char('-'),
            5 => d.signed(sext(i16, d.next())),
            6 => {
                const ext = d.next();
                d.signed(sext(i8, ext));
                d.t.char('(');
                d.name(a);
                return d.index(ext);
            },
            7 => switch (r) {
                0, 1 => {
                    const v: u32 = if (r == 0) @bitCast(sext(i16, d.next())) else d.long();
                    d.target = v & 0xffffff;
                    d.t.char('(');
                    d.t.addr(v, if (r == 0) 4 else 6, v);
                    return d.t.str(if (r == 0) ").w" else ").l");
                },
                2 => {
                    d.jump(base +% @as(u32, @bitCast(sext(i16, d.next()))));
                    return d.t.str("(pc)");
                },
                3 => {
                    const ext = d.next();
                    const v = base +% @as(u32, @bitCast(sext(i8, ext))) & 0xffffff;
                    d.t.addr(v, 6, v);
                    d.t.str("(pc");
                    return d.index(ext);
                },
                else => return d.imm(),
            },
        }
        d.t.char('(');
        d.name(a);
        d.t.str(if (mode == 3) ")+" else ")");
    }

    // d0-d3/a0, bit 0 is d0
    fn regs(d: *Decoder, list: u16) void {
        if (list == 0) return d.t.str("#0");
        var n: u8 = 0;
        var sep = false;
        while (n < 16) : (n += 1) if (list >> @intCast(n) & 1 != 0) {
            if (sep) d.t.char('/');
            sep = true;
            d.name(n);
            const first = n;
            while (n & 7 != 7 and list >> @intCast(n + 1) & 1 != 0) n += 1;
            if (n == first) continue;
            d.t.char('-');
            d.name(n);
        };
    }

    fn operand(d: *Decoder, c: u8) void {
        const w = d.op;
        const base = d.pc;
        switch (c) {
            'S' => d.t.str(&.{ '.', d.size }),
            'E' => d.ea(@truncate(w >> 3), @truncate(w)),
            'M' => d.ea(@truncate(w >> 6), @truncate(w >> 9)),
            'D' => d.reg('d', 9),
            'A' => d.reg('a', 9),
            'Y' => d.reg('d', 0),
            'X' => d.reg('a', 0),
            'P' => d.ea(5, @truncate(w)),
            'I' => d.imm(),
            'W' => { // a word even when small
                d.t.char('#');
                d.t.hex(d.next(), 4);
            },
            'N' => { // signed word
                d.t.char('#');
                d.signed(sext(i16, d.next()));
            },
            'K' => { // signed byte of the opcode
                d.t.char('#');
                d.signed(sext(i8, w));
            },
            'Q' => d.t.str(&.{ '#', '0' + @as(u8, if (w >> 9 & 7 == 0) 8 else @intCast(w >> 9 & 7)) }),
            'V' => {
                d.t.char('#');
                d.t.num(w & 15);
            },
            'G' => d.t.char(if (w & 0x100 != 0) 'l' else 'r'),
            'C' => d.t.str(std.mem.trimEnd(u8, "t f hilscccsneeqvcvsplmigeltgtle"[(w >> 8 & 15) * 2 ..][0..2], " ")),
            'L' => d.regs(if (w >> 3 & 7 == 4) @bitReverse(d.list) else d.list),
            'T' => d.jump(base +% @as(u32, @bitCast(sext(i16, d.next())))),
            'B' => { // distance in the opcode, or in the next word
                d.t.str(if (w & 0xff == 0) ".w " else ".s ");
                d.jump(base +% @as(u32, @bitCast(if (w & 0xff == 0) sext(i16, d.next()) else sext(i8, w))));
            },
            else => d.t.char(c),
        }
    }
};

fn sext(comptime T: type, v: u16) i32 {
    return @as(T, @truncate(@as(i16, @bitCast(v))));
}

fn takes(o: *const Op, w: u16, size: u8) bool {
    if (o.ea == 0) return true;
    // a byte of an address register can't be used
    if (!m68k.eaOk(@truncate(w >> 3), @truncate(w), if (size == 'b') o.ea & ~@as(u12, 2) else o.ea)) return false;
    return o.text[o.text.len - 1] != 'M' or m68k.eaOk(@truncate(w >> 6), @truncate(w >> 9), dalt);
}

// `read` returns the word at an even address and has no side effect
pub fn decode(read: *const fn (u32) u16, pc: u32, buf: *[96]u8) Ins {
    var d: Decoder = .{ .read = read, .pc = pc, .op = undefined, .t = .{ .w = .fixed(buf) } };
    d.op = d.next();
    for (&table) |*o| {
        if (d.op & o.mask != o.value) continue;
        d.size = if (std.mem.findScalar(u8, o.text, '.')) |i| o.text[i + 1] else if (std.mem.findScalar(u8, o.text, 'S') != null) "bwl-"[d.op >> 6 & 3] else 'b';
        if (d.size == '-' or !takes(o, d.op, d.size)) continue;
        if (std.mem.findScalar(u8, o.text, 'L') != null) d.list = d.next();
        for (o.text) |c| d.operand(c);
        const goes = o.flow == .branch or o.flow == .jump or o.flow == .call;
        return .{ .len = @intCast(d.pc -% pc), .text = d.t.w.buffered(), .flow = o.flow, .target = if (goes) d.target else null };
    }
    d.t.str("dc.w ");
    d.t.hex(d.op, 4);
    return .{ .len = 2, .text = d.t.w.buffered(), .flow = .jump };
}

var code: []const u16 = undefined;

fn codeAt(a: u32) u16 {
    const i = (a -% 0x1000) / 2;
    return if (i < code.len) code[i] else 0;
}

test decode {
    // texts agree with objdump, lengths and targets too
    const expect = [_]struct { []const u16, []const u8, Flow, ?u32 }{
        .{ &.{ 0x46fc, 0x2700 }, "move.w #$2700,sr", .next, null },
        .{ &.{ 0x41f8, 0x1234 }, "lea ($1234).w,a0", .next, null },
        .{ &.{ 0x11fc, 0x0012, 0x8000 }, "move.b #$12,($FFFF8000).w", .next, null },
        .{ &.{ 0x23fc, 0x4000, 0x0010, 0x00c0, 0x0004 }, "move.l #$40000010,($C00004).l", .next, null },
        .{ &.{ 0x3d6f, 0xfff8, 0x0004 }, "move.w -8(sp),4(a6)", .next, null },
        .{ &.{ 0x1030, 0x10fe }, "move.b -2(a0,d1.w),d0", .next, null },
        .{ &.{ 0x43fb, 0x9810 }, "lea $001012(pc,a1.l),a1", .next, null },
        .{ &.{ 0x48e7, 0xe0c2 }, "movem.l d0-d2/a0-a1/a6,-(sp)", .next, null },
        .{ &.{ 0x4cdf, 0xffff }, "movem.l (sp)+,d0-d7/a0-sp", .next, null },
        .{ &.{0x70ff}, "moveq #-1,d0", .next, null },
        .{ &.{0x5048}, "addq.w #8,a0", .next, null },
        .{ &.{0xe388}, "lsl.l #1,d0", .next, null },
        .{ &.{0xe8c0}, "dc.w $E8C0", .jump, null },
        .{ &.{0xe2d1}, "lsr.w (a1)", .next, null },
        .{ &.{ 0x0108, 0x0010 }, "movep.w $10(a0),d0", .next, null },
        .{ &.{ 0x4e56, 0xfff0 }, "link a6,#-$10", .next, null },
        .{ &.{ 0x4e72, 0x2000 }, "stop #$2000", .next, null },
        .{ &.{0x60fe}, "bra.s $001000", .jump, 0x1000 },
        .{ &.{ 0x6100, 0x0100 }, "bsr.w $001102", .call, 0x1102 },
        .{ &.{0x6704}, "beq.s $001006", .branch, 0x1006 },
        .{ &.{ 0x51c8, 0xfffc }, "dbf d0,$000FFE", .branch, 0xffe },
        .{ &.{ 0x4eb9, 0x0000, 0x2000 }, "jsr ($002000).l", .call, 0x2000 },
        .{ &.{ 0x4efa, 0x000e }, "jmp $001010(pc)", .jump, 0x1010 },
        .{ &.{0x4ed0}, "jmp (a0)", .jump, null },
        .{ &.{ 0x4efb, 0x0002 }, "jmp $001004(pc,d0.w)", .jump, null },
        .{ &.{0x4e75}, "rts", .ret, null },
        .{ &.{0x4e4f}, "trap #$F", .call, null },
        .{ &.{0x4afc}, "illegal", .jump, null },
        .{ &.{0xa000}, "dc.w $A000", .jump, null },
        .{ &.{0x1008}, "dc.w $1008", .jump, null }, // no byte of an address register
    };
    for (expect) |e| {
        code = e[0];
        var buf: [96]u8 = undefined;
        const ins = decode(codeAt, 0x1000, &buf);
        try std.testing.expectEqualStrings(e[1], ins.text);
        try std.testing.expectEqual(e[0].len * 2, ins.len);
        try std.testing.expectEqual(e[2], ins.flow);
        try std.testing.expectEqual(e[3], ins.target);
    }
    try std.testing.expect(symbols.load("00002000 T update\n"));
    defer symbols.clear();
    var buf: [96]u8 = undefined;
    code = &.{ 0x4eb9, 0x0000, 0x2000 };
    try std.testing.expectEqualStrings("jsr (update).l", decode(codeAt, 0x1000, &buf).text);
}
