// SPDX-License-Identifier: AGPL-3.0-only AND GPL-3.0-or-later
// bus timing and refresh adapted from BlastEm (c) 2013-2016 Michael Pavone
const std = @import("std");
pub const M68k = @import("m68k.zig").M68k;
pub const Z80 = @import("z80.zig").Z80;
pub const vdp = @import("vdp.zig");
pub const Vdp = vdp.Vdp;
pub const Ym2612 = @import("ym2612.zig").Ym2612;
pub const Psg = @import("psg.zig").Psg;
pub const debug = @import("debug.zig");
pub const mixer = @import("mixer.zig");
pub const port = @import("port.zig");
pub const smd = @import("smd.zig");
const Eeprom = @import("eeprom.zig").Eeprom;

pub const Screen = vdp.Screen;
pub const Buttons = port.Buttons;

pub const Region = enum(u8) { auto, jp, us, eu };

// what the player sets up, kept when a save state is loaded
pub const Config = struct {
    region: Region = .auto,
    ports: [2]port.Device = .{ .pad3, .pad3 },
    sound: mixer.Config = .{},
};

const mclk_ntsc = 53_693_175;
const mclk_pal = 53_203_424;
const m68k_cycle = 7;
const z80_cycle = 15;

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
        defer debug.leaveZ80();
        while (s.clock < until) {
            if (s.busreq or s.reset) s.clock = until else if (debug.execZ80()) return else s.cpu.step(s);
        }
    }

    fn load(s: *Sub, a: u16) u8 {
        const md = s.console();
        return switch (a >> 13) {
            0, 1 => s.ram[a & 0x1fff],
            2 => md.ymRead(s.clock, a),
            3 => if (a & 0xffe0 == 0x7f00) byteOf(md.vdpRead(a, md.stall()), a) else 0xff,
            else => if (md.bankAddr(a)) |b| {
                // many consoles return $ff for work ram (gen-hw.txt)
                if (b >= 0xe00000) debug.alert(.z80_bank, b);
                return md.load8(b, &s.clock);
            } else 0xff,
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
            else => if (md.bankAddr(a)) |b| {
                debug.access(.m68k, b, v, 1, true, .z80);
                md.store8(b, v, &s.clock);
            },
        }
    }

    pub fn fetch(s: *Sub, a: u16) u8 {
        defer s.clock += 4 * z80_cycle;
        return s.load(a);
    }
    pub fn read(s: *Sub, a: u16) u8 {
        defer s.clock += 3 * z80_cycle;
        const v = s.load(a);
        debug.access(.z80, a, v, 1, false, .z80);
        if (a >= 0x8000 and a != s.cpu.pc) debug.access(.m68k, s.bank | (a & 0x7fff), v, 1, false, .z80);
        return v;
    }
    pub fn write(s: *Sub, a: u16, v: u8) void {
        debug.access(.z80, a, v, 1, true, .z80);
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
    cfg: Config = .{},
    clock: u64 = 0,
    refresh: u64 = 0,
    last_sync: u64 = 0,
    open_bus: u16 = 0,
    bank_waits: u8 = 0,
    pal: bool = false,

    input: port.Input = .{},
    ports: port.Ports = .{},
    mixer: mixer.Mixer = .{},
    eeprom: Eeprom = .{},

    banks: [8]u8 = @splat(0),
    ssf2: bool = false,
    sram: [0x10000]u8 = @splat(0),
    sram_start: u32 = 0,
    sram_end: u32 = 0,
    sram_lanes: u16 = 0, // the bytes of a word the chip is wired to
    sram_on: bool = false,
    sram_wp: bool = false,
    sram_dirty: bool = false,

    pub fn init(md: *Md, rom: []const u8, cfg: Config) void {
        // defaults stay zero so this compiles to a memset, the rest of power-on state is set here
        md.* = .{ .rom = rom, .cfg = cfg };
        md.layout = comptime std.hash.Fnv1a_64.hash(layoutOf(Md));
        for (&md.banks, 0..) |*b, i| b.* = @intCast(i);
        const r = if (cfg.region == .auto) detectRegion(rom) else cfg.region;
        md.pal = r == .eu;
        md.ports.init(rom, @as(u8, if (r == .jp) 0x20 else 0xa0) | @as(u8, if (md.pal) 0x40 else 0));
        md.vdp.init(md.pal);
        md.ssf2 = rom.len > 0x400000 or (rom.len >= 0x108 and std.mem.eql(u8, rom[0x100..0x108], "SEGA SSF"));
        if (rom.len >= 0x1bc and rom[0x1b0] == 'R' and rom[0x1b1] == 'A') {
            md.sram_start = std.mem.readInt(u32, rom[0x1b4..0x1b8], .big) & 0xffffff;
            md.sram_end = std.mem.readInt(u32, rom[0x1b8..0x1bc], .big) & 0xffffff;
            md.sram_lanes = switch (rom[0x1b2] >> 3 & 3) {
                0 => 0xffff,
                2 => 0xff00,
                else => 0x00ff,
            };
        } else {
            md.sram_start = 0x200000;
            md.sram_end = 0x20ffff;
            md.sram_lanes = 0x00ff;
        }
        md.sram_on = rom.len <= md.sram_start;
        md.eeprom = .detect(rom);
        @memset(md.sram[0..md.eeprom.size], 0xff);
        md.reset();
    }

    pub fn reset(md: *Md) void {
        md.eeprom.on = false;
        md.sub.reset = true;
        md.sub.busreq = false;
        md.sub.cpu.reset();
        md.ym.reset();
        md.cpu.reset(md);
    }

    // the debugger can end it early, the next call goes on from there
    pub fn runFrame(md: *Md) void {
        md.mixer.n = 0;
        md.ports.feed(&md.cfg.ports, &md.input, &md.vdp);
        const frame = md.vdp.frame;
        while (md.vdp.frame == frame) {
            if (debug.exec()) break;
            md.cpu.step(md);
            md.sync();
        }
        md.syncAudio(md.clock);
    }

    pub fn screen(md: *const Md, borders: bool) Screen {
        return md.vdp.screen(borders);
    }

    pub fn audio(md: *const Md) []const [2]i16 {
        return md.mixer.samples[0..md.mixer.n];
    }

    pub fn mclk(md: *const Md) f64 {
        return if (md.pal) mclk_pal else mclk_ntsc;
    }

    pub fn sampleRate(md: *const Md) f64 {
        return md.mclk() / mixer.divider;
    }

    pub fn saveRam(md: *Md) []u8 {
        return md.sram[0..if (md.eeprom.size != 0) md.eeprom.size else (md.sram_end & 0xffff) + 1];
    }

    pub fn saveState(md: *const Md) []const u8 {
        return std.mem.asBytes(md);
    }

    pub fn loadState(md: *Md, state: []const u8) bool {
        if (state.len != @sizeOf(Md)) return false;
        if (!std.mem.eql(u8, state[@offsetOf(Md, "layout")..][0..8], std.mem.asBytes(&md.layout))) return false;
        const rom = md.rom;
        const cfg = md.cfg;
        @memcpy(std.mem.asBytes(md), state);
        md.rom = rom;
        md.cfg = cfg;
        return true;
    }

    // catch up the lazy chips: vdp first so the z80 sees interrupts at their exact time
    fn sync(md: *Md) void {
        // a gun latches the counters at the pixel it sees, before the vdp goes past it
        if (md.ports.beam != 0 and md.clock >= md.ports.beam) md.ports.seeBeam(md);
        if (md.clock >= md.vdp.next_event) md.vdp.run(md, md.clock);
        md.sub.run(md.clock);
    }

    fn syncAudio(md: *Md, until: u64) void {
        md.mixer.run(&md.ym, &md.psg, &md.cfg.sound, until);
    }

    // 68000 bus: each access is 4 cycles plus waits, devices latch at the end of the cycle (as blastem)

    pub const tas_writeback = false;

    pub fn read8(md: *Md, a: u32) u8 {
        md.access();
        defer md.settle(a);
        const v = md.load8(a, &md.clock);
        debug.access(.m68k, a, v, 1, false, .m68k);
        return v;
    }
    pub fn read16(md: *Md, a: u32) u16 {
        md.access();
        defer md.settle(a);
        md.open_bus = md.load16(a, &md.clock);
        debug.access(.m68k, a, md.open_bus, 2, false, .m68k);
        return md.open_bus;
    }
    pub fn write8(md: *Md, a: u32, v: u8) void {
        md.access();
        debug.access(.m68k, a, v, 1, true, .m68k);
        md.store8(a, v, &md.clock);
        md.settle(a);
    }
    pub fn write16(md: *Md, a: u32, v: u16) void {
        md.access();
        debug.access(.m68k, a, v, 2, true, .m68k);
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
    pub fn exception(_: *Md, vec: u8) void {
        debug.exception(vec);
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
        const v = md.load16(a & 0xfffffe, &md.clock);
        debug.access(.m68k, a, v, 2, false, .dma);
        return v;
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
            else => md.unmapped(a),
        };
    }

    fn unmapped(md: *const Md, a: u32) u16 {
        debug.alert(.unmapped_read, a);
        return md.floating();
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
            else => md.cartWrite(a, v, 0xffff),
        }
    }

    fn store8(md: *Md, a: u32, v: u8, clock: *u64) void {
        switch (a >> 16) {
            0xa0 => md.zWrite(a, v),
            0xa1 => if (a & 0xffe0 == 0) md.ioWrite(a, v, clock.*) else md.ctrlWrite(a, v),
            0xc0...0xdf => md.vdpWrite(a, @as(u16, v) * 0x0101, clock),
            0xe0...0xff => md.ram[a & 0xffff] = v,
            else => md.cartWrite(a, @as(u16, v) * 0x0101, if (a & 1 == 0) 0xff00 else 0x00ff),
        }
    }

    // the byte the 68000 sees at `a`, null for registers and holes: lets the debugger look without side effects
    pub fn byteAt(md: *Md, a: u32) ?*u8 {
        switch (a >> 16 & 0xff) {
            0x00...0x3f => {
                if (md.eeprom.size == 0 and md.sramMapped(a)) return &md.sram[a & 0xffff];
                const off = @as(u32, md.banks[a >> 19 & 7]) << 19 | (a & 0x7ffff);
                return if (off < md.rom.len) @constCast(&md.rom[off]) else null;
            },
            0xa0 => return if (a & 0x7fff < 0x4000) &md.sub.ram[a & 0x1fff] else null,
            0xe0...0xff => return &md.ram[a & 0xffff],
            else => return null,
        }
    }

    // the 68000 goes on from `pc`: its two prefetched words are read without side effects
    pub fn jump(md: *Md, pc: u32) void {
        const a = pc & 0xfffffe;
        md.cpu.state = .run;
        md.cpu.pc = a + 4;
        md.cpu.ird = md.wordAt(a);
        md.cpu.irc = md.wordAt(a + 2);
    }

    fn wordAt(md: *Md, a: u32) u16 {
        const hi = md.byteAt(a) orelse return 0;
        const lo = md.byteAt(a + 1) orelse return 0;
        return @as(u16, hi.*) << 8 | lo.*;
    }

    fn sramMapped(md: *const Md, a: u32) bool {
        return md.sram_on and a >= md.sram_start & ~@as(u32, 1) and a <= md.sram_end;
    }

    fn cartRead(md: *const Md, a: u32) u16 {
        const jcart = md.ports.jcart and a >= 0x380000;
        if (md.eeprom.size != 0) {
            const open = if (jcart) md.ports.readCart(&md.input, md.clock) else md.floating();
            if (md.eeprom.read(a & ~@as(u32, 1), open)) |v| return v;
        } else if (md.sramMapped(a)) return std.mem.readInt(u16, md.sram[a & 0xfffe ..][0..2], .big);
        if (jcart) return md.ports.readCart(&md.input, md.clock);
        const off = @as(u32, md.banks[a >> 19]) << 19 | (a & 0x7fffe);
        return if (off + 1 < md.rom.len) std.mem.readInt(u16, md.rom[off..][0..2], .big) else md.unmapped(a);
    }

    // `mask` covers the bytes written, a byte comes on both halves of `v`
    fn cartWrite(md: *Md, a: u32, v: u16, mask: u16) void {
        if (md.ports.jcart and a >= 0x380000 and a < 0x400000) return md.ports.writeCart(&md.input, @truncate(v), md.clock);
        if (md.eeprom.size != 0 and a >= 0x200000 and a < 0x400000) {
            if (md.eeprom.write(&md.sram, a & ~@as(u32, 1), v, mask)) md.sram_dirty = true;
            return;
        }
        if (md.sram_wp or !md.sramMapped(a) or a > 0x3fffff)
            return debug.alert(if (a > 0x3fffff) .unmapped_write else .rom_write, a);
        const lanes = if (mask == 0xffff) md.sram_lanes else mask;
        if (lanes & 0xff00 != 0) md.sram[a & 0xfffe] = @truncate(v >> 8);
        if (lanes & 0x00ff != 0) md.sram[a & 0xfffe | 1] = @truncate(v);
        md.sram_dirty = true;
    }

    fn zBusOwned(md: *const Md) bool {
        return md.sub.busreq and !md.sub.reset;
    }

    // the z80 bus costs the 68000 one wait state, and floats unless the bus was granted
    fn zRead(md: *Md, a: u32) ?u8 {
        md.clock += m68k_cycle;
        if (!md.zBusOwned()) {
            debug.alert(.z80_bus, a);
            return null;
        }
        return switch (a >> 13 & 7) {
            0, 1 => md.sub.ram[a & 0x1fff],
            2 => md.ymRead(md.clock, @truncate(a)),
            else => 0xff,
        };
    }

    fn zWrite(md: *Md, a: u32, v: u8) void {
        md.clock += m68k_cycle;
        if (!md.zBusOwned()) return debug.alert(.z80_bus, a);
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
        if (b >> 16 != 0xa0) return b;
        debug.alert(.z80_bank, b);
        return null;
    }

    fn ioRead(md: *Md, a: u32, now: u64) u8 {
        return md.ports.read(&md.cfg.ports, &md.input, a, now);
    }

    fn ioWrite(md: *Md, a: u32, v: u8, now: u64) void {
        md.ports.write(&md.cfg.ports, &md.input, a, v, now);
    }

    fn ctrlRead(md: *Md, a: u32) u8 {
        const open: u8 = @truncate(md.open_bus >> 8);
        return if (a & 0xff00 == 0x1100) (open & 0xfe) | @intFromBool(!md.zBusOwned()) else open;
    }

    fn ctrlWrite(md: *Md, a: u32, v: u8) void {
        switch (a & 0xffff) {
            0x1100 => {
                md.sub.busreq = v & 1 != 0;
                debug.event(.busreq, 0, v & 1);
            },
            0x1200 => {
                const held = v & 1 == 0;
                debug.event(.z80_reset, 0, v & 1);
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
                if (md.eeprom.board != .acclaim) md.eeprom.on = v & 1 != 0;
            },
            0x30f3, 0x30f5, 0x30f7, 0x30f9, 0x30fb, 0x30fd, 0x30ff => if (md.ssf2) {
                md.banks[(a & 0xf) >> 1] = v & 0x3f;
            },
            else => {},
        }
    }

    fn vdpRead(md: *Md, a: u32, clock: *u64) u16 {
        const reg: u5 = @truncate(a);
        if (reg >= 0x10) return md.open_bus;
        return md.vdp.read(md, clock, reg & 0x1e);
    }

    fn vdpWrite(md: *Md, a: u32, v: u16, clock: *u64) void {
        const reg: u5 = @truncate(a);
        switch (reg) {
            0x00...0x0f, 0x1c...0x1f => md.vdp.write(md, clock, reg & 0x1e, v),
            0x10...0x17 => {
                md.syncAudio(clock.*);
                md.psg.write(@truncate(v));
                debug.event(.psg, 0, v & 0xff);
            },
            else => debug.alert(.vdp_port, a),
        }
    }

    fn ymRead(md: *Md, now: u64, a: u16) u8 {
        md.syncAudio(now);
        return md.ym.read(@truncate(a), md.cfg.sound.ym);
    }

    fn ymWrite(md: *Md, now: u64, a: u16, v: u8) void {
        md.syncAudio(now);
        md.ym.write(@truncate(a), v);
        debug.event(.ym, a & 3, v);
    }
};

