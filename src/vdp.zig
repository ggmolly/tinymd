// SPDX-License-Identifier: AGPL-3.0-only AND GPL-3.0-or-later
// adapted from the vdp of BlastEm (c) 2013 Michael Pavone
const std = @import("std");
const debug = @import("debug.zig");

pub const max_w = 347;
pub const max_h = 588;

pub const Screen = struct {
    pixels: []const u32,
    stride: usize,
    width: usize,
    height: usize,

    pub fn hash(s: Screen, h: *std.hash.Fnv1a_64) void {
        for (0..s.height) |y| h.update(std.mem.sliceAsBytes(s.pixels[y * s.stride ..][0..s.width]));
    }
};

pub const SpriteEntry = struct { link: u8, w: u8, h: u8, word: u16, x: i16, y: i16 };

pub const line_mclk = 3420;
const border_l = 13;
// slots before the display enable bit reaches the fetches and the pixels (from Nuked-MD)
const slot_delay = 2;
const pixel_delay = 8;
const z80_int_len = 2573;
// h40 slot lengths during hsync (hcounter 230-246), pixels run at mclk/10 for part of them
const hsync = [17]u8{ 19, 20, 20, 20, 18, 20, 20, 20, 18, 20, 20, 20, 18, 20, 20, 20, 19 };
// measured by TmEE (spritesmind t=2188): normal, shadow, highlight
pub const level = [3][8]u8{
    .{ 0, 52, 87, 116, 144, 172, 206, 255 },
    .{ 0, 29, 52, 70, 87, 101, 116, 130 },
    .{ 130, 144, 158, 172, 187, 206, 228, 255 },
};

fn slotLen(h40: bool, h: u8) u16 {
    return if (!h40) 20 else if (h >= 230 and h < 247) hsync[h - 230] else 16;
}

fn nextH(h40: bool, h: u8) u8 {
    if (h40 and h == 182) return 229;
    if (!h40 and h == 147) return 233;
    return h +% 1;
}

const Op = enum(u4) { none, ext, refresh, fetch_a, map1, map2, fetch_b, map3, compose, attr, cell, hscroll, latch };

// work done by each slot of a displayed line, [h40][hcounter] (blastem slot map)
const ops = blk: {
    var t: [2][256]Op = @splat(@splat(.none));
    for (0..2) |m| {
        const cols = if (m == 1) 20 else 16;
        for (0..cols) |k| {
            const s = 1 + 8 * k;
            t[m][s] = .fetch_a;
            t[m][s + 1] = if (k % 4 == 3) .refresh else .ext;
            t[m][s + 2] = .map1;
            t[m][s + 3] = .map2;
            t[m][s + 4] = .fetch_b;
            t[m][s + 5] = .attr;
            t[m][s + 6] = .map3;
            t[m][s + 7] = .compose;
        }
        const e = 8 * cols + 1;
        t[m][e] = .ext;
        t[m][e + 1] = .ext;
        for (e + 2..e + 22) |h| t[m][h] = .cell;
        for (229..256) |h| t[m][h] = .cell;
        t[m][244] = .hscroll;
        t[m][249] = .fetch_a;
        t[m][251] = .map1;
        t[m][252] = .map2;
        t[m][253] = .fetch_b;
        t[m][255] = .map3;
        t[m][0] = .compose;
    }
    t[1][232] = .ext;
    t[0][145] = .ext;
    t[0][243] = .latch;
    break :blk t;
};

// mclk offset of each hcounter value from hcounter 0
pub const pos = blk: {
    @setEvalBranchQuota(10000);
    var t: [2][256]u16 = @splat(@splat(0));
    for (0..2) |m| {
        var h: u8 = 0;
        var c: u16 = 0;
        while (true) {
            t[m][h] = c;
            c += slotLen(m == 1, h);
            h = nextH(m == 1, h);
            if (h == 0) break;
        }
    }
    break :blk t;
};

// refresh slots when the display is off (blastem guesses for h32)
fn blankRefresh(h40: bool, h: u8) bool {
    return if (h40) switch (h) {
        250, 26, 59, 90, 122, 154 => true,
        else => false,
    } else switch (h) {
        243, 19, 51, 83, 115 => true,
        else => false,
    };
}

const Fifo = struct { cycle: u64 = 0, address: u17 = 0, value: u16 = 0, cd: u6 = 0, partial: bool = false };
const Sprite = struct { x: u16 = 0, base: u16 = 0, step: u16 = 0, last: u8 = 0, pp: u8 = 0, flip: bool = false }; // `last` is its last column of cells
const State = enum(u2) { active, inactive, preparing };

