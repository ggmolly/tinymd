// z80 disassembler, zilog syntax with the usual names of the undocumented opcodes
const std = @import("std");
const m = @import("dis68k.zig");
const Ins = m.Ins;
const Flow = m.Flow;

const Op = struct { mask: u8, value: u8, flow: Flow, text: []const u8 };

fn op(comptime pattern: []const u8, flow: Flow, text: []const u8) Op {
    const mask, const value = m.bits(pattern);
    return .{ .mask = mask, .value = value, .flow = flow, .text = text };
}

// capitals in the text: R r register in bits 5-3 and 2-0, P pair in bits 5-4, H hl ix or iy, B number in bits 5-3,
// N W immediate byte and word, others in operand(); the first match wins
const main = [_]Op{
    op("00 000 000", .next, "nop"),
    op("00 001 000", .next, "ex af,af'"),
    op("00 010 000", .branch, "djnz J"),
    op("00 011 000", .jump, "jr J"),
    op("00 100 000", .branch, "jr nz,J"),
    op("00 101 000", .branch, "jr z,J"),
    op("00 110 000", .branch, "jr nc,J"),
    op("00 111 000", .branch, "jr c,J"),
    op("00 pp0 001", .next, "ld P,W"),
    op("00 pp1 001", .next, "add H,P"),
    op("00 000 010", .next, "ld (bc),a"),
    op("00 001 010", .next, "ld a,(bc)"),
    op("00 010 010", .next, "ld (de),a"),
    op("00 011 010", .next, "ld a,(de)"),
    op("00 100 010", .next, "ld (W),H"),
    op("00 101 010", .next, "ld H,(W)"),
    op("00 110 010", .next, "ld (W),a"),
    op("00 111 010", .next, "ld a,(W)"),
    op("00 pp0 011", .next, "inc P"),
    op("00 pp1 011", .next, "dec P"),
    op("00 rrr 100", .next, "inc R"),
    op("00 rrr 101", .next, "dec R"),
    op("00 rrr 110", .next, "ld R,N"),
    op("00 000 111", .next, "rlca"),
    op("00 001 111", .next, "rrca"),
    op("00 010 111", .next, "rla"),
    op("00 011 111", .next, "rra"),
    op("00 100 111", .next, "daa"),
    op("00 101 111", .next, "cpl"),
    op("00 110 111", .next, "scf"),
    op("00 111 111", .next, "ccf"),
    op("01 110 110", .next, "halt"),
    op("01 rrr rrr", .next, "ld R,Z"),
    op("10 aaa rrr", .next, "AZ"),
    op("11 aaa 110", .next, "AN"),
    op("11 001 001", .ret, "ret"),
    op("11 011 001", .next, "exx"),
    op("11 101 001", .jump, "jp (H)"),
    op("11 111 001", .next, "ld sp,H"),
    op("11 000 011", .jump, "jp T"),
    op("11 010 011", .next, "out (N),a"),
    op("11 011 011", .next, "in a,(N)"),
    op("11 100 011", .next, "ex (sp),H"),
    op("11 101 011", .next, "ex de,hl"),
    op("11 110 011", .next, "di"),
    op("11 111 011", .next, "ei"),
    op("11 001 101", .call, "call T"),
    op("11 ccc 000", .ret, "ret C"),
    op("11 ccc 010", .branch, "jp C,T"),
    op("11 ccc 100", .call, "call C,T"),
    op("11 pp0 001", .next, "pop Q"),
    op("11 pp0 101", .next, "push Q"),
    op("11 vvv 111", .call, "rst V"),
};
const cb = [_]Op{
    op("00 sss rrr", .next, "SX"),
    op("01 bbb rrr", .next, "bit B,X"),
    op("10 bbb rrr", .next, "res B,X"),
    op("11 bbb rrr", .next, "set B,X"),
};
const ed = [_]Op{
    op("01 110 000", .next, "in f,(c)"),
    op("01 110 001", .next, "out (c),0"),
    op("01 rrr 000", .next, "in R,(c)"),
    op("01 rrr 001", .next, "out (c),R"),
    op("01 pp0 010", .next, "sbc hl,P"),
    op("01 pp1 010", .next, "adc hl,P"),
    op("01 pp0 011", .next, "ld (W),P"),
    op("01 pp1 011", .next, "ld P,(W)"),
    op("01 xxx 100", .next, "neg"),
    op("01 001 101", .ret, "reti"),
    op("01 xxx 101", .ret, "retn"),
    op("01 x0x 110", .next, "im 0"),
    op("01 x10 110", .next, "im 1"),
    op("01 x11 110", .next, "im 2"),
    op("01 000 111", .next, "ld i,a"),
    op("01 001 111", .next, "ld r,a"),
    op("01 010 111", .next, "ld a,i"),
    op("01 011 111", .next, "ld a,r"),
    op("01 100 111", .next, "rrd"),
    op("01 101 111", .next, "rld"),
    op("10 100 000", .next, "ldi"),
    op("10 100 001", .next, "cpi"),
    op("10 100 010", .next, "ini"),
    op("10 100 011", .next, "outi"),
    op("10 101 000", .next, "ldd"),
    op("10 101 001", .next, "cpd"),
    op("10 101 010", .next, "ind"),
    op("10 101 011", .next, "outd"),
    op("10 110 000", .next, "ldir"),
    op("10 110 001", .next, "cpir"),
    op("10 110 010", .next, "inir"),
    op("10 110 011", .next, "otir"),
    op("10 111 000", .next, "lddr"),
    op("10 111 001", .next, "cpdr"),
    op("10 111 010", .next, "indr"),
    op("10 111 011", .next, "otdr"),
};

