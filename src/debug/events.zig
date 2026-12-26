// everything that reached the vdp and the sound chips during a frame, with its line and slot
const std = @import("std");
const debug = @import("../debug.zig");
const vdp = @import("../vdp.zig");
const Vdp = vdp.Vdp;
const line_mclk = vdp.line_mclk;

pub const Record = extern struct {
    kind: debug.Event,
    by: debug.Source, // who wrote it: a cpu, or a dma the 68000 started
    wide: bool, // h40
    slot: u8,
    line: u16, // from the start of the vertical blank
    value: u16,
    addr: u32,
    pc: u32, // the instruction that asked for it

    // mclk since the start of the frame
    pub fn time(r: Record) u32 {
        return @as(u32, r.line) * line_mclk + vdp.pos[@intFromBool(r.wide)][r.slot];
    }
};

pub const Dma = extern struct {
    start: Record, // addr is the destination
    src: u32,
    len: u32, // words from the 68000, bytes for a fill or a copy
    target: debug.Space,
    time: u32 = 0, // in mclk, 0 until it ends
    best: u32 = 0, // what the same transfer takes in the vertical blank

    fn ideal(d: Dma) u32 {
        const slots = if (d.start.kind == .copy or (d.start.kind == .dma and d.target == .vram)) d.len * 2 else d.len;
        return @intCast(@as(u64, slots) * line_mclk / rate(d.start.wide, false));
    }
};

pub const Line = extern struct {
    used: u16, // slots that carried a write
    room: u16, // slots the line has for them
    bytes: u16,
    off: bool, // the display was off in a part of the picture
};

// a display setting that lasts from one time of the frame to another
pub const Span = struct { from: u32, to: u32, wide: bool, show: bool };

const Frame = struct {
    regs: [24]u8, // at its start
    lines: u16,
    active: u16,
    n: usize,
    n_dma: usize,
    list: [100_000]Record,
    dmas: [1024]Dma,
};

// set by the host while a panel shows the events
pub var on = false;

var frames: [2]Frame = undefined;
var cur: u1 = 0;
var full = [2]bool{ false, false }; // the frame was recorded, the current one from its start
var start: u64 = 0;
var open: ?*Dma = null;
var open_at: u64 = 0;
// who wrote each word of the vdp fifo
var writers: [4]struct { pc: u32, by: debug.Source } = undefined;

pub fn wants() debug.Want {
    if (!on) full = @splat(false);
    return .{ .events = on, .exec = on, .z80 = on };
}

// writes the vdp accepts per line
fn rate(wide: bool, show: bool) u32 {
    return if (show) (if (wide) 18 else 16) else if (wide) 204 else 166;
}

fn pcNow() u32 {
    return if (debug.pc.in_z80) debug.pc.z80 else debug.pc.m68k & 0xffffff;
}

pub fn queued() void {
    const v = &debug.md.vdp;
    writers[v.fifo_r +% @as(u2, @truncate(v.fifo_n))] = .{
        .pc = pcNow(),
        .by = if (debug.pc.in_z80) .z80 else .m68k,
    };
}