pub const Vdp = struct {
    fb: [max_w * max_h]u32 = @splat(0),
    frame: u32 = 0,
    next_event: u64 = 0,
    pal: bool = false,

    cycles: u64 = 0, // start of the next slot to run
    hslot: u8 = 0,
    vcounter: u16 = 0,
    state: State = .active,
    vram: [0x10000]u8 = @splat(0),
    cram: [64]u16 = @splat(0),
    vsram: [40]u16 = @splat(0),
    sat: [320]u8 = @splat(0),
    regs: [24]u8 = @splat(0),
    colors: [192]u32 = @splat(0), // normal, shadow, highlight

    fifo: [4]Fifo = @splat(.{}),
    fifo_r: u2 = 0,
    fifo_n: u3 = 0,
    address: u17 = 0,
    address_hi: u17 = 0,
    cd: u6 = 0,
    pending: bool = false,
    prefetch: u16 = 0,
    fetched: bool = false,
    read_half: bool = false,
    read_latency: u64 = 0,
    dma: bool = false,

    vint: bool = false,
    hint: bool = false,
    xint: bool = false,
    hint_counter: u8 = 0,
    vint_at: u64 = 0,
    field: bool = false,
    hv_latch: u16 = 0,
    dbg: u3 = 0,
    ovf: bool = false,
    collide: bool = false,

    win_h: u8 = 0,
    win_v: u8 = 0,
    window: bool = false,
    window_edge: bool = false,
    vlatch: [2]u16 = @splat(0),
    hs: [2]u16 = @splat(0),
    col1: u16 = 0,
    col2: u16 = 0,
    voff: u16 = 0,
    tmp_a: [32]u8 = @splat(0),
    tmp_b: [32]u8 = @splat(0),
    off_a: u5 = 0,
    off_b: u5 = 0,
    comp: [max_w]u8 = @splat(0),
    line: [320]u8 = @splat(0),
    spr: [20][2]u8 = @splat(@splat(0)),
    nspr: u8 = 0,
    link: u8 = 0, // next sprite to scan, 80 and up ends the list
    pop: u8 = 0, // places of the found list already shifted out
    attrs: [20]Sprite = @splat(.{}),
    drawn: Sprite = .{},
    cur: u8 = 0,
    cx: u8 = 0,
    masked: bool = false,
    can_mask: bool = false,

    out: u32 = 0,
    row: ?u16 = null, // next framebuffer row, counted from the top border like the hardware
    out_on: bool = false,
    on: u16 = 0, // display enable of the last 16 slots

    pub fn init(v: *Vdp, pal: bool) void {
        v.pal = pal;
        @memset(&v.fb, 0xff000000);
        for (0..64) |i| v.updateColor(@intCast(i));
    }

    pub fn run(v: *Vdp, bus: anytype, until: u64) void {
        while (v.cycles <= until) v.slot(bus);
        const p = &pos[@intFromBool(v.h40())];
        const here = p[v.hslot];
        const lc = p[if (v.h40()) 164 else 132];
        v.next_event = v.cycles + @min((lc + line_mclk - here) % line_mclk, (line_mclk - here) % line_mclk);
    }

    pub fn read(v: *Vdp, bus: anytype, clock: *u64, port: u5) u16 {
        v.run(bus, clock.*);
        const r: u16 = switch (port) {
            0, 2 => v.dataRead(bus, clock),
            4, 6 => v.status(bus),
            8...14 => if (v.regs[0] & 2 != 0) v.hv_latch else v.hv(clock.*),
            else => 0,
        };
        if (port >= 8) debug.event(.hv, 0, r);
        v.run(bus, clock.*);
        return r;
    }

    pub fn write(v: *Vdp, bus: anytype, clock: *u64, port: u5, value: u16) void {
        v.run(bus, clock.*);
        switch (port) {
            0, 2 => v.dataWrite(bus, clock, value),
            4, 6 => v.ctrlWrite(bus, clock, value),
            0x1c => v.dbg = @truncate(value >> 6),
            else => {},
        }
        v.run(bus, clock.*);
    }

    pub fn ipl(v: *const Vdp) u3 {
        if (v.vint and v.regs[1] & 0x20 != 0) return 6;
        if (v.hint and v.regs[0] & 0x10 != 0) return 4;
        if (v.xint and v.regs[11] & 8 != 0) return 2;
        return 0;
    }

    // a light gun saw the beam: latches the hv counter (reg 0 bit 1) and asks for interrupt 2
    pub fn light(v: *Vdp, at: u64) void {
        if (v.regs[0] & 2 != 0) v.hv_latch = v.hv(at);
        v.xint = true;
    }

    // when the beam draws the pixel `x`, `y` of the picture next
    pub fn beamAt(v: *const Vdp, x: i16, y: i16) u64 {
        const wide = v.h40();
        const p = &pos[@intFromBool(wide)];
        // the counter goes to the next line after the picture, and runs up to 0x200 above it
        var line: i64 = v.vcounter;
        if (line >= 0x1ca) line -= 0x200;
        if (v.hslot > @as(u8, if (wide) 164 else 132)) line -= 1;
        const slots: usize = @intCast(6 + @divFloor(x + border_l, 2));
        // a ntsc console in v30 counts more lines than its frame has
        const wait = @mod((y - line) * line_mclk + p[slots] - p[v.hslot], @as(i64, if (v.pal) 313 else 262) * line_mclk);
        return v.cycles + @as(u64, @intCast(wait));
    }

    // clears whatever is asserted now, not what was acknowledged (fatal rewind)
    pub fn iack(v: *Vdp, lvl: u3) void {
        debug.event(.iack, 0, lvl);
        if (v.vint and v.regs[1] & 0x20 != 0) v.vint = false else if (v.hint and v.regs[0] & 0x10 != 0) v.hint = false else v.xint = false;
    }

    pub fn z80Int(v: *const Vdp, at: u64) bool {
        return v.vint_at != 0 and at >= v.vint_at and at - v.vint_at < z80_int_len;
    }

    pub fn screen(v: *const Vdp, borders: bool) Screen {
        const b = v.border();
        const il: usize = if (v.interlace()) 2 else 1;
        const w: usize = if (v.h40()) 320 else 256;
        const a = v.activeLines();
        if (borders) return .{ .pixels = &v.fb, .stride = max_w, .width = w + 27, .height = (b[0] + a + b[1]) * il };
        return .{ .pixels = v.fb[b[0] * il * max_w + border_l ..], .stride = max_w, .width = w, .height = a * il };
    }

    pub fn h40(v: *const Vdp) bool {
        return v.regs[12] & 1 != 0;
    }

    fn interlace(v: *const Vdp) bool {
        return v.regs[12] & 2 != 0;
    }

    pub fn dbl(v: *const Vdp) bool {
        return v.regs[12] & 6 == 6;
    }

    fn slotMclk(v: *const Vdp) u64 {
        return if (v.h40()) 16 else 20;
    }

    pub fn activeLines(v: *const Vdp) u16 {
        return if (v.regs[1] & 8 != 0) 240 else 224;
    }

    pub fn border(v: *const Vdp) [2]u16 {
        if (v.regs[1] & 8 != 0) return if (v.pal) .{ 30, 24 } else .{ 1, 3 };
        return if (v.pal) .{ 38, 32 } else .{ 11, 8 };
    }

    pub fn satBase(v: *const Vdp) u17 {
        const a = @as(u17, v.regs[5]) << 9 & @as(u17, if (v.regs[1] & 0x80 != 0) 0x1ffff else 0xffff);
        return if (v.h40()) a & 0x1fc00 else a;
    }

    // an entry of the sprite list as the vdp sees it: link, size and y from its cache, the rest from vram
    pub fn sprite(v: *const Vdp, i: u8) SpriteEntry {
        const e = v.sat[@as(usize, i) * 4 ..][0..4];
        const table = @as(u16, @truncate(v.satBase())) +% @as(u16, if (v.h40()) i else i & 63) * 8;
        const y: i16 = @intCast((@as(u16, e[0]) << 8 | e[1]) & @as(u16, if (v.dbl()) 0x3ff else 0x1ff));
        return .{
            .link = e[3] & 0x7f,
            .w = (e[2] >> 2 & 3) + 1,
            .h = (e[2] & 3) + 1,
            .word = v.vw(table +% 4),
            .x = @as(i16, @intCast(v.vw(table +% 6) & 0x1ff)) - 128,
            .y = y - @as(i16, if (v.dbl()) 256 else 128),
        };
    }

    pub fn vw(v: *const Vdp, a: u16) u16 {
        return @as(u16, v.vram[a]) << 8 | v.vram[a +% 1];
    }

    pub fn hv(v: *const Vdp, at: u64) u16 {
        var l = v.vcounter;
        if (v.interlace()) {
            l = if (v.dbl()) l << 1 else l & 0x1fe;
            if (l & 0x100 != 0) l |= 1;
        }
        // the h40 counter shows b6 and e4 for one pixel each (9-bit internal counter)
        const h = if (v.hslot == 182 and v.h40() and v.cycles - at <= 8) 0xe4 else v.hslot;
        return (l << 8) | h;
    }

    // catch the cpu clock up to the vdp after a stall, rounded to 68000 cycles
    fn stallTo(v: *const Vdp, clock: *u64) void {
        if (v.cycles > clock.*) clock.* += (v.cycles - clock.* + 6) / 7 * 7;
    }

    fn slot(v: *Vdp, bus: anytype) void {
        const h = v.hslot;
        const wide = v.h40();
        if (v.vcounter == v.activeLines()) {
            if (h == 0) {
                v.vint = true;
                v.vint_at = v.cycles;
                debug.event(.vint, 0, 0);
            } else if (h == 1) v.field = v.interlace() and !v.field;
        }
        v.on = v.on << 1 | @intFromBool(v.state != .inactive and v.regs[1] & 0x40 != 0);
        if (h == 6) v.startRow();
        const e: u8 = if (wide) 163 else 131;
        if (h == e) {
            v.cur = 0;
            v.cx = 0;
            v.masked = false;
        }
        if (v.out_on) v.output(h, wide);
        var no_dma = false;
        if (v.on >> slot_delay & 1 != 0) {
            const op = ops[@intFromBool(wide)][h];
            if (h >= e + 6 and op != .ext and op != .latch) v.scan();
            switch (op) {
                .none => {},
                .ext => v.external(),
                .refresh => no_dma = true,
                .fetch_a => v.fetch(colOf(h), 0),
                .map1 => v.renderMap(v.col1, &v.tmp_a, v.off_a),
                .map2 => v.renderMap(v.col2, &v.tmp_a, v.off_a +% 8),
                .fetch_b => v.fetch(colOf(h), 1),
                .map3 => v.renderMap(v.col1, &v.tmp_b, v.off_b),
                .compose => v.compose(colOf(h)),
                .attr => v.attr(),
                .cell => v.cell(),
                .hscroll => v.hscroll(),
                .latch => {
                    if (v.regs[11] & 4 == 0) v.vlatch = v.vsram[0..2].*;
                    v.external();
                },
            }
        } else {
            // a blanked slot still shifts the list of found sprites
            if (h < 128 and h & 1 == 0) v.pop += 1;
            if (!wide and h == 243 and v.regs[11] & 4 == 0) v.vlatch = v.vsram[0..2].*;
            if (!blankRefresh(wide, h)) v.external();
            no_dma = blankRefresh(wide, h) or blankRefresh(wide, h -% 1);
        }
        if (v.dma and v.regs[23] & 0x80 == 0 and !no_dma) v.dmaSource(bus);
        v.cycles += slotLen(wide, h);
        v.hslot = nextH(wide, h);
        if (v.hslot == @as(u8, if (wide) 165 else 133)) v.advanceLine();
    }

    fn colOf(h: u8) u8 {
        return if (h >= 249 or h == 0) 0 else (h + 7) / 8 * 2;
    }

    // the vertical counter skips from the first value to the second
    // ntsc v30 never jumps: a 512 line frame that rolls on a tv (nemesis hv-counter-progression)
    pub fn jump(v: *const Vdp) [2]u16 {
        return if (v.regs[1] & 8 != 0)
            (if (v.pal) .{ 0x10b, 0x1d2 } else .{ 0x200, 0 })
        else
            (if (v.pal) .{ 0x103, 0x1ca } else .{ 0xeb, 0x1e5 });
    }

    fn advanceLine(v: *Vdp) void {
        const was_inactive = v.state == .inactive;
        v.nspr = 0;
        v.link = 0;
        v.pop = 0;
        const j = v.jump();
        v.vcounter += 1;
        v.vcounter = if (v.vcounter == j[0]) j[1] else v.vcounter & 0x1ff;
        v.win_h = v.regs[17];
        v.win_v = v.regs[18];
        if (v.h40() and v.regs[11] & 4 == 0) v.vlatch = v.vsram[0..2].*;
        if (was_inactive) {
            v.hint_counter = v.regs[10];
        } else if (v.hint_counter != 0) {
            v.hint_counter -= 1;
        } else {
            v.hint = true;
            v.hint_counter = v.regs[10];
            debug.event(.hint, 0, 0);
        }
        // vblank starts only when the counter hits the current mode's end line, so a v30 switch skips it
        v.state = switch (v.state) {
            .active => if (v.vcounter == v.activeLines()) .inactive else .active,
            .inactive => if (v.vcounter == 0x1ff) .preparing else .inactive,
            .preparing => .active,
        };
    }

    // mid-frame v28/v30 switches must not move rows, so the top border line starts a new count
    fn startRow(v: *Vdp) void {
        if (v.row == null and v.vcounter >= 0x200 - v.border()[0]) v.row = 0;
        const r = v.row orelse return;
        v.out_on = true;
        v.out = @as(u32, if (v.interlace()) r * 2 + @intFromBool(v.field) else r) * max_w;
    }

    // two pixels per slot through the current palette, so cram changes land on the right pixel
    fn output(v: *Vdp, h: u8, wide: bool) void {
        const w: u16 = if (wide) 347 else 283;
        const p = @as(u16, h -% 6) * 2;
        const show = v.on >> pixel_delay & 1 != 0;
        // a layer forced by the debug register hides the backdrop, borders included
        const bg = if (v.dbg & 6 != 0) 0 else v.regs[7] & 0x3f;
        inline for (0..2) |i| if (p + i < w) {
            const c: u8 = if (show) v.comp[p + i] else 0;
            v.fb[v.out + p + i] = v.colors[if (c & 0x3f != 0) c else c & 0xc0 | bg];
        };
        if (p + 2 >= w) {
            v.out_on = false;
            const b = v.border();
            const r = v.row.? + 1;
            v.row = if (r < b[0] + v.activeLines() + b[1]) r else null;
            if (v.row == null) v.frame += 1;
        }
    }

    fn updateColor(v: *Vdp, i: u6) void {
        const c = v.cram[i];
        for (0..3) |k| {
            const l = &level[k];
            v.colors[k * 64 + i] = 0xff000000 | @as(u32, l[c >> 9 & 7]) << 16 | @as(u32, l[c >> 5 & 7]) << 8 | l[c >> 1 & 7];
        }
    }

    fn cramWrite(v: *Vdp, a: u17, value: u16, by: debug.Source) void {
        const i: u6 = @truncate(a >> 1);
        debug.access(.cram, @as(u32, i) * 2, value & 0xeee, 2, true, by);
        debug.event(.cram, i, value & 0xeee);
        v.cram[i] = value & 0xeee;
        v.updateColor(i);
        // cram dot: the written color shows at the current pixel
        const p = @as(u32, v.hslot -% 6) * 2 + 1;
        if (v.out_on and p < @as(u32, if (v.h40()) 347 else 283)) v.fb[v.out + p] = v.colors[i];
    }

    fn vramByte(v: *Vdp, a: u17, b: u8, by: debug.Source) void {
        debug.access(.vram, a & 0xffff, b, 1, true, by);
        debug.event(.vram, a & 0xffff, b);
        v.vram[@as(u16, @truncate(a))] = b;
        v.satByte(a, b);
    }

    // a byte of vram, cram or vsram changed by the debugger
    pub fn poke(v: *Vdp, space: debug.Space, a: u16, b: u8) void {
        if (space == .vram) {
            v.vram[a] = b;
            // in 128k mode the cache follows addresses from before the remap
            if (v.regs[1] & 0x84 != 0x84) v.satByte(a, b);
            return;
        }
        const i = a >> 1;
        const w = if (space == .cram) &v.cram[i] else &v.vsram[i];
        const mask: u16 = if (space == .cram) 0xeee else 0x7ff;
        w.* = mask & if (a & 1 == 0) @as(u16, b) << 8 | (w.* & 0xff) else (w.* & 0xff00) | b;
        if (space == .cram) v.updateColor(@intCast(i));
    }

    fn satByte(v: *Vdp, a: u17, b: u8) void {
        const off = a -% v.satBase();
        if (a & 4 == 0 and off < 640) v.sat[(off & 3) | (off >> 1 & 0x1fc)] = b;
    }

    fn advanceDma(v: *Vdp) void {
        v.regs[21] +%= 1;
        if (v.regs[21] == 0) v.regs[22] +%= 1;
        v.address +%= v.regs[15];
        const len = (@as(u16, v.regs[20]) << 8 | v.regs[19]) -% 1;
        v.regs[20] = @truncate(len >> 8);
        v.regs[19] = @truncate(len);
        if (len == 0) {
            v.dma = false;
            v.cd &= 0xf;
            debug.event(.dma_end, 0, 0);
        }
    }

    fn dmaAddress(v: *const Vdp) u32 {
        return @as(u32, v.regs[23] & 0x7f) << 17 | @as(u32, v.regs[22]) << 9 | @as(u32, v.regs[21]) << 1;
    }

    fn dmaSource(v: *Vdp, bus: anytype) void {
        if (v.fifo_n == 4) return;
        v.fifo[v.fifo_r +% @as(u2, @truncate(v.fifo_n))] = .{
            .cycle = v.cycles + 2 * v.slotMclk(),
            .address = v.address,
            .value = bus.dmaRead(v.dmaAddress()),
            .cd = v.cd,
        };
        debug.queued();
        v.fifo_n += 1;
        v.advanceDma();
    }

    fn external(v: *Vdp) void {
        const mode = v.regs[23] & 0xc0;
        if (v.dma and mode == 0x80 and v.fifo_n == 0) {
            // fill: replay the last fifo entry, only its high byte reaches vram
            v.fifo_r -%= 1;
            v.fifo_n = 1;
            const e = &v.fifo[v.fifo_r];
            e.cycle = v.cycles;
            e.address = v.address;
            e.partial = true;
            v.advanceDma();
        }
        // undriven bits of cram/vsram reads and fills come from the next fifo entry
        const next = v.fifo[v.fifo_r +% @as(u2, @truncate(v.fifo_n))].value;
        if (v.fifo_n != 0 and v.fifo[v.fifo_r].cycle <= v.cycles) {
            const e = &v.fifo[v.fifo_r];
            const wide_vram = v.regs[1] & 0x84 == 0x84;
            const by: debug.Source = if (e.cd & 0x20 == 0) .m68k else if (mode == 0x80) .vdp else .dma;
            switch (e.cd & 0xf) {
                1 => if (wide_vram) {
                    const a = e.address;
                    const m: u16 = @truncate((a & 0x3fc) | (a >> 1 & 0xfc01) | (a >> 9 & 2));
                    v.vram[m ^ 1] = @truncate(e.value);
                    debug.access(.vram, m ^ 1, e.value & 0xff, 1, true, by);
                    debug.event(.vram, m ^ 1, e.value & 0xff);
                    // the sprite cache still sees the full word at the address before the remap
                    v.satByte(a, @truncate(e.value >> 8));
                    v.satByte(a ^ 1, @truncate(e.value));
                } else {
                    v.vramByte(e.address ^ 1, @truncate(if (e.partial) e.value >> 8 else e.value), by);
                    if (!e.partial) {
                        e.address ^= 1;
                        e.partial = true;
                        return;
                    }
                },
                3 => v.cramWrite(e.address, if (e.partial) next else e.value, by),
                5 => {
                    const i = e.address >> 1 & 63;
                    const value = (if (e.partial) next else e.value) & 0x7ff;
                    if (i < 40) v.vsram[i] = value;
                    debug.access(.vsram, @as(u32, i) * 2, value, 2, true, by);
                    debug.event(.vsram, i, value);
                },
                else => if (v.cd & 6 == 0 and !e.partial and !wide_vram) {
                    e.partial = true;
                    return;
                },
            }
            v.fifo_r +%= 1;
            v.fifo_n -= 1;
            if (v.fifo_n == 0 and v.cd & 0x20 != 0 and mode == 0x80) v.dma = true;
        } else if (v.dma and mode == 0xc0) {
            if (v.fetched) {
                v.vramByte(v.address ^ 1, @truncate(v.prefetch), .vdp);
                v.advanceDma();
                v.fetched = false;
            } else {
                v.prefetch = v.vram[(@as(u16, v.regs[22]) << 8 | v.regs[21]) ^ 1];
                v.fetched = true;
            }
        } else if (v.cd & 1 == 0 and !v.fetched and !v.pending and v.read_latency <= v.cycles) {
            const a: u16 = @truncate(v.address);
            switch (v.cd & 0xf) {
                0 => if (v.read_half) {
                    v.prefetch |= v.vram[a | 1];
                    v.read_half = false;
                } else {
                    v.prefetch = @as(u16, v.vram[a & 0xfffe]) << 8;
                    v.read_half = true;
                    return;
                },
                0xc => v.prefetch = v.vram[a ^ 1] | (next & 0xff00),
                8 => v.prefetch = v.cram[a >> 1 & 63] | (next & 0xf111),
                4 => {
                    const i = a >> 1 & 63;
                    v.prefetch = (if (i < 40) v.vsram[i] else v.vsram[0]) | (next & 0xf800);
                },
                else => return,
            }
            v.fetched = true;
            v.address +%= v.regs[15];
        }
    }

    fn clearPending(v: *Vdp) void {
        if (!v.pending) return;
        v.pending = false;
        v.fetched = false;
        v.read_half = false;
    }

    fn dataWrite(v: *Vdp, bus: anytype, clock: *u64, value: u16) void {
        if (v.dma) debug.alert(.vdp_busy, v.address);
        v.clearPending();
        if (v.cd & 0x20 != 0 and v.regs[23] & 0xc0 == 0x80) v.dma = false;
        if (v.fifo_n == 4) {
            while (v.fifo_n == 4) v.slot(bus);
            v.stallTo(clock);
        }
        v.fifo[v.fifo_r +% @as(u2, @truncate(v.fifo_n))] = .{
            .cycle = clock.* + 2 * v.slotMclk(),
            .address = v.address,
            .value = value,
            .cd = v.cd,
        };
        debug.queued();
        v.fifo_n += 1;
        v.address +%= v.regs[15];
    }

    fn dataRead(v: *Vdp, bus: anytype, clock: *u64) u16 {
        v.clearPending();
        debug.event(.read, v.address, v.cd);
        switch (v.cd & 0xf) {
            0, 4, 8, 0xc => {},
            else => return v.prefetch,
        }
        const start = v.cycles;
        while (!v.fetched) v.slot(bus);
        v.fetched = false;
        if (v.cycles != start) {
            v.stallTo(clock);
            v.read_latency = v.cycles + v.slotMclk() * @as(u64, if (clock.* - v.cycles < 2) 2 else 3);
        } else v.read_latency = clock.* + 2 * v.slotMclk();
        return v.prefetch;
    }

    fn ctrlWrite(v: *Vdp, bus: anytype, clock: *u64, value: u16) void {
        if (v.dma) debug.alert(.vdp_busy, v.address);
        if (!v.pending) {
            v.address = v.address_hi | (value & 0x3fff);
            v.cd = (v.cd & 0x3c) | @as(u6, @truncate(value >> 14));
            if (value & 0xc000 == 0x8000) return v.regWrite(@truncate(value >> 8), @truncate(value), clock.*);
            v.pending = true;
            return;
        }
        v.address_hi = @as(u17, value & 7) << 14;
        v.address = (v.address & 0x3fff) | v.address_hi;
        // the dma enable bit gates writes to cd5
        const keep: u6 = if (v.regs[1] & 0x10 != 0) 3 else 0x23;
        v.cd = (v.cd & keep) | (@as(u6, @truncate(value >> 2)) & ~keep);
        v.pending = false;
        v.fetched = false;
        v.read_half = false;
        if (v.cd & 1 == 0) v.read_latency = clock.* + 3 * v.slotMclk();
        if (v.cd & 0x20 == 0) return;
        debug.event(switch (v.regs[23] >> 6) {
            2 => .fill,
            3 => .copy,
            else => .dma,
        }, v.address, @as(u32, v.regs[20]) << 8 | v.regs[19]);
        if (v.regs[23] & 0xc0 == 0x80) return;
        if (v.regs[23] & 0x80 != 0) {
            v.dma = true;
            return;
        }
        debug.dma(v.dmaAddress(), @as(u16, v.regs[20]) << 8 | v.regs[19]);
        // 68k bus dma starts 3 slots later and halts the cpu until the last word is read
        v.run(bus, clock.* + 3 * v.slotMclk());
        v.dma = true;
        while (v.dma) v.slot(bus);
        v.stallTo(clock);
    }

    fn regWrite(v: *Vdp, r: u5, value: u8, at: u64) void {
        debug.vdpReg(r, value);
        if (r >= 24) return;
        if (r == 0 and value & 2 != 0 and v.regs[0] & 2 == 0) v.hv_latch = v.hv(at);
        v.regs[r] = if (r == 7) value & 0x3f else value;
    }

    fn status(v: *Vdp, bus: anytype) u16 {
        const s = bus.open_bus & 0xfc00 | v.flags();
        debug.event(.status, 0, s);
        v.pending = false;
        v.ovf = false;
        v.collide = false;
        return s;
    }

    // the status register without the side effects of a read
    pub fn flags(v: *const Vdp) u16 {
        var s: u16 = 0;
        if (v.fifo_n == 0) s |= 0x200;
        if (v.fifo_n == 4) s |= 0x100;
        if (v.vint) s |= 0x80;
        if (v.ovf) s |= 0x40;
        if (v.collide) s |= 0x20;
        if (v.interlace() and !v.field) s |= 0x10;
        if (v.state == .inactive or v.regs[1] & 0x40 == 0) s |= 8;
        // hblank: h40 b3-05, h32 93-04 (nemesis)
        if (if (v.h40()) v.hslot > 0xb2 or v.hslot < 6 else v.hslot > 0x92 or v.hslot < 5) s |= 4;
        if (v.cd & 0x20 != 0) s |= 2;
        if (v.pal) s |= 1;
        return s;
    }

    fn hscroll(v: *Vdp) void {
        var mask: u16 = 0;
        if (v.regs[11] & 2 != 0) mask |= 0xf8;
        if (v.regs[11] & 1 != 0) mask |= 7;
        const a = (@as(u16, v.regs[13] & 0x3f) << 10) +% (v.vcounter & mask) * 4;
        v.hs = .{ v.vw(a), v.vw(a +% 2) };
    }

    fn planeLine(v: *const Vdp) u16 {
        return if (v.dbl()) v.vcounter * 2 + @intFromBool(v.field) else v.vcounter;
    }

    // fetch the two name table entries of a 2-cell column for plane a (b=0) or b
    fn fetch(v: *Vdp, column: u8, b: u1) void {
        const d = v.dbl();
        const line = v.planeLine();
        const sh: u4 = if (d) 4 else 3;
        const vmask: u16 = if (d) 15 else 7;
        const col: u16 = column;
        if (v.regs[11] & 4 != 0) {
            if (column != 0) {
                v.vlatch[b] = v.vsram[col - 2 + b];
            } else if (!v.h40()) {
                v.vlatch = .{ 0, 0 };
            } else if (b == 0) {
                // leftmost partial column sees the and of both latches on 40-entry vsram consoles
                v.vlatch[0] &= v.vlatch[1];
                v.vlatch[1] = v.vlatch[0];
            }
        }
        if (b == 0) {
            const wh = v.win_h;
            const wv = v.win_v;
            const lc: u16 = if (wh & 0x80 != 0) @as(u16, wh & 0x1f) * 2 + 2 else 0;
            var rc: u16 = if (wh & 0x80 != 0) 42 else @as(u16, wh & 0x1f) * 2;
            if (wh & 0x80 == 0 and rc != 0) rc += 2;
            const wl = @as(u16, wv & 0x1f) << sh;
            const top: u16 = if (wv & 0x80 != 0) wl else 0;
            const bot: u16 = if (wv & 0x80 != 0) (if (d) 481 else 241) else wl;
            if ((col >= lc and col < rc) or (line >= top and line < bot)) {
                const wide = v.h40();
                const base = (@as(u16, v.regs[3]) << 10) & @as(u16, if (wide) 0xf000 else 0xf800);
                const lo = ((line >> sh) * @as(u16, if (wide) 128 else 64)) & 0xfff;
                var mask: u16 = if (wide) 0x7f else 0x3f;
                if (d) mask = mask << 1 | 1;
                v.col1 = v.vw(base +% lo +% ((col -% 2) *% 2 & mask));
                v.col2 = v.vw(base +% lo +% ((col -% 1) *% 2 & mask));
                v.voff = line & vmask;
                v.window = true;
                return;
            }
            v.window_edge = col == rc;
            v.window = false;
        }
        var vmax: u16 = 0xff | @as(u16, v.regs[16] & 0x30) << 4;
        if (d) vmax = vmax << 1 | 1;
        const vs = vmax & (v.vlatch[b] +% line);
        v.voff = vs & vmask;
        const size = v.regs[16] & 3;
        const hmask = [4]u16{ 0x1f, 0x3f, 0x1f, 0x7f };
        const vshift = [4]u5{ 6, 7, 16, 8 };
        const base: u16 = if (b == 0) @as(u16, v.regs[2] & 0x38) << 10 else @as(u16, v.regs[4] & 7) << 13;
        const row: u32 = @as(u32, vs >> sh) << vshift[size];
        for (0..2) |i| {
            const hcol = (col -% 2 +% @as(u16, @intCast(i)) -% (v.hs[b] / 8 & 0xfffe)) & hmask[size];
            const w = v.vw(base +% @as(u16, @truncate((row + hcol * 2) & 0x1fff)));
            if (i == 0) v.col1 = w else v.col2 = w;
        }
    }

    // decode 8 pixels of one name table entry into a plane ring buffer
    fn renderMap(v: *Vdp, word: u16, buf: *[32]u8, off: u5) void {
        const d = v.dbl();
        var a: u16 = if (d) (word & 0x3ff) << 6 else (word & 0x7ff) << 5;
        a +%= if (word & 0x1000 != 0) @as(u16, if (d) 60 else 28) -% 4 * v.voff else 4 * v.voff;
        const pp: u8 = @truncate(word >> 9 & 0x70);
        const flip = word & 0x800 != 0;
        for (0..4) |i| {
            const byte = v.vram[a +% @as(u16, @intCast(i))];
            const k: u5 = @intCast(i * 2);
            buf[off +% (if (flip) 7 - k else k)] = pp | byte >> 4;
            buf[off +% (if (flip) 6 - k else k + 1)] = pp | (byte & 15);
        }
    }

    fn compose(v: *Vdp, col: u8) void {
        if (v.state == .preparing) {
            @memset(&v.line, 0);
            if (col == 0) @memset(v.comp[0..border_l], 0) else @memset(v.comp[border_l + @as(usize, col - 2) * 8 ..][0..16], 0);
            return;
        }
        v.renderMap(v.col2, &v.tmp_b, v.off_b +% 8);
        if (col == 0) {
            @memset(v.comp[0..border_l], 0);
        } else {
            const x = @as(usize, col - 2) * 8;
            const sh = v.regs[12] & 8 != 0;
            const bg = v.regs[7] & 0x3f;
            const fa: u5 = @truncate(v.hs[0] & 15);
            const fb: u5 = @truncate(v.hs[1] & 15);
            const masked = x == 0 and v.regs[0] & 0x20 != 0;
            for (0..16) |i| {
                const k: u5 = @intCast(i);
                // the column right after a left window ignores scroll wrap (window bug)
                const a = seen(if (v.window) 4 else 1, if (v.window) v.tmp_a[v.off_a +% k] else if (v.window_edge) v.tmp_a[v.off_a +% ((k -% fa) & 15)] else v.tmp_a[v.off_a -% fa +% k]);
                const b = seen(2, v.tmp_b[v.off_b -% fb +% k]);
                const s = seen(8, v.line[x + i]);
                // sprites are only erased when they are shown, the next line gets those under the blanked column
                if (masked and i < 8) {
                    v.comp[border_l + x + i] = if (sh) 0x40 else 0;
                    continue;
                }
                v.line[x + i] = 0;
                v.comp[border_l + x + i] = if (v.dbg == 0) mix(sh, s, a, b, bg) else v.debugMix(sh, s, a, b, bg);
            }
        }
        v.off_a +%= 16;
        v.off_b +%= 16;
    }

    // a layer hidden by the debugger keeps only its priority bit, which shadows depend on
    fn seen(layer: u8, px: u8) u8 {
        return if (debug.on and debug.hide & layer != 0) px & 0x40 else px;
    }

    // layer priority; with shadow/highlight the result carries 0x40 shadow or 0x80 highlight
    fn mix(sh: bool, s: u8, a: u8, b: u8, bg: u8) u8 {
        var px = bg;
        if (b & 15 != 0) px = b;
        if (a & 15 != 0 and a & 0x40 >= px & 0x40) px = a;
        if (!sh) {
            if (s & 15 != 0 and s & 0x40 >= px & 0x40) px = s;
            return px & 0x3f;
        }
        var in = (a | b) & 0x40;
        if (s & 15 != 0 and s & 0x40 >= px & 0x40) {
            if (s & 0x3f == 0x3e) {
                in += 0x40;
            } else if (s & 0x3f == 0x3f) {
                in = 0;
            } else {
                px = s;
                in = if (s & 15 == 14) 0x40 else in | (s & 0x40);
            }
        }
        return px & 0x3f | @as(u8, if (in == 0x80) 0x80 else if (in == 0) 0x40 else 0);
    }

    // debug register 0x1c: bit 0 blanks the layers, bits 1-2 force bg/sprite/a/b whose colour masks the result
    fn debugMix(v: *const Vdp, sh: bool, s: u8, a: u8, b: u8, bg: u8) u8 {
        const f = v.dbg >> 1 & 3;
        const m = if (f == 0) bg else ([3]u8{ s, a, b })[f - 1] & 0x3f;
        if (v.dbg & 1 != 0 or (s | a | b) & 15 == 0) return m;
        const c = mix(sh, s, a, b, bg);
        return if (f == 0) c else c & (0xc0 | m);
    }

    fn spriteLine(v: *const Vdp) u16 {
        const l = v.vcounter + 1;
        return if (v.dbl()) (l * 2 + @intFromBool(v.field) + 256) & 0x3ff else (l + 128) & 0x1ff;
    }

    fn perLine(v: *const Vdp) u8 {
        return if (v.h40()) 20 else 16;
    }

    // one slot looks for the next line's sprites in two entries of the sat cache
    fn scan(v: *Vdp) void {
        const d = v.dbl();
        const ymask: u16 = if (d) 0x3ff else 0x1ff;
        const line = v.spriteLine();
        for (0..2) |_| {
            if (v.link >= 80) return;
            const c = @as(usize, v.link) * 4;
            const y = (@as(u16, v.sat[c]) << 8 | v.sat[c + 1]) & ymask;
            if (y <= line and line < y + (@as(u16, v.sat[c + 2] & 3) + 1) * @as(u16, if (d) 16 else 8)) {
                if (v.nspr >= v.perLine()) {
                    v.ovf = true;
                    v.link = 0xff;
                    return;
                }
                v.spr[v.nspr] = .{ v.link, v.sat[c + 2] };
                v.nspr += 1;
            }
            v.link = v.sat[c + 3] & 0x7f;
            if (v.link == 0) v.link = 0xff;
        }
    }

    // reads the attributes of the next found sprite, the unused places of the list come out first
    fn attr(v: *Vdp) void {
        v.pop += 1;
        const n = v.pop -| (v.perLine() -| v.nspr);
        if (n == 0 or n > v.nspr) return;
        const e = v.spr[n - 1];
        const d = v.dbl();
        const line = v.spriteLine();
        const ymask: u16 = if (d) 0x3ff else 0x1ff;
        const at = @as(u16, @truncate(v.satBase())) +% @as(u16, if (v.h40()) e[0] else e[0] & 63) * 8 + 4;
        const tile = v.vw(at);
        const height = @as(u16, (e[1] & 3) + 1) * @as(u16, if (d) 16 else 8);
        const c = @as(usize, e[0]) * 4;
        const y = (@as(u16, v.sat[c]) << 8 | v.sat[c + 1]) & ymask;
        const row = (if (tile & 0x1000 != 0) y +% height -% 1 -% line else line -% y) & (ymask >> 4);
        v.attrs[n - 1] = .{
            .x = v.vw(at +% 2) & 0x1ff,
            .base = (if (d) (tile & 0x3ff) << 6 else (tile & 0x7ff) << 5) +% row * 4,
            .step = height * 4,
            .last = e[1] >> 2 & 3,
            .pp = @truncate(tile >> 9 & 0x70),
            .flip = tile & 0x800 != 0,
        };
    }

    // one slot draws one sprite cell into the line buffer
    fn cell(v: *Vdp) void {
        if (v.cur == v.attrs.len) return;
        // reading an entry only clears its x, so sprites left without cells show on the next line
        if (v.cx == 0) {
            v.drawn = v.attrs[v.cur];
            v.attrs[v.cur].x = 0;
        }
        const s = &v.drawn;
        const cx = v.cx;
        v.cx += 1;
        if (cx == s.last) {
            v.cx = 0;
            v.cur += 1;
        }
        // x=0 masks only after a visible sprite, on this line or on a previous one that ran out of cells
        if (s.x == 0) {
            v.masked = v.masked or v.can_mask;
            v.can_mask = false;
            return;
        }
        v.can_mask = true;
        if (v.masked) return;
        const a = s.base +% cx * s.step;
        const w: u16 = if (v.h40()) 320 else 256;
        const x = s.x -% 128 +% @as(u16, if (s.flip) s.last - cx else cx) * 8;
        for (0..8) |i| {
            const byte = v.vram[a +% @as(u16, @intCast(i / 2))];
            const p = if (i & 1 == 0) byte >> 4 else byte & 15;
            const px = x +% @as(u16, @intCast(if (s.flip) 7 - i else i));
            if (px >= w) continue;
            const dst = &v.line[px];
            if (dst.* & 15 == 0) dst.* = p | s.pp else if (p != 0) v.collide = true;
        }
    }
};