const conds = [_][]const u8{ "nz", "z", "nc", "c", "po", "pe", "p", "m" };
const alu = [_][]const u8{ "add a,", "adc a,", "sub ", "sbc a,", "and ", "xor ", "or ", "cp " };
const shifts = [_][]const u8{ "rlc ", "rrc ", "rl ", "rr ", "sla ", "sra ", "sll ", "srl " };

const Decoder = struct {
    read: *const fn (u16) u8,
    pc: u16, // of the next byte
    op: u8 = undefined,
    t: m.Text,
    hl: []const u8 = "hl",
    near: ?i8 = null, // the distance of ix or iy in a ddcb opcode, it comes before the opcode
    target: ?u32 = null,

    fn next(d: *Decoder) u8 {
        defer d.pc +%= 1;
        return d.read(d.pc);
    }

    fn word(d: *Decoder) u16 {
        const lo = d.next();
        return @as(u16, d.next()) << 8 | lo;
    }

    fn addr(d: *Decoder, a: u16) void {
        d.t.addr(a, 4, 0xa00000 + @as(u32, a));
    }

    fn jump(d: *Decoder, to: u16) void {
        d.target = to;
        d.addr(to);
    }

    // `mem` when the other operand is (ix+n): h and l are then the real ones
    fn reg(d: *Decoder, r: u3, mem: bool) void {
        if (r == 6) {
            d.t.char('(');
            d.t.str(d.hl);
            if (d.hl[0] == 'i') {
                const n = d.near orelse @as(i8, @bitCast(d.next()));
                d.t.char(if (n < 0) '-' else '+');
                d.t.num(@abs(n));
            }
            return d.t.char(')');
        }
        if (d.hl[0] == 'i' and r & 6 == 4 and !mem) d.t.str(d.hl);
        d.t.char("bcdehl-a"[r]);
    }

    fn operand(d: *Decoder, c: u8) void {
        const y: u3 = @truncate(d.op >> 3);
        const z: u3 = @truncate(d.op);
        switch (c) {
            'R' => d.reg(y, d.op >> 6 == 1 and z == 6),
            'Z' => d.reg(z, d.op >> 6 == 1 and y == 6),
            'H' => d.t.str(d.hl),
            'P', 'Q' => d.t.str(switch (y >> 1) {
                0 => "bc",
                1 => "de",
                2 => d.hl,
                else => if (c == 'P') "sp" else "af",
            }),
            'N' => d.t.num(d.next()),
            'W' => d.addr(d.word()),
            'T' => d.jump(d.word()),
            'J' => {
                const n: i8 = @bitCast(d.next());
                d.jump(d.pc +% @as(u16, @bitCast(@as(i16, n))));
            },
            'V' => d.jump(d.op & 0x38),
            'B' => d.t.char('0' + @as(u8, y)),
            'C' => d.t.str(conds[y]),
            'A' => d.t.str(alu[y]),
            'S' => d.t.str(shifts[y]),
            // a ddcb opcode always works on memory, and copies the result to its register
            'X' => if (d.near == null) d.reg(z, false) else {
                d.reg(6, false);
                if (z == 6 or d.op >> 6 == 1) return;
                d.t.char(',');
                d.reg(z, true);
            },
            else => d.t.char(c),
        }
    }
};

