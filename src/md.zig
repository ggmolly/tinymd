// SPDX-License-Identifier: AGPL-3.0-only AND GPL-3.0-or-later
// bus timing and refresh adapted from BlastEm (c) 2013-2016 Michael Pavone
const std = @import("std");
pub const M68k = @import("m68k.zig").M68k;
pub const Z80 = @import("z80.zig").Z80;
pub const Vdp = @import("vdp.zig").Vdp;
pub const Ym2612 = @import("ym2612.zig").Ym2612;
pub const Psg = @import("psg.zig").Psg;

pub const Screen = @import("vdp.zig").Screen;

pub const Region = enum { auto, jp, us, eu };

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

const mclk_ntsc = 53_693_175;
const mclk_pal = 53_203_424;
const m68k_cycle = 7;
const z80_cycle = 15;
const ym_cycle = 42;
const psg_cycle = 240;
const max_samples = 1200;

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

    fn read(p: *Pad, buttons: Buttons, now: u64) u8 {
        p.sync(now);
        const b: u12 = @bitCast(buttons);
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

// the z80 side of the console: its cpu, ram and the window into 68000 space
const Sub = struct {
    cpu: Z80(Sub) = .{},
    ram: [0x2000]u8 = @splat(0),
    bank: u32 = 0,
    clock: u64 = 0,
    busreq: bool = false,
    reset: bool = false,

    fn console(s: *Sub) *Md {
        return @alignCast(@fieldParentPtr("sub", s));
    }

    fn run(s: *Sub, until: u64) void {
        while (s.clock < until) {
            if (s.busreq or s.reset) s.clock = until else s.cpu.step(s);
        }
    }

    fn load(s: *Sub, a: u16) u8 {
        const md = s.console();
        return switch (a >> 13) {
            0, 1 => s.ram[a & 0x1fff],
            2 => md.ymRead(s.clock, a),
            3 => if (a & 0xffe0 == 0x7f00) byteOf(md.vdpRead(a, md.stall()), a) else 0xff,
            else => if (md.bankAddr(a)) |b| md.load8(b, &s.clock) else 0xff,
        };
    }

    fn store(s: *Sub, a: u16, v: u8) void {
        const md = s.console();
        switch (a >> 13) {
            0, 1 => s.ram[a & 0x1fff] = v,
            2 => md.ymWrite(s.clock, a, v),
            3 => if (a < 0x6100) {
                s.bank = (s.bank >> 1 | @as(u32, v & 1) << 23) & 0xff8000;
            } else if (a & 0xffe0 == 0x7f00) md.vdpWrite(a, @as(u16, v) * 0x0101, md.stall()),
            else => if (md.bankAddr(a)) |b| md.store8(b, v, &s.clock),
        }
    }

    pub fn fetch(s: *Sub, a: u16) u8 {
        defer s.clock += 4 * z80_cycle;
        return s.load(a);
    }
    pub fn read(s: *Sub, a: u16) u8 {
        defer s.clock += 3 * z80_cycle;
        return s.load(a);
    }
    pub fn write(s: *Sub, a: u16, v: u8) void {
        s.store(a, v);
        s.clock += 3 * z80_cycle;
    }
    pub fn in(s: *Sub, _: u16) u8 {
        s.clock += 4 * z80_cycle;
        return 0xff;
    }
    pub fn out(s: *Sub, _: u16, _: u8) void {
        s.clock += 4 * z80_cycle;
    }
    pub fn idle(s: *Sub, t: u32) void {
        s.clock += t * z80_cycle;
    }
    pub fn int(s: *Sub) bool {
        return s.console().vdp.z80Int(s.clock);
    }
};

// name, place and size of every field, it changes when old save states no longer fit
fn layoutOf(comptime T: type) []const u8 {
    @setEvalBranchQuota(1_000_000);
    var s: []const u8 = std.fmt.comptimePrint("{d}", .{@sizeOf(T)});
    switch (@typeInfo(T)) {
        .array => |a| s = s ++ layoutOf(a.child),
        .@"enum" => |e| for (e.field_names) |f| {
            s = s ++ f;
        },
        .@"struct" => |t| for (t.field_names) |f| {
            s = s ++ std.fmt.comptimePrint("{s}{d}", .{ f, @offsetOf(T, f) }) ++ layoutOf(@FieldType(T, f));
        },
        else => {},
    }
    return s;
}

pub const Md = struct {
    layout: u64 = 0,
    cpu: M68k(Md) = .{},
    sub: Sub = .{},
    vdp: Vdp = .{},
    ym: Ym2612 = .{},
    psg: Psg = .{},
    ram: [0x10000]u8 = @splat(0),
    rom: []const u8 = &.{},
    clock: u64 = 0,
    refresh: u64 = 0,
    last_sync: u64 = 0,
    open_bus: u16 = 0,
    bank_waits: u8 = 0,
    pal: bool = false,
    version: u8 = 0,

    pads: [2]Buttons = .{ .{}, .{} },
    six_button: bool = false,
    pad: [2]Pad = .{ .{}, .{} },
    io: [16]u8 = @splat(0),

    banks: [8]u8 = @splat(0),
    ssf2: bool = false,
    sram: [0x10000]u8 = @splat(0),
    sram_start: u32 = 0,
    sram_end: u32 = 0,
    sram_on: bool = false,
    sram_wp: bool = false,
    sram_dirty: bool = false,

    audio_clock: u64 = 0,
    psg_clock: u64 = 0,
    ym_phase: u8 = 0,
    ym_acc: [2]i32 = .{ 0, 0 },
    psg_acc: i32 = 0,
    psg_n: i32 = 0,
    psg_dc: i32 = 0,
    samples: [max_samples][2]i16 = undefined,
    nsamples: usize = 0,

    pub fn init(md: *Md, rom: []const u8, region: Region) void {
        // defaults stay zero so this compiles to a memset, the rest of power-on state is set here
        md.* = .{ .rom = rom };
        md.layout = comptime std.hash.Fnv1a_64.hash(layoutOf(Md));
        for (&md.pad) |*p| p.th = 0x40;
        for (&md.banks, 0..) |*b, i| b.* = @intCast(i);
        for ([_]u4{ 7, 0xa, 0xd }) |r| md.io[r] = 0xff;
        const r = if (region == .auto) detectRegion(rom) else region;
        md.pal = r == .eu;
        md.version = @as(u8, if (r == .jp) 0x20 else 0xa0) | @as(u8, if (md.pal) 0x40 else 0);
        md.vdp.init(md.pal);
        md.ssf2 = rom.len > 0x400000 or (rom.len >= 0x108 and std.mem.eql(u8, rom[0x100..0x108], "SEGA SSF"));
        if (rom.len >= 0x1bc and rom[0x1b0] == 'R' and rom[0x1b1] == 'A') {
            md.sram_start = std.mem.readInt(u32, rom[0x1b4..0x1b8], .big) & 0xffffff;
            md.sram_end = std.mem.readInt(u32, rom[0x1b8..0x1bc], .big) & 0xffffff;
        } else {
            md.sram_start = 0x200000;
            md.sram_end = 0x20ffff;
        }
        md.sram_on = rom.len <= md.sram_start;
        md.reset();
    }

    pub fn reset(md: *Md) void {
        md.sub.reset = true;
        md.sub.busreq = false;
        md.sub.cpu.reset();
        md.ym.reset();
        md.cpu.reset(md);
    }

    pub fn runFrame(md: *Md) void {
        md.nsamples = 0;
        const frame = md.vdp.frame;
        while (md.vdp.frame == frame) {
            md.cpu.step(md);
            md.sync();
        }
        md.syncAudio(md.clock);
    }

    pub fn screen(md: *const Md, borders: bool) Screen {
        return md.vdp.screen(borders);
    }

    pub fn audio(md: *const Md) []const [2]i16 {
        return md.samples[0..md.nsamples];
    }

    pub fn mclk(md: *const Md) f64 {
        return if (md.pal) mclk_pal else mclk_ntsc;
    }

    pub fn sampleRate(md: *const Md) f64 {
        return md.mclk() / (24 * ym_cycle);
    }

    pub fn saveRam(md: *Md) []u8 {
        return md.sram[0 .. (md.sram_end & 0xffff) + 1];
    }

    pub fn saveState(md: *const Md) []const u8 {
        return std.mem.asBytes(md);
    }

    pub fn loadState(md: *Md, state: []const u8) bool {
        if (state.len != @sizeOf(Md)) return false;
        if (!std.mem.eql(u8, state[@offsetOf(Md, "layout")..][0..8], std.mem.asBytes(&md.layout))) return false;
        const rom = md.rom;
        @memcpy(std.mem.asBytes(md), state);
        md.rom = rom;
        return true;
    }

    // catch up the lazy chips: vdp first so the z80 sees interrupts at their exact time
    fn sync(md: *Md) void {
        if (md.clock >= md.vdp.next_event) md.vdp.run(md, md.clock);
        md.sub.run(md.clock);
    }

    fn syncAudio(md: *Md, until: u64) void {
        while (md.audio_clock + ym_cycle <= until) {
            const out = md.ym.clock();
            md.ym_acc[0] += out[0];
            md.ym_acc[1] += out[1];
            md.audio_clock += ym_cycle;
            while (md.psg_clock + psg_cycle <= md.audio_clock) {
                md.psg_acc += md.psg.tick();
                md.psg_n += 1;
                md.psg_clock += psg_cycle;
            }
            md.ym_phase += 1;
            if (md.ym_phase < 24) continue;
            // levels match blastem's fm/psg balance, the psg is unipolar so its dc is tracked and removed
            const psg = @divTrunc(md.psg_acc * 4, @max(md.psg_n, 1) * 7);
            md.psg_dc += psg - (md.psg_dc >> 8);
            if (md.nsamples < max_samples) {
                for (&md.samples[md.nsamples], md.ym_acc) |*s, fm|
                    s.* = @intCast(std.math.clamp(fm * 7 + psg - (md.psg_dc >> 8), -32768, 32767));
                md.nsamples += 1;
            }
            md.ym_phase = 0;
            md.ym_acc = .{ 0, 0 };
            md.psg_acc = 0;
            md.psg_n = 0;
        }
    }

    // 68000 bus: each access is 4 cycles plus waits, devices latch at the end of the cycle (as blastem)

    pub const tas_writeback = false;

    pub fn read8(md: *Md, a: u32) u8 {
        md.access();
        defer md.settle(a);
        return md.load8(a, &md.clock);
    }
    pub fn read16(md: *Md, a: u32) u16 {
        md.access();
        defer md.settle(a);
        md.open_bus = md.load16(a, &md.clock);
        return md.open_bus;
    }
    pub fn write8(md: *Md, a: u32, v: u8) void {
        md.access();
        md.store8(a, v, &md.clock);
        md.settle(a);
    }
    pub fn write16(md: *Md, a: u32, v: u16) void {
        md.access();
        md.store16(a, v, &md.clock);
        md.settle(a);
    }
    pub fn idle(md: *Md, cycles: u32) void {
        md.clock += cycles * m68k_cycle;
        md.refreshDelay();
    }
    pub fn ipl(md: *Md) u3 {
        md.sync();
        return md.vdp.ipl();
    }
    pub fn iack(md: *Md, level: u3) void {
        md.vdp.iack(level);
        // vpa autovector cycle waits for the e clock (cpu clock / 10): 9 to 18 clocks (fx68k vma logic)
        md.clock += (9 + (11 - md.clock / m68k_cycle % 10) % 10) * m68k_cycle;
    }

    // dram refresh steals 2 cycles every 128 (blastem model)
    const refresh_interval = 128 * m68k_cycle;

    fn access(md: *Md) void {
        md.refreshDelay();
        md.clock += 4 * m68k_cycle;
        md.sync();
    }

    // paid as time passes, not at the next access, so a long stop leaves no debt behind
    fn refreshDelay(md: *Md) void {
        md.refresh += md.clock - md.last_sync;
        md.last_sync = md.clock;
        md.clock += md.refresh / refresh_interval * 2 * m68k_cycle;
        md.refresh %= refresh_interval;
    }

    // io and vdp accesses never wait for refresh, nor does the time the 68000 spent stalled or halted by dma
    fn settle(md: *Md, a: u32) void {
        if (a < 0xa00000 or a >= 0xe00000) return;
        md.refresh = (md.refresh + md.clock - md.last_sync) % refresh_interval;
        md.last_sync = md.clock;
    }

    pub fn dmaRead(md: *Md, a: u32) u16 {
        return md.load16(a & 0xfffffe, &md.clock);
    }

    fn load16(md: *Md, a: u32, clock: *u64) u16 {
        return switch (a >> 16) {
            0x00...0x3f => md.cartRead(a),
            0xa0 => if (md.zRead(a)) |v| @as(u16, v) * 0x0101 else md.floating(),
            0xa1 => if (a & 0xffe0 == 0)
                @as(u16, md.ioRead(a, clock.*)) * 0x0101
            else
                @as(u16, md.ctrlRead(a)) << 8,
            0xc0...0xdf => md.vdpRead(a, clock),
            0xe0...0xff => std.mem.readInt(u16, md.ram[a & 0xfffe ..][0..2], .big),
            else => md.floating(),
        };
    }

    // unmapped reads see the prefetched opcode's high byte, the low byte reads 0 (gen-hw.txt)
    fn floating(md: *const Md) u16 {
        return md.open_bus & 0xff00;
    }

    fn load8(md: *Md, a: u32, clock: *u64) u8 {
        return switch (a >> 16) {
            0xa0 => md.zRead(a) orelse byteOf(md.floating(), a),
            0xa1 => if (a & 0xffe0 == 0) md.ioRead(a, clock.*) else if (a & 1 == 0) md.ctrlRead(a) else 0,
            0xe0...0xff => md.ram[a & 0xffff],
            else => byteOf(md.load16(a & ~@as(u32, 1), clock), a),
        };
    }

    fn store16(md: *Md, a: u32, v: u16, clock: *u64) void {
        switch (a >> 16) {
            0xa0 => md.zWrite(a, @truncate(v >> 8)),
            0xa1 => if (a & 0xffe0 == 0) md.ioWrite(a, @truncate(v), clock.*) else md.ctrlWrite(a, @truncate(v >> 8)),
            0xc0...0xdf => md.vdpWrite(a, v, clock),
            0xe0...0xff => std.mem.writeInt(u16, md.ram[a & 0xfffe ..][0..2], v, .big),
            else => md.cartWrite(a | 1, @truncate(v)),
        }
    }

    fn store8(md: *Md, a: u32, v: u8, clock: *u64) void {
        switch (a >> 16) {
            0xa0 => md.zWrite(a, v),
            0xa1 => if (a & 0xffe0 == 0) md.ioWrite(a, v, clock.*) else md.ctrlWrite(a, v),
            0xc0...0xdf => md.vdpWrite(a, @as(u16, v) * 0x0101, clock),
            0xe0...0xff => md.ram[a & 0xffff] = v,
            else => md.cartWrite(a, v),
        }
    }

    fn sramMapped(md: *const Md, a: u32) bool {
        return md.sram_on and a >= md.sram_start & ~@as(u32, 1) and a <= md.sram_end;
    }

    fn cartRead(md: *const Md, a: u32) u16 {
        if (md.sramMapped(a)) return std.mem.readInt(u16, md.sram[a & 0xfffe ..][0..2], .big);
        const off = @as(u32, md.banks[a >> 19]) << 19 | (a & 0x7fffe);
        return if (off + 1 < md.rom.len) std.mem.readInt(u16, md.rom[off..][0..2], .big) else md.floating();
    }

    fn cartWrite(md: *Md, a: u32, v: u8) void {
        if (md.sram_wp or !md.sramMapped(a) or a > 0x3fffff) return;
        md.sram[a & 0xffff] = v;
        md.sram_dirty = true;
    }

    fn zBusOwned(md: *const Md) bool {
        return md.sub.busreq and !md.sub.reset;
    }

    // the z80 bus costs the 68000 one wait state, and floats unless the bus was granted
    fn zRead(md: *Md, a: u32) ?u8 {
        md.clock += m68k_cycle;
        if (!md.zBusOwned()) return null;
        return switch (a >> 13 & 7) {
            0, 1 => md.sub.ram[a & 0x1fff],
            2 => md.ymRead(md.clock, @truncate(a)),
            else => 0xff,
        };
    }

    fn zWrite(md: *Md, a: u32, v: u8) void {
        md.clock += m68k_cycle;
        if (!md.zBusOwned()) return;
        switch (a >> 13 & 7) {
            0, 1 => md.sub.ram[a & 0x1fff] = v,
            2 => md.ymWrite(md.clock, @truncate(a), v),
            3 => if (a & 0x1f00 == 0) md.sub.store(0x6000, v),
            else => {},
        }
    }

    // z80 accesses to the 68000 bus (bank and vdp/psg) stall the z80 3 cycles and the 68000 9.7 on
    // average (jgenesis hardware measurement)
    fn stall(md: *Md) *u64 {
        md.sub.clock += 3 * z80_cycle;
        md.bank_waits = (md.bank_waits + 1) % 10;
        md.clock += (9 + @as(u64, @intFromBool(md.bank_waits < 7))) * m68k_cycle;
        return &md.sub.clock;
    }

    // an access to its own area locks up
    fn bankAddr(md: *Md, a: u16) ?u32 {
        _ = md.stall();
        const b = md.sub.bank | (a & 0x7fff);
        return if (b >> 16 == 0xa0) null else b;
    }

    fn ioRead(md: *Md, a: u32, now: u64) u8 {
        const r = a >> 1 & 0xf;
        return switch (r) {
            0 => md.version,
            1, 2, 3 => {
                const mask = 0x80 | md.io[r + 3];
                const pins = if (r == 3) 0x7f else md.pad[r - 1].read(md.pads[r - 1], now);
                return (md.io[r] & mask) | (pins & ~mask);
            },
            else => md.io[r],
        };
    }

    fn ioWrite(md: *Md, a: u32, v: u8, now: u64) void {
        const r = a >> 1 & 0xf;
        switch (r) {
            1...6 => {
                md.io[r] = v;
                const p = (r - 1) % 3;
                if (p < 2) md.pad[p].write(md.io[p + 1], md.io[p + 4], md.six_button, now);
            },
            7, 0xa, 0xd => md.io[r] = v,
            // s-ctrl: bps1 bps0 sin sout rint are r/w, rerr rrdy tful are status (sega manual, blastem)
            9, 0xc, 0xf => md.io[r] = v & 0xf8,
            else => {},
        }
    }

    fn ctrlRead(md: *Md, a: u32) u8 {
        const open: u8 = @truncate(md.open_bus >> 8);
        return if (a & 0xff00 == 0x1100) (open & 0xfe) | @intFromBool(!md.zBusOwned()) else open;
    }

    fn ctrlWrite(md: *Md, a: u32, v: u8) void {
        switch (a & 0xffff) {
            0x1100 => md.sub.busreq = v & 1 != 0,
            0x1200 => {
                const held = v & 1 == 0;
                if (held and !md.sub.reset) {
                    md.sub.cpu.reset();
                    md.syncAudio(md.clock);
                    md.ym.reset();
                } else if (!held and md.sub.reset) {
                    md.syncAudio(md.clock);
                    md.ym.release();
                }
                md.sub.reset = held;
            },
            0x30f1 => {
                md.sram_on = v & 1 != 0 or md.rom.len <= md.sram_start;
                md.sram_wp = v & 2 != 0; // ssf2.txt, blastem writes only when (reg & 3) == 1
            },
            0x30f3, 0x30f5, 0x30f7, 0x30f9, 0x30fb, 0x30fd, 0x30ff => if (md.ssf2) {
                md.banks[(a & 0xf) >> 1] = v & 0x3f;
            },
            else => {},
        }
    }

    fn vdpRead(md: *Md, a: u32, clock: *u64) u16 {
        const port: u5 = @truncate(a);
        if (port >= 0x10) return md.open_bus;
        return md.vdp.read(md, clock, port & 0x1e);
    }

    fn vdpWrite(md: *Md, a: u32, v: u16, clock: *u64) void {
        const port: u5 = @truncate(a);
        switch (port) {
            0x00...0x0f, 0x1c...0x1f => md.vdp.write(md, clock, port & 0x1e, v),
            0x10...0x17 => {
                md.syncAudio(clock.*);
                md.psg.write(@truncate(v));
            },
            else => {},
        }
    }

    fn ymRead(md: *Md, now: u64, a: u16) u8 {
        md.syncAudio(now);
        return md.ym.read(@truncate(a));
    }

    fn ymWrite(md: *Md, now: u64, a: u16, v: u8) void {
        md.syncAudio(now);
        md.ym.write(@truncate(a), v);
    }
};

fn byteOf(w: u16, a: u32) u8 {
    return @truncate(if (a & 1 == 0) w >> 8 else w);
}

fn detectRegion(rom: []const u8) Region {
    if (rom.len < 0x1f3) return .us;
    const codes = rom[0x1f0..0x1f3];
    if (std.mem.indexOfAny(u8, codes, "JUE") == null) {
        const bits = std.fmt.charToDigit(codes[0], 16) catch return .us;
        return if (bits & 4 != 0) .us else if (bits & 1 != 0) .jp else if (bits & 8 != 0) .eu else .us;
    }
    return if (std.mem.indexOfScalar(u8, codes, 'U') != null) .us else if (std.mem.indexOfScalar(u8, codes, 'J') != null) .jp else .eu;
}