const TestBus = struct {
    open_bus: u16 = 0,
    pub fn dmaRead(_: *TestBus, a: u32) u16 {
        return @truncate(a);
    }
};

fn testVdp() *Vdp {
    const S = struct {
        var vdp: Vdp = .{};
    };
    S.vdp = .{};
    S.vdp.init(false);
    S.vdp.regs[1] = 0x54; // display, dma, mode 5
    S.vdp.regs[12] = 0x81; // h40
    S.vdp.regs[15] = 2;
    return &S.vdp;
}

test "hv counter sequence and frame length" {
    const v = testVdp();
    var bus: TestBus = .{};
    var seen: [256]bool = @splat(false);
    var n: usize = 0;
    while (v.hslot != 0 or n == 0) : (n += 1) {
        seen[v.hslot] = true;
        v.slot(&bus);
    }
    try std.testing.expectEqual(210, n);
    try std.testing.expect(seen[0xb6] and !seen[0xb7] and !seen[0xe4] and seen[0xe5]);
    try std.testing.expectEqual(3420, v.cycles);
    const f = v.frame;
    v.run(&bus, 262 * 3420 * 3); // the first partial picture is not counted
    try std.testing.expectEqual(f + 2, v.frame);
}

test "the beam draws a pixel once per frame" {
    var bus: TestBus = .{};
    const v = testVdp();
    // the line counter moves on before the last pixels of a line
    for ([_][2]i16{ .{ 0, 0 }, .{ 319, 100 }, .{ 0, 100 }, .{ 319, 223 } }, [_]u16{ 0x000d, 0x65ad, 0x640d, 0xe0ad }) |pixel, hv| {
        const at = v.beamAt(pixel[0], pixel[1]);
        v.run(&bus, at);
        try std.testing.expectEqual(hv, v.hv(at));
        try std.testing.expectEqual(at + 262 * line_mclk, v.beamAt(pixel[0], pixel[1]));
    }
}