// `read` returns the byte at an address and has no side effect
pub fn decode(read: *const fn (u16) u8, pc: u16, buf: *[96]u8) Ins {
    var d: Decoder = .{ .read = read, .pc = pc, .t = .{ .w = .fixed(buf) } };
    d.op = d.next();
    const first = d.op;
    if (first | 0x20 == 0xfd) {
        d.hl = if (first == 0xdd) "ix" else "iy";
        d.op = d.next();
        // only the last prefix counts
        if (d.op | 0x20 == 0xfd or d.op == 0xed) return bad(&d, &.{first});
    }
    var table: []const Op = &main;
    if (d.op == 0xcb) {
        if (d.hl[0] == 'i') d.near = @bitCast(d.next());
        table = &cb;
        d.op = d.next();
    } else if (d.op == 0xed) {
        table = &ed;
        d.op = d.next();
    }
    for (table) |*o| if (d.op & o.mask == o.value) {
        for (o.text) |c| d.operand(c);
        return .{ .len = @intCast(d.pc -% pc), .text = d.t.w.buffered(), .flow = o.flow, .target = d.target };
    };
    return bad(&d, &.{ first, d.op });
}

// bytes that do nothing
fn bad(d: *Decoder, bytes: []const u8) Ins {
    d.t.str("db ");
    for (bytes, 0..) |b, i| {
        if (i != 0) d.t.char(',');
        d.t.hex(b, 2);
    }
    return .{ .len = @intCast(bytes.len), .text = d.t.w.buffered() };
}

var code: []const u8 = undefined;

fn codeAt(a: u16) u8 {
    const i = a -% 0x100;
    return if (i < code.len) code[i] else 0;
}

test decode {
    const expect = [_]struct { []const u8, []const u8, Flow, ?u32 }{
        .{ &.{ 0x3e, 0x12 }, "ld a,$12", .next, null },
        .{ &.{ 0x32, 0x00, 0x40 }, "ld ($4000),a", .next, null },
        .{ &.{ 0xdd, 0x36, 0xfe, 0x05 }, "ld (ix-2),5", .next, null },
        .{ &.{ 0xfd, 0x66, 0x03 }, "ld h,(iy+3)", .next, null },
        .{ &.{ 0xdd, 0x65 }, "ld ixh,ixl", .next, null },
        .{ &.{ 0xdd, 0xe9 }, "jp (ix)", .jump, null },
        .{ &.{ 0xdd, 0xeb }, "ex de,hl", .next, null },
        .{ &.{ 0xcb, 0x37 }, "sll a", .next, null },
        .{ &.{ 0xdd, 0xcb, 0x05, 0x46 }, "bit 0,(ix+5)", .next, null },
        .{ &.{ 0xfd, 0xcb, 0x80, 0xc4 }, "set 0,(iy-$80),h", .next, null },
        .{ &.{ 0xed, 0x70 }, "in f,(c)", .next, null },
        .{ &.{ 0xed, 0xb0 }, "ldir", .next, null },
        .{ &.{ 0xed, 0x4d }, "reti", .ret, null },
        .{ &.{ 0xed, 0x00 }, "db $ED,$00", .next, null },
        .{ &.{ 0xdd, 0x00 }, "nop", .next, null },
        .{ &.{ 0x18, 0xfe }, "jr $0100", .jump, 0x100 },
        .{ &.{ 0x38, 0x04 }, "jr c,$0106", .branch, 0x106 },
        .{ &.{ 0x10, 0xfe }, "djnz $0100", .branch, 0x100 },
        .{ &.{ 0xca, 0x34, 0x12 }, "jp z,$1234", .branch, 0x1234 },
        .{ &.{ 0xcd, 0x34, 0x12 }, "call $1234", .call, 0x1234 },
        .{ &.{0xff}, "rst $0038", .call, 0x38 },
        .{ &.{0xc9}, "ret", .ret, null },
    };
    for (expect) |e| {
        code = e[0];
        var buf: [96]u8 = undefined;
        const ins = decode(codeAt, 0x100, &buf);
        try std.testing.expectEqualStrings(e[1], ins.text);
        try std.testing.expectEqual(e[0].len, ins.len);
        try std.testing.expectEqual(e[2], ins.flow);
        try std.testing.expectEqual(e[3], ins.target);
    }
}