pub fn add(kind: debug.Event, addr: u32, value: u32) void {
    const v = &debug.md.vdp;
    if (kind == .dma_end) {
        if (open) |d| d.time = @intCast(v.cycles -% open_at);
        open = null;
        return;
    }
    // the second test is for save states and modes that skip the blank
    if (kind == .vint or v.cycles -% start > 520 * line_mclk) begin(v, kind == .vint);
    const f = &frames[cur];
    if (!full[cur] or f.n == f.list.len) return;
    var r: Record = .{
        .kind = kind,
        .by = if (debug.pc.in_z80) .z80 else .m68k,
        .wide = v.h40(),
        .slot = v.hslot,
        .line = lineOf(v),
        .value = @truncate(value),
        .addr = addr,
        .pc = pcNow(),
    };
    switch (kind) {
        // the vdp runs late, so only the clock of the cpu tells when these happened
        .ym, .psg, .busreq, .z80_reset, .iack => {
            const now = if (debug.pc.in_z80) debug.md.sub.clock else debug.md.clock;
            moveTo(&r, @as(i64, r.time()) + @as(i64, @bitCast(now -% v.cycles)));
            if (r.line >= f.lines) return;
        },
        .vram, .cram, .vsram => if (v.fifo_n == 0) {
            r.by = .vdp;
            if (open) |d| r.pc = d.start.pc;
        } else {
            const w = writers[v.fifo_r];
            r.pc = w.pc;
            r.by = if (v.fifo[v.fifo_r].cd & 0x20 == 0) w.by else if (v.regs[23] >> 6 == 2) .vdp else .dma;
        },
        .dma, .fill, .copy => if (f.n_dma < f.dmas.len) {
            const src = @as(u32, v.regs[22]) << 8 | v.regs[21];
            open = &f.dmas[f.n_dma];
            open_at = v.cycles;
            open.?.* = .{
                .start = r,
                .src = if (kind == .dma) (@as(u32, v.regs[23] & 0x7f) << 16 | src) << 1 else src,
                .len = if (value == 0) 0x10000 else value,
                .target = switch (v.cd & 0xf) {
                    3 => .cram,
                    5 => .vsram,
                    else => .vram,
                },
            };
            open.?.best = open.?.ideal();
            f.n_dma += 1;
        },
        else => {},
    }
    f.list[f.n] = r;
    f.n += 1;
}

fn begin(v: *const Vdp, whole: bool) void {
    cur ^= 1;
    full[cur] = whole;
    start = v.cycles;
    const f = &frames[cur];
    f.regs = v.regs;
    f.active = v.activeLines();
    f.lines = linesOf(v);
    f.n = 0;
    f.n_dma = 0;
}

fn linesOf(v: *const Vdp) u16 {
    const j = v.jump();
    return j[0] + ((512 - j[1]) & 511);
}

// the line the beam is on, from the start of the vertical blank
fn lineOf(v: *const Vdp) u16 {
    const j = v.jump();
    const lines = linesOf(v);
    const l = if (j[1] != 0 and v.vcounter >= j[1]) v.vcounter - j[1] + j[0] else v.vcounter;
    // the counter moves on before the horizontal blank
    const early = @intFromBool(v.hslot >= @as(u8, if (v.h40()) 165 else 133));
    return (l + 2 * lines - v.activeLines() - early) % lines;
}

fn moveTo(r: *Record, time: i64) void {
    const t: u32 = @intCast(@max(time, 0));
    r.line = @intCast(t / line_mclk);
    r.slot = slotAt(r.wide, t % line_mclk);
}

// the slot that runs `at` mclk after the start of a line
pub fn slotAt(wide: bool, at: u32) u8 {
    const p = &vdp.pos[@intFromBool(wide)];
    var best: u8 = 0;
    for (p, 0..) |x, h| if (x <= at and x > p[best]) {
        best = @intCast(h);
    };
    return best;
}

// the last complete frame, or what a paused game drew of the current one over it
pub const View = struct {
    parts: [2][]const Record = .{ &.{}, &.{} },
    dmas: [2][]const Dma = .{ &.{}, &.{} },
    regs: [24]u8 = @splat(0),
    lines: u16 = 262,
    active: u16 = 224,
    beam: ?u32 = null,

    pub fn dma(v: *const View, i: usize) ?*const Dma {
        const n = v.dmas[0].len;
        return if (i < n) &v.dmas[0][i] else if (i - n < v.dmas[1].len) &v.dmas[1][i - n] else null;
    }

    pub fn spans(v: *const View) Spans {
        return .{ .view = v, .regs = .{ v.regs[1], v.regs[12] } };
    }

    pub fn load(v: *const View, out: []Line) void {
        @memset(out, .{ .used = 0, .room = 0, .bytes = 0, .off = false });
        const blank = v.lines - v.active;
        var part: u32 = 0; // room of the current line, in slots * mclk
        var it = v.spans();
        while (it.next()) |s| {
            var t = s.from;
            while (t < s.to) {
                const line = t / line_mclk;
                const end = @min(s.to, (line + 1) * line_mclk);
                const picture = line >= blank;
                // sprites of the first line are read during the line before it
                part += (end - t) * rate(s.wide, s.show and line + 1 >= blank);
                if (picture and !s.show) out[line].off = true;
                if (end % line_mclk == 0) {
                    out[line].room = @intCast((part + line_mclk / 2) / line_mclk);
                    part = 0;
                }
                t = end;
            }
        }
        for (v.parts) |list| for (list) |r| switch (r.kind) {
            .vram, .cram, .vsram => {
                out[r.line].used += 1;
                out[r.line].bytes += if (r.kind == .vram) 1 else 2;
            },
            else => {},
        };
    }
};