test "68k dma rate per line, active vs blank" {
    const v = testVdp();
    var bus: TestBus = .{};
    v.run(&bus, 3420 * 20); // active display, line 20
    var clock = v.cycles;
    const t0 = clock;
    v.regs[19] = 90; // 90 words = 180 bytes = 10 lines at 18 slots/line
    v.regs[20] = 0;
    v.write(&bus, &clock, 4, 0x4000);
    v.write(&bus, &clock, 4, 0x0080);
    const lines = (clock - t0) / 3420;
    try std.testing.expect(lines >= 9 and lines <= 11);
    v.run(&bus, 3420 * 230); // vblank
    clock = v.cycles;
    const t1 = clock;
    v.regs[19] = 0;
    v.regs[20] = 4; // 1024 words over ~204 slots/line
    v.write(&bus, &clock, 4, 0x4000);
    v.write(&bus, &clock, 4, 0x0080);
    const blank = (clock - t1) / 3420;
    try std.testing.expect(blank >= 9 and blank <= 11);
}

test "fifo full stalls the writer" {
    const v = testVdp();
    var bus: TestBus = .{};
    v.run(&bus, 3420 * 20 + 100);
    var clock = v.cycles;
    v.write(&bus, &clock, 4, 0x4000);
    v.write(&bus, &clock, 4, 0x0000);
    const t0 = clock;
    for (0..4) |_| v.write(&bus, &clock, 0, 0x1234);
    try std.testing.expectEqual(t0, clock);
    try std.testing.expect(v.status(&bus) & 0x100 != 0);
    v.write(&bus, &clock, 0, 0x1234);
    try std.testing.expect(clock > t0 + 16 * 8); // waits for at least two words of byte-wide slots
    v.run(&bus, clock + 3420);
    try std.testing.expectEqual(0x12, v.vram[0]);
    try std.testing.expectEqual(0x34, v.vram[9]);
}

