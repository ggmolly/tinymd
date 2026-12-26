// remembers which instruction last wrote each byte of memory
const std = @import("std");
const debug = @import("../debug.zig");

pub const By = enum(u8) { none, m68k, z80, dma, fill, copy };
pub const Origin = packed struct(u64) {
    pc: u24 = 0, // the instruction that wrote, or that started the dma
    src: u24 = 0, // where a dma took the byte: a 68000 address, or a vram address for a copy
    by: By = .none,
    value: u8 = 0, // when memory holds another one, something else changed it since
};

pub var on = false;
var ram: [0x10000]Origin = @splat(.{});
var z80: [0x2000]Origin = @splat(.{});
var vram: [0x10000]Origin = @splat(.{});
var cram: [0x80]Origin = @splat(.{});
var vsram: [0x50]Origin = @splat(.{});
// video memory is written after the instruction, so its writer waits here next to the vdp fifo
var fifo: [4]Origin = @splat(.{});
var command: Origin = .{}; // last write to the control port

pub fn wants() debug.Want {
    return .{ .exec = on, .z80 = on, .mem = on };
}

pub fn clear() void {
    inline for (.{ &ram, &z80, &vram, &cram, &vsram, &fifo }) |m| @memset(m, .{});
}

pub fn at(space: debug.Space, addr: u32) Origin {
    const m = place(space, addr) orelse return .{};
    return m[addr % m.len];
}

fn place(space: debug.Space, addr: u32) ?[]Origin {
    return switch (space) {
        .m68k => if (addr >= 0xe00000) &ram else if (addr >> 16 == 0xa0 and addr & 0x7fff < 0x4000) &z80 else null,
        .z80 => if (addr < 0x4000) &z80 else null,
        .vram => &vram,
        .cram => &cram,
        .vsram => if (addr < vsram.len) &vsram else null,
        .vdp_reg => null,
    };
}

pub fn access(a: debug.Access) void {
    if (!on) return;
    const vdp = &debug.md.vdp;
    const next = &fifo[vdp.fifo_r +% @as(u2, @truncate(vdp.fifo_n))];
    if (a.space != .m68k and a.space != .z80) return video(a);
    const cpu: Origin = if (a.by == .z80) .{ .by = .z80, .pc = debug.pc.z80 } else .{ .by = .m68k, .pc = @truncate(debug.pc.m68k) };
    if (!a.write) {
        // the 68000 is halted on the instruction that started the dma
        if (a.by == .dma) next.* = .{ .by = .dma, .pc = cpu.pc, .src = @truncate(a.addr) };
        return;
    }
    const ports = if (a.space == .m68k) a.addr >> 21 == 0xc00000 >> 21 else a.addr & 0xffe0 == 0x7f00;
    if (ports) switch (a.addr & 0x1f) {
        0...3 => next.* = cpu,
        4...7 => if (!vdp.dma) {
            command = cpu;
        },
        else => {},
    } else if (place(a.space, a.addr)) |m| {
        // the z80 bus is 8 bits wide, it takes the high byte of a word
        const z80_word = m.ptr == &z80 and a.size == 2;
        if (z80_word) put(m, a.addr, a.value >> 8, 1, cpu) else put(m, a.addr, a.value, a.size, cpu);
    }
}

fn video(a: debug.Access) void {
    const m = place(a.space, a.addr) orelse return;
    const vdp = &debug.md.vdp;
    var o = fifo[vdp.fifo_r];
    if (a.by == .vdp) {
        if (vdp.regs[23] & 0xc0 == 0xc0) {
            o = command;
            o.by = .copy;
            o.src = (@as(u16, vdp.regs[22]) << 8 | vdp.regs[21]) ^ 1;
        } else o.by = .fill;
    }
    // a word goes to vram one byte at a time, low byte first
    if (o.by == .dma and a.space == .vram and !vdp.fifo[vdp.fifo_r].partial) o.src +%= 1;
    put(m, a.addr, a.value, a.size, o);
}

fn put(m: []Origin, addr: u32, value: u32, size: u8, from: Origin) void {
    var o = from;
    for (0..size) |i| {
        o.value = @truncate(value >> @intCast(8 * (size - 1 - i)));
        m[(addr + i) % m.len] = o;
        if (o.by == .dma) o.src +%= 1;
    }
}

const Md = @import("../md.zig").Md;
const expectEqual = std.testing.expectEqual;

// runs a small program from $200 with everything recorded
fn play(md: *Md, rom: []u8, code: []const u16, frames: u32) !void {
    @memset(rom, 0);
    std.mem.writeInt(u32, rom[0..4], 0xfffe00, .big);
    std.mem.writeInt(u32, rom[4..8], 0x200, .big);
    for (code, 0..) |w, i| std.mem.writeInt(u16, rom[0x200 + i * 2 ..][0..2], w, .big);
    md.init(rom, .{});
    debug.md = md;
    on = true;
    clear();
    debug.update();
    defer {
        on = false;
        debug.update();
    }
    for (0..frames) |_| md.runFrame();
}

var test_md: Md = undefined;
var test_rom: [0x1000]u8 = undefined;

