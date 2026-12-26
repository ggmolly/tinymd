// the controller ports: what is plugged in and the i/o registers at a10000-a1001f
const std = @import("std");

// bit order matches the pad's wiring so reads are plain shifts
pub const Buttons = packed struct(u12) {
    up: bool = false,
    down: bool = false,
    left: bool = false,
    right: bool = false,
    b: bool = false,
    c: bool = false,
    a: bool = false,
    start: bool = false,
    z: bool = false,
    y: bool = false,
    x: bool = false,
    mode: bool = false,
};

// four_way takes both ports, the player should plug it in the two of them
pub const Device = enum(u8) { none, pad3, pad6, team_player, four_way, mouse, menacer, justifier, activator, xe1ap, keyboard, piano, xband };

pub const Key = extern struct { code: u8 = 0, down: bool = false }; // usb hid usage code
pub const Note = extern struct { note: u8 = 0, velocity: u8 = 0 }; // midi, velocity 0 releases

// what the players do, written by the host before each frame
pub const Input = extern struct {
    // port 1 takes pads 0 to 3 and port 2 the next ones, a lone pad takes the first of them
    pads: [8]u16 = @splat(0), // Buttons
    // motion since the last frame, up is negative, buttons: 1 left, 2 right, 4 middle, 8 start
    mouse: extern struct { dx: i16 = 0, dy: i16 = 0, buttons: u8 = 0 } = .{},
    // where the gun aims in picture pixels, off screen when negative, buttons: 1 trigger, 2 start, 4 a or c, 8 b
    gun: [2]extern struct { x: i16 = -1, y: i16 = -1, buttons: u8 = 0 } = @splat(.{}),
    // analog pad: 0 to 255 with 128 at rest, its buttons come from pads
    stick: [2]extern struct { x: u8 = 128, y: u8 = 128, throttle: u8 = 128 } = @splat(.{}),
    // activator: one bit per sensor, 0 to 7 the low beams clockwise from the front, 8 to 15 the high ones
    ring: [2]u16 = @splat(0),
    keys: [16]Key = @splat(.{}),
    nkeys: u8 = 0,
    notes: [16]Note = @splat(.{}),
    nnotes: u8 = 0,
};

const Pad = struct {
    th: u8 = 0,
    count: u8 = 0,
    th_time: u64 = 0,
    th_ready: u64 = 0,

    fn sync(p: *Pad, now: u64) void {
        // six button pads forget their th pulse count after ~1.5 ms
        if (now -% p.th_time > 80_000) p.count = 0;
    }

    fn write(p: *Pad, data: u8, ctrl: u8, six: bool, now: u64) void {
        p.sync(now);
        const th = if (ctrl & 0x40 != 0) data & 0x40 else 0x40;
        if (ctrl & 0x40 != 0) {
            p.th_ready = 0;
            if (six and th != 0 and p.th == 0 and p.count < 8) {
                p.count += 2;
                p.th_time = now;
            }
        } else if (p.th == 0) p.th_ready = now + 172;
        p.th = th;
    }

    fn read(p: *Pad, buttons: u16, now: u64) u8 {
        p.sync(now);
        const b: u12 = @truncate(buttons);
        var step = p.count | p.th >> 6;
        if (now < p.th_ready) step &= ~@as(u8, 1);
        const low: u12 = switch (step) {
            4 => (b >> 2 & 0x30) | 0x0f,
            6 => b >> 2 & 0x30,
            7 => (b & 0x30) | (b >> 8 & 0x0f),
            else => if (step & 1 != 0) b & 0x3f else (b & 0x03) | (b >> 2 & 0x30) | 0x0c,
        };
        return (p.th | 0x3f) & ~@as(u8, @truncate(low));
    }
};

pub const Ports = struct {
    version: u8 = 0,
    regs: [16]u8 = @splat(0),
    pad: [2]Pad = .{ .{}, .{} },
    beam: u64 = 0, // when a light gun sees the beam next, 0 is never
    jcart: bool = false, // the cartridge has two more ports, read at 380000

    pub fn init(p: *Ports, rom: []const u8, version: u8) void {
        _ = rom;
        p.version = version;
        for (&p.pad) |*q| q.th = 0x40;
        for ([_]u4{ 7, 0xa, 0xd }) |r| p.regs[r] = 0xff;
    }

    pub fn read(p: *Ports, dev: *const [2]Device, in: *const Input, a: u32, now: u64) u8 {
        _ = dev;
        const r = a >> 1 & 0xf;
        return switch (r) {
            0 => p.version,
            1, 2, 3 => {
                const mask = 0x80 | p.regs[r + 3];
                const pins = if (r == 3) 0x7f else p.pad[r - 1].read(in.pads[(r - 1) * 4], now);
                return (p.regs[r] & mask) | (pins & ~mask);
            },
            else => p.regs[r],
        };
    }

    pub fn write(p: *Ports, dev: *const [2]Device, a: u32, v: u8, now: u64) void {
        const r = a >> 1 & 0xf;
        switch (r) {
            1...6 => {
                p.regs[r] = v;
                const i = (r - 1) % 3;
                if (i < 2) p.pad[i].write(p.regs[i + 1], p.regs[i + 4], dev[i] == .pad6, now);
            },
            7, 0xa, 0xd => p.regs[r] = v,
            // s-ctrl: bps1 bps0 sin sout rint are r/w, rerr rrdy tful are status (sega manual, blastem)
            9, 0xc, 0xf => p.regs[r] = v & 0xf8,
            else => {},
        }
    }

    // the cartridge's own ports: pads 2 and 3
    pub fn readCart(p: *const Ports, in: *const Input) u16 {
        _ = .{ p, in };
        return 0xffff;
    }

    pub fn writeCart(p: *Ports, v: u8) void {
        _ = .{ p, v };
    }

    // called once when the clock reaches beam, `md` is the console
    pub fn seeBeam(p: *Ports, md: anytype) void {
        p.beam = 0;
        md.vdp.light();
    }
};
