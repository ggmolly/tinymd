// SPDX-License-Identifier: AGPL-3.0-only AND GPL-3.0-or-later
// the controller ports: what is plugged in and the i/o registers at a10000-a1001f
// answer times adapted from BlastEm (c) 2013 Michael Pavone, the piano from miraclepiano.sv of MiSTer (c) GreyRogue
const std = @import("std");

// the web player offers nothing else, leaving the other devices out keeps it small
const pads_only = @import("builtin").cpu.arch.isWasm();

// pins, d0 to d3 are the four below
const th = 0x40;
const tr = 0x20;
const tl = 0x10;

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

pub const letters = "UDLRBCASZYXM"; // names of the buttons in a macro, in the bit order of Buttons

// the buttons a macro holds in one of its frames, null after the last one
pub fn macroAt(text: []const u8, frame: u32) ?u12 {
    var left = frame;
    var steps = std.mem.tokenizeScalar(u8, text, ' ');
    while (steps.next()) |s| {
        const digits = std.mem.indexOfNone(u8, s, "0123456789") orelse s.len;
        const frames = std.fmt.parseInt(u32, s[0..digits], 10) catch continue;
        if (left >= frames) {
            left -= frames;
            continue;
        }
        var held: u12 = 0;
        for (s[digits..]) |l| if (std.mem.indexOfScalar(u8, letters, std.ascii.toUpper(l))) |i| {
            held |= @as(u12, 1) << @intCast(i);
        };
        return held;
    }
    return null;
}

// four_way takes both ports, the player should plug it in the two of them
pub const Device = enum(u8) { none, pad3, pad6, team_player, four_way, mouse, menacer, justifier, activator, xe1ap, keyboard, piano, xband };

pub const Key = extern struct { code: u8 = 0, down: bool = false }; // usb hid usage code
pub const Note = extern struct { note: u8 = 0, velocity: u8 = 0 }; // midi, velocity 0 releases

// what the players do, written by the host before each frame
pub const Input = extern struct {
    // port 1 takes pads 0 to 3 and port 2 the next ones, a lone pad takes the first of them
    pads: [8]u16 = @splat(0), // Buttons, with `three` when a tap or a j-cart holds a 3 button pad there
    // motion since the last frame, up is negative, buttons: 1 left, 2 right, 4 middle, 8 start
    mouse: extern struct { dx: i16 = 0, dy: i16 = 0, buttons: u8 = 0 } = .{},
    // where the gun aims in picture pixels, off screen when negative, buttons: 1 trigger, 2 start, 4 a or c, 8 b
    gun: [2]extern struct { x: i16 = -1, y: i16 = -1, buttons: u8 = 0 } = @splat(.{}),
    // analog pad: 0 to 255 with 128 at rest, y is 0 at the top and throttle 255
    // its buttons come from pads, x is D, y is E1, z is E2 and mode is Select
    stick: [2]extern struct { x: u8 = 128, y: u8 = 128, throttle: u8 = 128 } = @splat(.{}),
    // activator: one bit per sensor, 0 to 7 the low beams clockwise from the front, 8 to 15 the high ones
    ring: [2]u16 = @splat(0),
    keys: [16]Key = @splat(.{}),
    nkeys: u8 = 0,
    notes: [16]Note = @splat(.{}),
    nnotes: u8 = 0,
};

pub const three: u16 = 0x1000;