test {
    _ = .{ debug, smd, port, mixer, @import("eeprom.zig"), vdp };
}

test "a word written to battery ram reaches the bytes its chip is wired to" {
    const S = struct {
        var md: Md = undefined;
        var rom: [0x200]u8 = @splat(0);
    };
    const md = &S.md;
    // types of the sega header: 16 bits, even bytes, odd bytes
    for ([_]u8{ 0xe0, 0xf0, 0xf8 }, [_]u16{ 0x1234, 0x1200, 0x0034 }) |kind, want| {
        S.rom[0x1b0..0x1bc].* = .{ 'R', 'A', kind, 0x20, 0, 0x20, 0, 0, 0, 0x20, 0x3f, 0xff };
        md.init(&S.rom, .{});
        md.write16(0x200010, 0x1234);
        try std.testing.expectEqual(want, md.read16(0x200010));
        md.write8(0x200013, 0x56);
        try std.testing.expectEqual(0x56, md.read8(0x200013));
        try std.testing.expect(md.sram_dirty);
    }
    // the last word of a chip that ends on an even byte
    S.rom[0x1b0..0x1bc].* = .{ 'R', 'A', 0xf0, 0x20, 0, 0x20, 0, 0, 0, 0x20, 0x3f, 0xfe };
    md.init(&S.rom, .{});
    md.write16(0x203ffe, 0x1234);
    try std.testing.expectEqual(0x12, md.read8(0x203ffe));
}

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