test "origin of cpu writes to ram and video memory" {
    const md = &test_md;
    try play(md, &test_rom, &.{
        0x33fc, 0x1234, 0x00ff, 0x0010, // 200 move.w #$1234,$ff0010
        0x13fc, 0x0056, 0x00ff, 0x0011, // 208 move.b #$56,$ff0011
        0x41f9, 0x00c0, 0x0004, // 210 lea $c00004,a0
        0x30bc, 0x8f02, // 216 move.w #$8f02,(a0)
        0x20bc, 0x4100, 0x0000, // 21a move.l #$41000000,(a0) vram $100
        0x317c, 0xabcd, 0xfffc, // 220 move.w #$abcd,-4(a0)
        0x317c, 0x4321, 0xfffc, // 226 move.w #$4321,-4(a0)
        0x20bc, 0xc002, 0x0000, // 22c move.l #$c0020000,(a0) cram 2
        0x317c, 0x0e0e, 0xfffc, // 232 move.w #$0e0e,-4(a0)
        0x20bc, 0x4004, 0x0010, // 238 move.l #$40040010,(a0) vsram 4
        0x317c, 0x0123, 0xfffc, // 23e move.w #$0123,-4(a0)
        0x60fe, // 244 bra.s *
    }, 1);
    try expectEqual(Origin{ .by = .m68k, .pc = 0x200, .value = 0x12 }, at(.m68k, 0xff0010));
    try expectEqual(Origin{ .by = .m68k, .pc = 0x208, .value = 0x56 }, at(.m68k, 0xe00011));
    try expectEqual(.none, at(.m68k, 0xff0012).by);
    try expectEqual(Origin{ .by = .m68k, .pc = 0x220, .value = 0xab }, at(.vram, 0x100));
    try expectEqual(Origin{ .by = .m68k, .pc = 0x220, .value = 0xcd }, at(.vram, 0x101));
    try expectEqual(Origin{ .by = .m68k, .pc = 0x226, .value = 0x21 }, at(.vram, 0x103));
    try expectEqual(Origin{ .by = .m68k, .pc = 0x232, .value = 0x0e }, at(.cram, 3));
    try expectEqual(Origin{ .by = .m68k, .pc = 0x23e, .value = 0x23 }, at(.vsram, 5));
    try expectEqual(0x4321, @as(u16, md.vdp.vram[0x102]) << 8 | md.vdp.vram[0x103]);
}

test "origin of dma, fill and copy" {
    const md = &test_md;
    try play(md, &test_rom, &.{
        0x41f9, 0x00c0, 0x0004, // 200 lea $c00004,a0
        0x20bc, 0x8114, 0x8f02, // 206 dma on, step 2
        0x20bc, 0x9304, 0x9400, // 20c 4 words
        0x20bc, 0x9500, 0x9601, // 212 from $200
        0x30bc, 0x9700, // 218
        0x20bc, 0x6000, 0x0080, // 21c move.l #$60000080,(a0) to vram $2000
        0x20bc, 0x8f01, 0x9308, // 222 step 1, 8 bytes
        0x30bc, 0x9780, // 228 fill
        0x20bc, 0x7000, 0x0080, // 22c to vram $3000
        0x317c, 0x7700, 0xfffc, // 232 move.w #$7700,-4(a0)
        0x3010, 0x0800, 0x0001, 0x66f8, // 238 wait for the end of the fill
        0x20bc, 0x9304, 0x9500, // 240 4 bytes
        0x20bc, 0x9620, 0x97c0, // 246 copy from vram $2000
        0x20bc, 0x4000, 0x00c1, // 24c to vram $4000
        0x60fe, // 252
    }, 2);
    // the source is the program itself, $200 holds 41 f9 00 c0
    try expectEqual(Origin{ .by = .dma, .pc = 0x21c, .src = 0x200, .value = 0x41 }, at(.vram, 0x2000));
    try expectEqual(Origin{ .by = .dma, .pc = 0x21c, .src = 0x203, .value = 0xc0 }, at(.vram, 0x2003));
    try expectEqual(Origin{ .by = .fill, .pc = 0x232, .value = 0x77 }, at(.vram, 0x3005));
    try expectEqual(Origin{ .by = .copy, .pc = 0x24c, .src = 0x2001, .value = 0xf9 }, at(.vram, 0x4001));
    try expectEqual(md.vdp.vram[0x4002], at(.vram, 0x4002).value);
}

test "origin of z80 writes" {
    const md = &test_md;
    // the z80 program: ld a,$5a  ld ($1234),a  then ld ($8010),a into 68000 ram  jr *
    try play(md, &test_rom, &.{
        0x33fc, 0x0100, 0x00a1, 0x1100, // 200 busreq
        0x33fc, 0x0100, 0x00a1, 0x1200, // 208 end of reset
        0x41f9, 0x0000, 0x0240, // 210 lea $240,a0
        0x43f9, 0x00a0, 0x0000, // 216 lea $a00000,a1
        0x701f, // 21c moveq #31,d0
        0x12d8, 0x51c8, 0xfffc, // 21e move.b (a0)+,(a1)+  dbra d0
        0x33fc, 0x0000, 0x00a1, 0x1200, // 224 reset
        0x33fc, 0x0000, 0x00a1, 0x1100, // 22c release the bus
        0x33fc, 0x0100, 0x00a1, 0x1200, // 234 run
        0x60fe, 0x0000, // 23c
        0x0609, 0x3e01, 0x3200, 0x6010, 0xfb3e, 0x5a32, 0x3412, 0x3210, 0x8018, 0xfe00, // 9 bits of 1 to the bank register
    }, 2);
    try expectEqual(0x5a, md.sub.ram[0x1234]);
    try expectEqual(Origin{ .by = .m68k, .pc = 0x21e, .value = 0x3e }, at(.z80, 2));
    try expectEqual(Origin{ .by = .z80, .pc = 0x0b, .value = 0x5a }, at(.z80, 0x1234));
    try expectEqual(Origin{ .by = .z80, .pc = 0x0b, .value = 0x5a }, at(.m68k, 0xa01234));
    try expectEqual(Origin{ .by = .z80, .pc = 0x0e, .value = 0x5a }, at(.m68k, 0xff8010));
}