const Pad = struct {
    th: u8 = 0,
    count: u8 = 0,
    th_time: u64 = 0,
    th_ready: u64 = 0,

    // six button pads forget their th pulse count after ~1.5 ms
    fn pulses(p: *const Pad, now: u64) u8 {
        return if (now -% p.th_time > 80_000) 0 else p.count;
    }

    fn write(p: *Pad, data: u8, ctrl: u8, six: bool, now: u64) void {
        p.count = p.pulses(now);
        const level = if (ctrl & th != 0) data & th else th;
        if (ctrl & th != 0) {
            p.th_ready = 0;
            if (six and level != 0 and p.th == 0 and p.count < 8) {
                p.count += 2;
                p.th_time = now;
            }
        } else if (p.th == 0) p.th_ready = now + 172;
        p.th = level;
    }

    fn read(p: *const Pad, buttons: u16, now: u64) u8 {
        const b: u12 = @truncate(buttons);
        var step = p.pulses(now) | p.th >> 6;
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

// scancodes of the saturn keyboard from usb usage 4: at set 2, the extended keys have codes of their own
const scancodes = [_]u8{
    0x1c, 0x32, 0x21, 0x23, 0x24, 0x2b, 0x34, 0x33, 0x43, 0x3b, 0x42, 0x4b, 0x3a, // a to m
    0x31, 0x44, 0x4d, 0x15, 0x2d, 0x1b, 0x2c, 0x3c, 0x2a, 0x1d, 0x22, 0x35, 0x1a, // n to z
    0x16, 0x1e, 0x26, 0x25, 0x2e, 0x36, 0x3d, 0x3e, 0x46, 0x45, // 1 to 0
    0x5a, 0x76, 0x66, 0x0d, 0x29, 0x4e, 0x55, 0x54, 0x5b, 0x5d, 0x5d, 0x4c, 0x52, 0x0e, 0x41, 0x49, 0x4a, 0x58, // enter to caps lock
    0x05, 0x06, 0x04, 0x0c, 0x03, 0x0b, 0x83, 0x0a, 0x01, 0x09, 0x78, 0x07, // f1 to f12
    0x84, 0x7e, 0x82, 0x81, 0x87, 0x8b, 0x85, 0x88, 0x8c, 0x8d, 0x86, 0x8a, 0x89, // print screen to the arrows
    0x77, 0x80, 0x7c, 0x7b, 0x79, 0x19, 0x69, 0x72, 0x7a, 0x6b, 0x73, 0x74, 0x6c, 0x75, 0x7d, 0x70, 0x71, // numeric pad
    0x61, 0x2f, // the key left of z, menu
};
const modifiers = [_]u8{ 0x14, 0x12, 0x11, 0x1f, 0x18, 0x59, 0x17, 0x27 }; // from usb usage e0

// the saturn keyboard is also a pad, these keys press it: d-pad, b c a start, z y x r, l
const pad_keys = [_]u8{ 0x89, 0x8a, 0x86, 0x8d, 0x22, 0x21, 0x1a, 0x76, 0x23, 0x1b, 0x1c, 0x24, 0, 0, 0, 0x15 };

// what follows e0 on an at keyboard for the keys with a saturn code of their own
fn extended(code: u8) ?u8 {
    return switch (code) {
        0x17 => 0x11,
        0x18 => 0x14,
        0x19 => 0x5a,
        0x1f, 0x27, 0x2f => code,
        0x80 => 0x4a,
        0x81 => 0x70,
        0x84 => 0x7c,
        0x85 => 0x71,
        0x86 => 0x6b,
        0x87 => 0x6c,
        0x88 => 0x69,
        0x89 => 0x75,
        0x8a => 0x72,
        0x8b => 0x7d,
        0x8c => 0x7a,
        0x8d => 0x74,
        else => null,
    };
}

// a port and the device in it, for all that is more than a pad
const Socket = struct {
    dev: Device = .none,
    lines: u8 = 0, // pins as the console drives them, high where it listens
    step: u8 = 0, // clock edges since the device was selected
    count: u8 = 0, // bits the piano still waits for, bytes in the packet of the xband keyboard
    at: u64 = 0, // when the last edge is answered, or when the transfer started
    data: u64 = 0, // packet being sent, or the last bytes the piano got

    dx: i16 = 0,
    dy: i16 = 0,
    see: [2]u64 = @splat(0), // when each gun sees the beam, 0 is never
    lit: bool = false, // it did
    locks: u8 = 0, // caps, num and scroll lock
    held: u16 = 0, // the pad inside the saturn keyboard
    reply: u16 = 0, // the byte the piano sends

    queue: [64]u8 = @splat(0), // events the console did not read yet
    head: u6 = 0,
    len: u8 = 0,

    fn push(s: *Socket, bytes: []const u8) void {
        if (s.len + bytes.len > s.queue.len) return;
        for (bytes) |b| {
            s.queue[s.head +% @as(u6, @truncate(s.len))] = b;
            s.len += 1;
        }
    }

    fn peek(s: *const Socket, i: u8) u8 {
        return s.queue[s.head +% @as(u6, @truncate(i))];
    }

    fn drop(s: *Socket, n: u8) void {
        const k = @min(n, s.len);
        s.head +%= @truncate(k);
        s.len -= k;
    }

    fn key(s: *Socket, k: Key) void {
        const code = switch (k.code) {
            4...3 + scancodes.len => scancodes[k.code - 4],
            0xe0...0xe7 => modifiers[k.code - 0xe0],
            else => return,
        };
        if (s.dev == .xband) {
            if (extended(code)) |e| return s.push(if (k.down) &.{ 0xe0, e } else &.{ 0xe0, 0xf0, e });
            return s.push(if (k.down) &.{code} else &.{ 0xf0, code });
        }
        for (pad_keys, 0..) |c, i| if (c == code) {
            const bit = @as(u16, 1) << @intCast(i);
            s.held = if (k.down) s.held | bit else s.held & ~bit;
        };
        if (k.down) s.locks ^= switch (code) {
            0x58 => 4,
            0x77 => 2,
            0x7e => 1,
            else => 0,
        };
        s.push(&.{ if (k.down) 0xe else 7, code });
    }

    // midi as in the owner's manual: 49 keys, the 8 buttons of the panel as 58 to 5f, the pedal as c0
    fn note(s: *Socket, n: Note) void {
        const on = n.velocity != 0;
        switch (n.note) {
            0x58...0x5f => s.push(&.{ 0xf0, 0, 0, 0x42, 1, 1, (n.note & 7) | @as(u8, if (on) 8 else 0), 0xf7 }),
            0xc0 => s.push(&.{ 0xb0, 0x40, if (on) 0x7f else 0 }),
            else => s.push(&.{ 0x90, n.note, n.velocity }),
        }
    }

    fn drive(s: *Socket, lines: u8, ctrl: u8, in: *const Input, i: usize, now: u64) void {
        const moved = s.lines ^ lines;
        s.lines = lines;
        switch (s.dev) {
            .team_player, .mouse, .keyboard, .xband => s.clock(moved, ctrl, in, now),
            .menacer => if (lines & tr != 0) {
                s.lit = false;
            },
            .justifier => if (lines & tl != 0 or moved & tr != 0) {
                s.lit = false;
            },
            .activator => if (moved & th != 0) {
                s.step = 0;
            } else if (moved & 1 != 0) {
                s.step = @min(s.step + 1, 4);
            },
            .xe1ap => if (moved & ~lines & th != 0) {
                s.at = now;
                s.data = analog(in.pads[i * 4], in.stick[i].x, in.stick[i].y, in.stick[i].throttle);
            },
            .piano => s.miracle(moved, now),
            else => {},
        }
    }

    // th low selects the device, then each edge of tr asks for a nibble and tl follows once it is there
    fn clock(s: *Socket, moved: u8, ctrl: u8, in: *const Input, now: u64) void {
        const before = s.step;
        if (moved & tr != 0) s.at = @max(now, s.at) + s.delay();
        if (s.lines & th != 0) {
            s.step = 0;
        } else if (moved & th != 0) {
            s.step = @intFromBool(s.lines & tr == 0);
        } else if (moved & tr != 0) s.step +|= 1;
        if (s.step == before) return;

        if (s.step == 3) switch (s.dev) {
            .mouse => {
                const signs = @as(u32, @intFromBool(s.dy < 0)) << 1 | @intFromBool(s.dx < 0);
                const x: u8 = @truncate(@as(u16, @bitCast(s.dx)));
                const y: u8 = @truncate(@as(u16, @bitCast(s.dy)));
                s.data = signs << 20 | @as(u32, in.mouse.buttons & 0xf) << 16 | @as(u32, x) << 8 | y;
                s.dx = 0;
                s.dy = 0;
            },
            .xband => {
                // whole events only, and none while the console drives the data pins to send a command
                s.count = if (ctrl & 0xf == 0) @min(s.len, 14) else 0;
                while (s.count != 0 and s.peek(s.count - 1) >= 0xe0) s.count -= 1;
            },
            else => {},
        } else if (s.step == 0) switch (s.dev) {
            .keyboard => if (before >= 10) s.drop(2),
            .xband => if (before >= 4) s.drop(s.count),
            else => {},
        };
    }

    // from an edge of tr to the one of tl: 12 us for the mouse, 2 for the others
    fn delay(s: *const Socket) u64 {
        return if (s.dev == .mouse) 672 else 112;
    }

    // edges the device did not answer yet
    fn late(s: *const Socket, now: u64) u8 {
        return @truncate((s.at -| now + s.delay() - 1) / s.delay());
    }

    fn nibble(s: *const Socket, in: *const Input, i: usize, step: u8) u8 {
        const high = s.lines & th != 0;
        const n: u8 = switch (s.dev) {
            .team_player => if (high) 3 else teamPlayer(in.pads[i * 4 ..][0..4], step),
            .mouse => if (high) 0 else @truncate((0xbff000000 | s.data) >> @intCast(4 * (8 -| step))),
            .keyboard => switch (step) {
                1 => 3,
                2 => 4,
                3...6 => @truncate((~s.held & 0x8fff) >> @intCast(4 * (step - 3))),
                7 => s.locks,
                8 => if (s.len == 0) 6 else s.peek(0),
                9 => if (s.len == 0) 0 else s.peek(1) >> 4,
                10 => if (s.len == 0) 0 else s.peek(1),
                11 => 0,
                else => 1,
            },
            .xband => if (high) 0xc else switch (step) {
                0 => 3,
                1 => 6,
                2 => 9,
                3 => if (s.count == 0) 0 else s.count + 1,
                4, 5 => 0, // type of the packet: scancodes
                else => if (step / 2 - 3 < s.count) s.peek(step / 2 - 3) >> @intCast(4 * (~step & 1)) else 0,
            },
            else => unreachable,
        };
        return n & 0xf;
    }

    // th carries the console's bits, tr clocks both ways and d0 answers
    // a pulse of th longer than 12 us starts a byte from the console, a short one asks the piano for a byte
    fn miracle(s: *Socket, moved: u8, now: u64) void {
        const high = s.lines & th != 0;
        const long = s.at != 0 and now -| s.at >= 640;
        if (moved & th != 0 and s.count == 0) {
            if (long) {
                s.count = 8;
            } else if (s.at != 0) {
                s.step = 0;
                s.reply = if (s.len == 0) 0x1ff else s.peek(0);
                s.drop(1);
            }
            s.at = if (high) now else 0;
        }
        if (moved & s.lines & tr == 0) return;
        if (high and long) {
            s.count = 8;
            s.at = 0;
        }
        if (s.count == 0) {
            s.step = @min(s.step + 1, 9);
            return;
        }
        s.data = s.data << 1 | @intFromBool(high);
        s.count -= 1;
        if (s.count != 0) return;
        if (s.data & 0xff == 0xff) s.len = 0; // reset
        // the version, asked by the game to find the piano
        if (s.data & 0xffffffffffffff == 0xf000004201_04f7) s.push(&.{ 0xf0, 0, 0, 0x42, 1, 5, 1, 10, 0xf7 });
    }

    fn pins(s: *const Socket, in: *const Input, i: usize, now: u64) u8 {
        const lines = s.lines;
        switch (s.dev) {
            .team_player, .mouse, .keyboard, .xband => {
                // the mouse changes its data well before tl, some games depend on it (jgenesis)
                const step = s.step -| s.late(if (s.dev == .mouse) now + 500 else now);
                return (lines & (th | tr)) | ((lines >> 1 ^ s.late(now) << 4) & tl) | s.nibble(in, i, step);
            },
            .menacer => {
                if (lines & tr != 0) return lines & 0x70;
                const b = in.gun[0].buttons;
                return s.sight() | (lines & tl) | (b << 2 & 8) | (b & 4) | (b << 1 & 2) | (b >> 3 & 1);
            },
            .justifier => {
                const d = if (lines & tl == 0) ~in.gun[lines >> 5 & 1].buttons & 3 else if (lines & th == 0) 3 else @as(u8, 0);
                return s.sight() | (lines & (tr | tl)) | d;
            },
            .activator => {
                const base = (lines & (th | 1)) | (lines << 1 & 2);
                if (s.step == 0) return base | 4;
                const k: u4 = @intCast(2 * (s.step - 1));
                const low: u8 = @truncate(~in.ring[i] >> k);
                const up: u8 = @truncate(~in.ring[i] >> 8 >> k);
                return base | (low & 1) << 2 | (up & 1) << 3 | (low & 2) << 3 | (up & 2) << 4;
            },
            .xe1ap => {
                // two nibbles every 382 cpu cycles, tl tells which one and tr is low while it is there
                // (measured by the magazine Micom BASIC, october 1990, pages 79 and 80)
                const t = (now -| s.at) / 7;
                const r = t % 382;
                const sent = t / 382 * 2 + @as(u64, if (r < 168) 0 else if (r < 290) 1 else 2);
                if (sent > 12) return (lines & th) | tr | 0xf;
                const d: u8 = if (sent == 0) 0xf else @truncate(s.data >> @intCast(4 * (12 - sent)) & 0xf);
                const busy: u8 = if (r < 168 or (r >= 260 and r < 290)) tr else 0;
                return (lines & th) | busy | @as(u8, if (r >= 260) tl else 0) | d;
            },
            .piano => return (lines & 0x7e) | @as(u8, if (s.step == 9) 1 else @truncate(s.reply >> @intCast(8 - s.step) & 1)),
            else => return 0x7f,
        }
    }

    // th as a gun leaves it
    fn sight(s: *const Socket) u8 {
        return if (s.lit and s.lines & tl == 0) 0 else s.lines & th;
    }

    // the selected gun saw the beam
    fn light(s: *Socket, gun: usize) void {
        const on: bool = switch (s.dev) {
            .menacer => s.lines & tr == 0,
            else => s.lines & tl == 0 and s.lines >> 5 & 1 == gun,
        };
        if (on) s.lit = true;
    }
};

// signature, type of each pad, then the buttons of each pad
fn teamPlayer(pads: *const [4]u16, step: u8) u8 {
    if (step == 0) return 0xf;
    if (step < 3) return 0;
    if (step < 7) return @intFromBool(pads[step - 3] & three == 0);
    var i = step - 7;
    for (pads) |b| {
        const n: u8 = if (b & three == 0) 3 else 2;
        if (i < n) return @truncate(~b >> @intCast(4 * i));
        i -= n;
    }
    return 0xf;
}

// the 12 nibbles of the xe-1ap: buttons, x y and throttle by their high then low halves, and a b again
fn analog(pad: u64, x: u64, y: u64, throttle: u64) u64 {
    const ab = (pad >> 3 & 8) | (pad >> 2 & 4);
    const buttons = ((pad >> 6 & 0xe) | (pad >> 11 & 1)) << 4 | ab | (pad >> 4 & 2) | (pad >> 10 & 1);
    return (~buttons & 0xff) << 40 | x >> 4 << 36 | y >> 4 << 32 | throttle >> 4 << 24 |
        (x & 0xf) << 20 | (y & 0xf) << 16 | (throttle & 0xf) << 8 | 0xf0 | (~ab & 0xf);
}

// what the ring presses for games that only know pads (sega's guide)
fn ringPad(ring: u16) u16 {
    const p = ring | ring >> 8; // panels, whatever the beam
    const b = p >> 1 | ring >> 2 | ring >> 6;
    return (p & 1) | (p >> 4 & 1) << 1 | (p >> 6 & 1) << 2 | (p >> 2 & 1) << 3 | (b & 1) << 4 | (p >> 7 & 1) << 5 |
        ((p >> 3 ^ p >> 5) & 1) << 6 | (p >> 3 & p >> 5 & 1) << 7;
}

// codemasters cartridges with two more ports
fn hasPorts(rom: []const u8) bool {
    if (rom.len < 0x200) return false;
    // Micro Machines 2, Pete Sampras Tennis and Pete Sampras Tennis 96
    for ([_][]const u8{ "T-120096", "T-120066", "T-123456" }) |n| if (std.mem.startsWith(u8, rom[0x183..], n)) return true;
    return switch (std.mem.readInt(u16, rom[0x18e..0x190], .big)) {
        // Micro Machines Military and 96, Super Skidmarks and a Pete Sampras Tennis prototype have no number
        0x168b, 0x165e => switch (std.mem.readInt(u32, rom[0..4], .big)) {
            0x444e4c44, 0xfffffffc => true,
            else => false,
        },
        0xdf39 => std.mem.startsWith(u8, rom[0x183..], "XXXXXXXX"), // Pete Sampras Tennis 96 prototype
        else => false,
    };
}

pub const Ports = struct {
    version: u8 = 0,
    regs: [16]u8 = @splat(0),
    pad: [5]Pad = @splat(.{}), // by their place in Input.pads
    socket: [2]Socket = @splat(.{}),
    beam: u64 = 0, // when a light gun sees the beam next, 0 is never
    asked: bool = false, // a port holds the interrupt line
    jcart: bool = false, // the cartridge has two more ports, read at 380000

    pub fn init(p: *Ports, rom: []const u8, version: u8) void {
        p.version = version;
        p.jcart = hasPorts(rom);
        for (&p.pad) |*q| q.th = th;
        for (&p.socket) |*s| s.lines = 0x7f;
        for ([_]u4{ 7, 0xa, 0xd }) |r| p.regs[r] = 0xff;
    }

    // takes what the players did when a frame starts, motion and events are used up
    pub fn feed(p: *Ports, dev: *const [2]Device, in: *Input, vdp: anytype) void {
        if (pads_only) return;
        for (&p.socket, dev) |*s, d| {
            if (s.dev != d) s.* = .{ .dev = d, .lines = s.lines, .reply = 0x1ff };
            switch (d) {
                .mouse => {
                    s.dx = std.math.clamp(s.dx +| in.mouse.dx, -255, 255);
                    s.dy = std.math.clamp(s.dy -| in.mouse.dy, -255, 255);
                },
                // it only shows the 8th line it sees
                .menacer => s.see[0] = aim(vdp, in.gun[0], 7, 1112),
                .justifier => for (&s.see, in.gun) |*t, g| {
                    t.* = aim(vdp, g, 0, 230);
                },
                .keyboard, .xband => for (in.keys[0..in.nkeys]) |k| s.key(k),
                .piano => for (in.notes[0..in.nnotes]) |n| s.note(n),
                else => {},
            }
        }
        in.mouse.dx = 0;
        in.mouse.dy = 0;
        in.nkeys = 0;
        in.nnotes = 0;
        p.next();
    }

    // when the gun answers: the hv counter games expect for the left edge of the picture gives each delay
    // 52 in h40 for the menacer (its 6 game cartridge), 18 in h32 for the justifier (lethal enforcers 2)
    fn aim(vdp: anytype, gun: anytype, first: i16, after: u64) u64 {
        return if (gun.x < 0 or gun.y < 0) 0 else vdp.beamAt(@min(gun.x, 319), @max(gun.y, first)) + after;
    }

    fn next(p: *Ports) void {
        p.beam = 0;
        for (&p.socket) |*s| for (s.see) |t| {
            if (t -% 1 < p.beam -% 1) p.beam = t;
        };
    }

    fn pins(p: *const Ports, dev: *const [2]Device, in: *const Input, i: usize, now: u64) u8 {
        return switch (dev[i]) {
            .pad3, .pad6 => p.pad[i * 4].read(in.pads[i * 4], now),
            else => if (pads_only) 0x7f else p.device(dev[i], in, i, now),
        };
    }

    fn device(p: *const Ports, dev: Device, in: *const Input, i: usize, now: u64) u8 {
        return switch (dev) {
            .four_way => {
                const n = p.socket[1].step;
                return if (i == 1) 0x7f else if (n > 3) 0x7c else p.pad[n].read(in.pads[n], now);
            },
            .activator => if (p.regs[i + 4] & 1 == 0) p.pad[i * 4].read(ringPad(in.ring[i]), now) else p.socket[i].pins(in, i, now),
            else => p.socket[i].pins(in, i, now),
        };
    }

    pub fn read(p: *const Ports, dev: *const [2]Device, in: *const Input, a: u32, now: u64) u8 {
        const r = a >> 1 & 0xf;
        return switch (r) {
            0 => p.version,
            1, 2, 3 => {
                const mask = 0x80 | p.regs[r + 3];
                const v = if (r == 3) 0x7f else p.pins(dev, in, r - 1, now);
                return (p.regs[r] & mask) | (v & ~mask);
            },
            else => p.regs[r],
        };
    }

    pub fn write(p: *Ports, dev: *const [2]Device, in: *const Input, a: u32, v: u8, now: u64) void {
        const r = a >> 1 & 0xf;
        switch (r) {
            1...6 => {
                p.regs[r] = v;
                const i = (r - 1) % 3;
                if (i < 2) p.drive(dev, in, i, now);
            },
            7, 0xa, 0xd => p.regs[r] = v,
            // s-ctrl: bps1 bps0 sin sout rint are r/w, rerr rrdy tful are status (sega manual, blastem)
            9, 0xc, 0xf => p.regs[r] = v & 0xf8,
            else => {},
        }
    }

    fn drive(p: *Ports, dev: *const [2]Device, in: *const Input, i: usize, now: u64) void {
        const data = p.regs[i + 1];
        const ctrl = p.regs[i + 4];
        if (pads_only) return p.pad[i * 4].write(data, ctrl, dev[i] == .pad6, now);
        p.socket[i].drive((data | ~ctrl) & 0x7f, ctrl, in, i, now);
        if (dev[0] == .four_way) {
            // port 2 picks the pad of port 1 when it pulls up and down low, the others keep their th
            const s = &p.socket[1];
            if (s.lines & 3 == 0) s.step = s.lines >> 4;
            if (s.step < 4) p.pad[s.step].write(p.regs[1], p.regs[4], in.pads[s.step] & three == 0, now);
        } else p.pad[i * 4].write(data, ctrl, dev[i] == .pad6, now);
        if ((p.regs[4] | p.regs[5]) & 0x80 != 0) p.beam = now;
    }

    // the cartridge's own ports: pads 2 and 3
    pub fn readCart(p: *const Ports, in: *const Input, now: u64) u16 {
        return @as(u16, p.pad[3].read(in.pads[3], now) & 0x3f) << 8 | p.pad[2].read(in.pads[2], now);
    }

    pub fn writeCart(p: *Ports, in: *const Input, v: u8, now: u64) void {
        for (p.pad[2..4], in.pads[2..4]) |*q, b| q.write(v << 6, th, b & three == 0, now);
    }

    // called once when the clock reaches beam, `md` is the console
    pub fn seeBeam(p: *Ports, md: anytype) void {
        if (pads_only) return;
        const now = p.beam;
        var low = false;
        for (&p.socket, 0..) |*s, i| {
            for (&s.see, 0..) |*t, gun| if (t.* -% 1 < now) {
                t.* = 0;
                s.light(gun);
            };
            if (p.regs[i + 4] & 0x80 != 0 and p.pins(&md.cfg.ports, &md.input, i, now) & s.lines & th == 0) low = true;
        }
        if (low and !p.asked) {
            md.vdp.run(md, now);
            md.vdp.light(now);
        }
        p.asked = low;
        p.next();
    }
};

// drives port 1 as a game does, a bus access every 140 master clocks
const Rig = struct {
    ports: Ports = .{},
    dev: [2]Device,
    in: Input = .{},
    now: u64 = 1 << 32,
    seen: u32 = 0, // interrupts asked

    fn init(dev: [2]Device) Rig {
        var r: Rig = .{ .dev = dev };
        r.ports.init("", 0);
        r.frame();
        return r;
    }

    fn frame(r: *Rig) void {
        r.ports.feed(&r.dev, &r.in, r);
    }

    fn set(r: *Rig, a: u32, v: u8) void {
        r.now += 140;
        r.ports.write(&r.dev, &r.in, a, v, r.now);
    }

    fn get(r: *Rig, a: u32) u8 {
        r.now += 140;
        return r.ports.read(&r.dev, &r.in, a, r.now) & 0x7f;
    }

    // moves tr and waits for tl to follow, as every game does with the devices that have an acknowledge
    fn ask(r: *Rig, v: u8) !u8 {
        r.set(3, v);
        for (0..100) |_| {
            const got = r.get(3);
            if (got << 1 & tr == v & tr) return got & 0xf;
        }
        return error.NoAnswer;
    }

    fn expectPacket(r: *Rig, want: []const u8) !void {
        r.set(9, 0x60);
        r.set(3, 0x60);
        const first = try r.ask(0x60);
        try std.testing.expectEqual(want[0], first);
        for (want[1..], 0..) |w, i| try std.testing.expectEqual(w, try r.ask(if (i % 2 == 0) 0x20 else 0));
        _ = try r.ask(0x60);
    }

    // the console for seeBeam and the vdp for feed: line `y`, pixel `x` after now
    pub fn beamAt(r: *const Rig, x: i16, y: i16) u64 {
        return r.now + @as(u64, @intCast(y)) * 3420 + @as(u64, @intCast(x)) * 8;
    }

    fn console(r: *Rig) void {
        const md = .{ .cfg = .{ .ports = r.dev }, .input = r.in, .vdp = Seen{ .n = &r.seen } };
        r.now = r.ports.beam;
        r.ports.seeBeam(&md);
    }

    const Seen = struct {
        n: *u32,
        fn run(_: Seen, _: anytype, _: u64) void {}
        fn light(s: Seen, _: u64) void {
            s.n.* += 1;
        }
    };
};

test "identity of each device as sega's peripheral ids" {
    for ([_]struct { Device, u8 }{
        .{ .none, 0xf },  .{ .pad3, 0xd },    .{ .pad6, 0xd },   .{ .team_player, 7 }, .{ .mouse, 3 },
        .{ .menacer, 0 }, .{ .justifier, 1 }, .{ .keyboard, 5 },
    }) |t| {
        var r: Rig = .init(@splat(t[0]));
        for ([_]u32{ 0, 2 }) |port| {
            r.set(9 + port, 0x40);
            r.set(3 + port, 0x40);
            const hi = r.get(3 + port);
            r.set(3 + port, 0);
            const lo = r.get(3 + port);
            const id = @as(u8, @intFromBool(hi & 0xc != 0)) << 3 | @as(u8, @intFromBool(hi & 3 != 0)) << 2 |
                @as(u8, @intFromBool(lo & 0xc != 0)) << 1 | @intFromBool(lo & 3 != 0);
            try std.testing.expectEqual(t[1], id);
        }
    }
}

test "mega mouse packet" {
    var r: Rig = .init(.{ .mouse, .none });
    r.in.mouse = .{ .dx = 0x35, .dy = 0x12, .buttons = 9 };
    r.frame();
    try std.testing.expectEqual(0, r.in.mouse.dx);
    // right is positive and down is negative
    try r.expectPacket(&.{ 0, 0xb, 0xf, 0xf, 2, 9, 3, 5, 0xe, 0xe });
    try r.expectPacket(&.{ 0, 0xb, 0xf, 0xf, 0, 9, 0, 0, 0, 0 });
    // motion adds up until it is read, and never overflows
    r.in.mouse = .{ .dx = -200, .dy = -3 };
    r.frame();
    r.in.mouse = .{ .dx = -200, .dy = -4 };
    r.frame();
    try r.expectPacket(&.{ 0, 0xb, 0xf, 0xf, 1, 0, 0, 1, 0, 7 });

    // tl follows tr after 12 us, the data comes first
    r.set(3, 0x20);
    r.set(3, 0);
    try std.testing.expectEqual(0x1b, r.get(3));
    r.now += 200;
    try std.testing.expectEqual(0x1f, r.get(3));
    r.now += 300;
    try std.testing.expectEqual(0x0f, r.get(3));
}

test "team player with 3 and 6 button pads" {
    var r: Rig = .init(.{ .none, .team_player });
    r.in.pads[4..8].* = .{ 0, three | 0x0c1, 0x812, three };
    // the same reads on port 2
    std.mem.swap(Device, &r.dev[0], &r.dev[1]);
    r.in.pads[0..4].* = r.in.pads[4..8].*;
    r.frame();
    try r.expectPacket(&.{
        3, 0xf, 0, 0, 1, 0, 1, 0, 0xf, 0xf, 0xf, 0xe, 3, 0xd, 0xe, 7, 0xf, 0xf, 0xf, 0xf,
    });
}

test "ea 4 way play" {
    var r: Rig = .init(.{ .four_way, .four_way });
    r.in.pads[0..4].* = .{ 1, 0x802, three | 4, 8 };
    r.set(3, 0x40);
    r.set(9, 0x40);
    r.set(5, 0x7c);
    r.set(0xb, 0x7f);
    try std.testing.expectEqual(0, r.get(3) & 3);
    // each pad has its own th count, so all of them give their extra buttons one after the other
    const want = [4][4]u8{ .{ 0x7e, 0x32, 0x30, 0x7f }, .{ 0x7d, 0x31, 0x30, 0x77 }, .{ 0x7b, 0x33, 0x33, 0x7b }, .{ 0x77, 0x33, 0x30, 0x7f } };
    for (want, 0..) |w, i| {
        r.set(5, @intCast(i << 4 | 0xc));
        var got: [8]u8 = undefined;
        for (&got, 0..) |*g, k| {
            r.set(3, if (k % 2 == 0) 0x40 else 0);
            g.* = r.get(3);
        }
        r.set(3, 0x40);
        try std.testing.expectEqual(w, [4]u8{ got[0], got[1], got[5], got[6] });
    }
}

test "j-cart" {
    var rom: [0x200]u8 = @splat(0);
    rom[0x183..][0..8].* = "T-120096".*;
    var r: Rig = .init(@splat(.pad3));
    r.ports.init(&rom, 0);
    try std.testing.expect(r.ports.jcart);
    r.in.pads[2] = 0x81;
    r.in.pads[3] = 0x42;
    // the high byte never shows th, Micro Machines 2 needs it
    try std.testing.expectEqual(0x3d7e, r.ports.readCart(&r.in, r.now));
    r.ports.writeCart(&r.in, 0, r.now);
    try std.testing.expectEqual(0x2112, r.ports.readCart(&r.in, r.now));
    rom[0x18a] = '1';
    r.ports.init(&rom, 0);
    try std.testing.expect(!r.ports.jcart);
}

test "saturn keyboard" {
    var r: Rig = .init(.{ .keyboard, .none });
    r.in.keys[0..3].* = .{ .{ .code = 0x52, .down = true }, .{ .code = 0x39, .down = true }, .{ .code = 0x52 } }; // up, caps lock
    r.in.nkeys = 2;
    r.frame();
    try r.expectPacket(&.{ 1, 1, 3, 4, 0xe, 0xf, 0xf, 8, 4, 0xe, 8, 9, 0, 1 });
    // an unfinished packet keeps its event
    try r.expectPacket(&.{ 1, 1, 3, 4 });
    try r.expectPacket(&.{ 1, 1, 3, 4, 0xe, 0xf, 0xf, 8, 4, 0xe, 5, 8, 0, 1 });
    r.in.keys[0] = .{ .code = 0x52 };
    r.in.nkeys = 1;
    r.frame();
    try r.expectPacket(&.{ 1, 1, 3, 4, 0xf, 0xf, 0xf, 8, 4, 7, 8, 9, 0, 1 });
    try r.expectPacket(&.{ 1, 1, 3, 4, 0xf, 0xf, 0xf, 8, 4, 6, 0, 0, 0, 1 });
}

test "xband keyboard" {
    var r: Rig = .init(.{ .xband, .none });
    try r.expectPacket(&.{ 0xc, 3, 6, 9, 0 });
    r.in.keys[0..2].* = .{ .{ .code = 4, .down = true }, .{ .code = 0x52 } }; // a, then up released
    r.in.nkeys = 2;
    r.frame();
    // a command from the console, caps lock light, keeps the keys
    r.set(3, 0x20);
    r.set(3, 0);
    r.set(9, 0x6f);
    for ([_]u8{ 0x20, 2, 0x20, 0, 0x2e, 0xd }) |v| _ = try r.ask(v);
    r.set(3, 0x60);
    try r.expectPacket(&.{ 0xc, 3, 6, 9 });
    try r.expectPacket(&.{ 0xc, 3, 6, 9, 5, 0, 0, 1, 0xc, 0xe, 0, 0xf, 0, 7, 5 });
    try r.expectPacket(&.{ 0xc, 3, 6, 9, 0 });
}

test "xe-1ap" {
    var r: Rig = .init(.{ .xe1ap, .none });
    r.in.pads[0] = 0x640; // a, D and E1
    r.in.stick[0] = .{ .x = 0x12, .y = 0x34, .throttle = 0x56 };
    r.set(9, 0x40);
    r.set(3, 0x40);
    try std.testing.expectEqual(0x6f, r.get(3));
    r.set(3, 0);
    // sharp's algorithm: tl gives the parity of the nibble, tr low says it is there
    for ([_]u8{ 7, 6, 1, 3, 0, 5, 2, 4, 0, 6, 0xf, 7 }, 0..) |w, i| {
        const got = for (0..100) |_| {
            const v = r.get(3);
            if (v & tr == 0 and v >> 4 & 1 == i & 1) break v;
        } else return error.NoAnswer;
        try std.testing.expectEqual(w, got & 0xf);
    }
    r.now += 7 * 400;
    try std.testing.expectEqual(0x2f, r.get(3));
}

test "activator" {
    var r: Rig = .init(.{ .activator, .none });
    r.in.ring[0] = 0x0201; // panel 1 low, panel 2 high
    // a pad while d0 is an input
    r.set(9, 0x40);
    r.set(3, 0x40);
    try std.testing.expectEqual(0x6e, r.get(3));
    r.set(9, 0x41);
    r.set(3, 0);
    try std.testing.expectEqual(4, r.get(3) & 0xf);
    for ([_]u8{ 0x1b, 0x3c, 0x3f, 0x3c }, 0..) |w, i| {
        r.set(3, @intCast(~i & 1));
        try std.testing.expectEqual(w, r.get(3));
    }
}

test "menacer" {
    var r: Rig = .init(.{ .menacer, .none });
    r.in.gun[0] = .{ .x = 100, .y = 50, .buttons = 1 | 2 };
    r.set(9, 0xb0);
    r.set(3, 0xff);
    try std.testing.expectEqual(0x70, r.get(3));
    r.set(3, 0xdf);
    try std.testing.expectEqual(0x5a, r.get(3));
    r.set(3, 0xcf);
    r.frame();
    const at = r.ports.beam;
    try std.testing.expectEqual(r.beamAt(100, 50) + 1112, at);
    r.console();
    try std.testing.expectEqual(1, r.seen);
    try std.testing.expectEqual(0x0a, r.get(3));
    r.set(3, 0xff);
    r.console();
    try std.testing.expectEqual(0x70, r.get(3));
    // nothing comes back from outside the screen
    r.in.gun[0].x = -1;
    r.set(3, 0xcf);
    r.console();
    r.frame();
    try std.testing.expectEqual(0, r.ports.beam);
}

test "two justifiers" {
    var r: Rig = .init(.{ .justifier, .none });
    r.in.gun = .{ .{ .x = 10, .y = 20, .buttons = 1 }, .{ .x = 10, .y = 90, .buttons = 2 } };
    r.set(9, 0xb0);
    // idle, then the buttons of the blue and pink guns
    for ([_]u8{ 0x10, 0, 0x30, 0x20 }, [_]u8{ 0x50, 0x42, 0x70, 0x61 }) |v, w| {
        r.set(3, v);
        try std.testing.expectEqual(w, r.get(3));
    }
    // pink is selected: the light of the blue one is ignored
    r.console();
    r.frame();
    r.console();
    try std.testing.expectEqual(0, r.seen);
    r.console();
    try std.testing.expectEqual(1, r.seen);
    try std.testing.expectEqual(0x21, r.get(3));
}

test "miracle piano" {
    var r: Rig = .init(.{ .piano, .none });
    r.set(9, 0x60);
    r.set(3, 0);
    const Miracle = struct {
        fn send(rig: *Rig, byte: u8) void {
            rig.set(3, th);
            rig.now += 1021;
            for (0..8) |i| {
                const bit = byte << @intCast(i) >> 1 & th;
                rig.set(3, bit);
                rig.set(3, bit | tr);
                rig.set(3, bit);
            }
            rig.set(3, 0);
        }
        fn receive(rig: *Rig) ?u8 {
            rig.set(3, th);
            rig.set(3, 0);
            if (rig.get(3) & 1 != 0) return null;
            var byte: u8 = 0;
            for (0..8) |_| {
                rig.set(3, tr);
                rig.set(3, 0);
                byte = byte << 1 | (rig.get(3) & 1);
            }
            return byte;
        }
    };
    try std.testing.expectEqual(null, Miracle.receive(&r));
    for ([_]u8{ 0xf0, 0, 0, 0x42, 1, 4, 0xf7 }) |b| Miracle.send(&r, b);
    for ([_]u8{ 0xf0, 0, 0, 0x42, 1, 5, 1, 10, 0xf7 }) |b| try std.testing.expectEqual(b, Miracle.receive(&r));
    r.in.notes[0..2].* = .{ .{ .note = 0x3c, .velocity = 0x50 }, .{ .note = 0x59, .velocity = 1 } };
    r.in.nnotes = 2;
    r.frame();
    for ([_]u8{ 0x90, 0x3c, 0x50, 0xf0, 0, 0, 0x42, 1, 1, 9, 0xf7 }) |b| try std.testing.expectEqual(b, Miracle.receive(&r));
    try std.testing.expectEqual(null, Miracle.receive(&r));
}