test "a blanked left column keeps its sprite pixels for the next line" {
    const v = testVdp();
    var bus: TestBus = .{};
    v.regs[5] = 0x78;
    // 16 pixels wide on lines 43 to 50, at the left edge
    for ([_]u8{ 0, 128 + 43, 4, 0, 0, 1, 0, 128 }, 0..) |b, i| v.vramByte(@intCast(0xf000 + i), b, .m68k);
    @memset(v.vram[32..96], 0x11);
    v.cram[1] = 0xeee;
    v.updateColor(1);
    while (v.vcounter != 50 or v.row == null or v.hslot != 0) v.slot(&bus);
    v.regs[0] |= 0x20;
    while (v.vcounter != 51 or v.hslot != 0) v.slot(&bus);
    v.regs[0] &= ~@as(u8, 0x20);
    while (v.vcounter != 53) v.slot(&bus);
    const s = v.screen(false);
    for ([_]usize{ 50, 50, 51, 51 }, [_]usize{ 3, 12, 3, 12 }, [_]u32{ 0, 1, 1, 0 }) |y, x, color| try std.testing.expectEqual(v.colors[color], s.pixels[y * s.stride + x]);
}

test "a game can change the video mode between two slots" {
    var bus: TestBus = .{};
    var v = testVdp();
    v.regs[12] = 0x87;
    @memset(v.vram[0..0x2000], 0x10); // flipped tiles
    while (v.vcounter != 5 or v.hslot != 2) v.slot(&bus);
    v.regs[12] = 0x81;
    for (0..3) |_| v.slot(&bus);
    v = testVdp();
    v.regs[1] = 0x5c;
    while (v.vcounter != 300) v.slot(&bus);
    try std.testing.expect(v.beamAt(0, 0) >= v.cycles);
}

test "sprite per-line limit sets overflow" {
    const v = testVdp();
    var bus: TestBus = .{};
    for (0..21) |i| {
        const c = i * 4;
        v.sat[c + 1] = 128 + 50;
        v.sat[c + 3] = @intCast(i + 1);
    }
    v.run(&bus, 3420 * 60);
    try std.testing.expect(v.ovf);
}