pub const Spans = struct {
    view: *const View,
    regs: [2]u8, // display enable, width
    part: u8 = 0,
    i: usize = 0,
    at: u32 = 0,

    pub fn next(it: *Spans) ?Span {
        const end = @as(u32, it.view.lines) * line_mclk;
        while (it.at < end) {
            var s: Span = .{ .from = it.at, .to = end, .show = it.regs[0] & 0x40 != 0, .wide = it.regs[1] & 1 != 0 };
            search: while (it.part < 2) : ({
                it.part += 1;
                it.i = 0;
            }) for (it.view.parts[it.part][it.i..]) |r| {
                it.i += 1;
                if (r.kind != .reg or (r.addr != 1 and r.addr != 12)) continue;
                it.regs[if (r.addr == 1) 0 else 1] = @truncate(r.value);
                s.to = @max(s.from, r.time());
                break :search;
            };
            it.at = s.to;
            if (s.to > s.from) return s;
        }
        return null;
    }
};

pub fn view(paused: bool) View {
    const f = &frames[cur];
    const last = &frames[cur ^ 1];
    const d = &debug.md.vdp;
    var v: View = .{ .regs = d.regs, .lines = linesOf(d), .active = d.activeLines() };
    if (full[cur ^ 1]) {
        v = .{ .parts = .{ last.list[0..last.n], &.{} }, .dmas = .{ last.dmas[0..last.n_dma], &.{} }, .regs = last.regs, .lines = last.lines, .active = last.active };
    }
    if (!paused or !full[cur]) return v;
    const beam = @as(u32, lineOf(d)) * line_mclk + vdp.pos[@intFromBool(d.h40())][d.hslot];
    return .{
        .parts = .{ f.list[0..f.n], after(Record, v.parts[0], beam) },
        .dmas = .{ f.dmas[0..f.n_dma], after(Dma, v.dmas[0], beam) },
        .regs = f.regs,
        .lines = f.lines,
        .active = f.active,
        .beam = beam,
    };
}

fn after(comptime T: type, list: []const T, beam: u32) []const T {
    for (list, 0..) |e, i| if ((if (T == Dma) e.start else e).time() > beam) return list[i..];
    return &.{};
}

test "a small game leaves its events at the right line and slot" {
    const Md = @import("../md.zig").Md;
    const S = struct {
        var md: Md = undefined;
        var rom: [0x400]u8 = @splat(0);
        var lines: [313]Line = undefined;
    };
    const code = [_]u16{
        0x41f9, 0x00c0, 0x0004, // lea $c00004,a0
        0x30bc, 0x8154, // move.w #$8154,(a0) display and dma on
        0x30bc, 0x8c81, // h40
        0x30bc, 0x8f02, // auto increment 2
        0x3010, 0x0800, 0x0003, 0x67f8, // 212: wait for the vertical blank
        0x7228, 0x51c9, 0xfffe, // the flag rises a little before the blank
        0x30bc, 0x9340, 0x30bc, 0x9400, // 64 words
        0x30bc, 0x9500, 0x30bc, 0x9601, 0x30bc, 0x9700, // from $200
        0x30bc, 0x4000, 0x30bc, 0x0080, // 234: vram dma to 0
        0x30bc, 0xc000, 0x30bc, 0x0000, // cram 0
        0x317c, 0x0eee, 0xfffc, // 244: move.w #$eee,-4(a0)
        0x3010, 0x0800, 0x0003, 0x66f8, // 24a: wait for the picture
        0x60be, // bra.s 212
    };
    std.mem.writeInt(u32, S.rom[0..4], 0xfffffe, .big);
    std.mem.writeInt(u32, S.rom[4..8], 0x200, .big);
    for (code, 0..) |w, i| std.mem.writeInt(u16, S.rom[0x200 + i * 2 ..][0..2], w, .big);
    S.md.init(&S.rom, .{ .region = .us });
    debug.md = &S.md;
    on = true;
    debug.update();
    defer {
        on = false;
        debug.update();
    }
    for (0..5) |_| S.md.runFrame();
    const v = view(false);
    try std.testing.expectEqual(262, v.lines);
    const list = v.parts[0];
    try std.testing.expectEqual(debug.Event.vint, list[0].kind);
    try std.testing.expectEqual(0, list[0].time());

    // the transfer: 128 bytes from the rom, at the start of the blank
    try std.testing.expectEqual(1, v.dmas[0].len);
    const d = v.dmas[0][0];
    try std.testing.expectEqual(0x200, d.src);
    try std.testing.expectEqual(64, d.len);
    try std.testing.expectEqual(0x238, d.start.pc);
    try std.testing.expectEqual(debug.Space.vram, d.target);
    try std.testing.expectEqual(128 * 3420 / 204, d.best);
    try std.testing.expect(d.time >= d.best - 200 and d.time < d.best + 400);

    var bytes: u32 = 0;
    var cram: ?Record = null;
    for (list) |r| switch (r.kind) {
        .vram => {
            try std.testing.expectEqual(debug.Source.dma, r.by);
            try std.testing.expectEqual(0x238, r.pc);
            bytes += 1;
        },
        .cram => cram = r,
        else => {},
    };
    try std.testing.expectEqual(128, bytes);
    // the write waits in the fifo, its instruction is remembered
    try std.testing.expectEqual(0x244, cram.?.pc);
    try std.testing.expectEqual(debug.Source.m68k, cram.?.by);
    try std.testing.expectEqual(0xeee, cram.?.value);

    v.load(S.lines[0..v.lines]);
    try std.testing.expectEqual(204, S.lines[5].room);
    try std.testing.expectEqual(18, S.lines[100].room); // sega manual: 18 bytes per line in h40
    try std.testing.expectEqual(0, S.lines[100].used);
    var used: u32 = 0;
    var sent: u32 = 0;
    for (S.lines[0..v.lines]) |l| {
        try std.testing.expect(!l.off);
        used += l.used;
        sent += l.bytes;
    }
    try std.testing.expectEqual(129, used);
    try std.testing.expectEqual(130, sent);

    // paused in the bottom border: the new blank covers the start of the old frame
    const p = view(true);
    try std.testing.expectEqual(7, p.beam.? / line_mclk);
    try std.testing.expect(p.parts[1].len > 0 and p.parts[1][0].time() > p.beam.?);
}

test "slots and spans" {
    // hcounter 230 to 246 are the longer slots of the h40 sync
    try std.testing.expectEqual(0, slotAt(true, 15));
    try std.testing.expectEqual(1, slotAt(true, 16));
    try std.testing.expectEqual(182, slotAt(true, 182 * 16 + 15));
    try std.testing.expectEqual(229, slotAt(true, 183 * 16));
    try std.testing.expectEqual(255, slotAt(true, 3419));
    try std.testing.expectEqual(147, slotAt(false, 147 * 20));
    try std.testing.expectEqual(233, slotAt(false, 148 * 20));

    // display off for exactly one line of the picture
    const off = Record{ .kind = .reg, .by = .m68k, .wide = true, .slot = 0, .line = 100, .value = 0x14, .addr = 1, .pc = 0 };
    var back = off;
    back.line = 101;
    back.value = 0x54;
    var v: View = .{ .parts = .{ &.{ off, back }, &.{} } };
    v.regs[1] = 0x54;
    v.regs[12] = 0x81;
    var lines: [262]Line = undefined;
    v.load(&lines);
    try std.testing.expectEqual(18, lines[99].room);
    try std.testing.expectEqual(204, lines[100].room);
    try std.testing.expect(lines[100].off and !lines[99].off and !lines[101].off);
    try std.testing.expectEqual(18, lines[101].room);
}
