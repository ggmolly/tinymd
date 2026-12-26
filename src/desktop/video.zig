// what the video panels read and control
const std = @import("std");
const app = @import("app.zig");
const c = app.c;
const md = &app.md;
const vdp = &app.md.vdp;
const debug = app.core.debug;
const events = debug.events;
const line_mclk = app.core.vdp.line_mclk;
const orchid = 0xffde59c9;

var canvas: [1024 * 1024]u32 = undefined;
var wanted = false;
var view: events.View = .{};
var load: [512]events.Line = undefined;
var sprites: c.Sprites = undefined;

pub fn update() void {
    events.on = wanted;
    wanted = false;
}

export fn video_state() c.Video {
    const s = vdp.screen(false);
    const top = vdp.border()[0] * (s.height / vdp.activeLines());
    return .{
        .colors = &vdp.colors,
        .levels = &app.core.vdp.level[0],
        .cram = &vdp.cram,
        .vsram = &vdp.vsram,
        .vram = &vdp.vram,
        .regs = &vdp.regs,
        .hide = &debug.hide,
        .wide = vdp.h40(),
        .tall = vdp.dbl(),
        .x = if (app.cfg.borders) 13 else 0,
        .y = if (app.cfg.borders) @intCast(top) else 0,
        .w = @intCast(s.width),
        .h = @intCast(s.height),
    };
}

export fn video_beam() c.Beam {
    var b: c.Beam = .{
        .status = vdp.flags(),
        .hv = vdp.hv(vdp.cycles),
        .line = vdp.vcounter,
        .slot = vdp.hslot,
        .code = vdp.cd,
        .hint_in = vdp.hint_counter,
        .vint = vdp.vint,
        .hint = vdp.hint,
        .xint = vdp.xint,
        .dma = vdp.dma,
        .addr = vdp.address,
        .fifo = vdp.fifo_n,
    };
    for (0..vdp.fifo_n) |i| {
        const e = vdp.fifo[vdp.fifo_r +% @as(u2, @truncate(i))];
        b.word[i] = .{ .addr = e.address, .value = e.value };
    }
    return b;
}

export fn video_color(i: c_int, value: u16) void {
    const a: u16 = @intCast(i * 2);
    vdp.poke(.cram, a, @truncate(value >> 8));
    vdp.poke(.cram, a + 1, @truncate(value));
}

fn image(w: usize, h: usize) c.Image {
    return .{ .px = &canvas, .w = @intCast(w), .h = @intCast(h) };
}

// draws `rows` lines of 8 pixels, `word` is a name table entry whose tile is ignored
fn cell(out: [*]u32, stride: usize, tile: u16, word: u16, rows: u16, clear: u32) void {
    const palette = vdp.colors[word >> 9 & 0x30 ..][0..16];
    for (0..rows) |y| {
        const row: u16 = @intCast(if (word & 0x1000 != 0) rows - 1 - y else y);
        const bits = std.mem.readInt(u32, vdp.vram[tile +% row * 4 & 0xfffc ..][0..4], .big);
        for (0..8) |x| {
            const i: u5 = @intCast(if (word & 0x800 != 0) x else 7 - x);
            const p = bits >> (i * 4) & 15;
            out[y * stride + x] = if (p == 0) clear else palette[p];
        }
    }
}

export fn tiles_draw(cols: c_int, palette: c_int, tall: bool) c.Image {
    const n: usize = @intCast(cols);
    const w = n * 8;
    const word = @as(u16, @intCast(palette)) << 13;
    for (0..2048) |t| {
        const col = if (tall) t / 2 % n else t % n;
        const row = if (tall) t / 2 / n * 2 + t % 2 else t / n;
        cell(canvas[row * 8 * w + col * 8 ..].ptr, w, @intCast(t * 32), word, 8, vdp.colors[word >> 9]);
    }
    return image(w, 2048 / n * 8);
}

export fn plane_state(layer: c_int) c.Plane {
    const p = planeOf(layer);
    return .{ .cols = p.cols, .rows = p.rows, .tile_h = tileRows() };
}

const Plane = struct {
    base: u16,
    cols: u16,
    rows: u16,
    shift: u5, // bytes per row
    size: u16,

    fn addr(p: Plane, col: usize, row: usize) u16 {
        return p.base +% @as(u16, @intCast((row << p.shift) + col * 2 & (p.size - 1)));
    }
};

fn planeOf(layer: c_int) Plane {
    if (layer == c.LAYER_WINDOW) {
        const base = @as(u16, vdp.regs[3]) << 10;
        return if (vdp.h40()) .{ .base = base & 0xf000, .cols = 64, .rows = 32, .shift = 7, .size = 0x1000 } else .{ .base = base & 0xf800, .cols = 32, .rows = 32, .shift = 6, .size = 0x1000 };
    }
    const size = vdp.regs[16] & 3;
    const cols = ([4]u16{ 32, 64, 32, 128 })[size];
    return .{
        .base = if (layer == c.LAYER_A) @as(u16, vdp.regs[2] & 0x38) << 10 else @as(u16, vdp.regs[4] & 7) << 13,
        .cols = cols,
        // a table never holds more than 4096 cells, bigger sizes repeat it
        .rows = @min(4096 / cols, (@as(u16, vdp.regs[16] >> 4 & 3) + 1) * 32),
        .shift = ([4]u5{ 6, 7, 16, 8 })[size],
        .size = 0x2000,
    };
}

fn tileRows() u16 {
    return if (vdp.dbl()) 16 else 8;
}

fn tileAddr(word: u16) u16 {
    return if (vdp.dbl()) (word & 0x3ff) << 6 else (word & 0x7ff) << 5;
}

export fn plane_cell(layer: c_int, col: c_int, row: c_int) c.Cell {
    const a = planeOf(layer).addr(@intCast(col), @intCast(row));
    return .{ .addr = a, .word = vdp.vw(a) };
}

export fn tile_uses(tile: c_int) c.Uses {
    var u: c.Uses = std.mem.zeroes(c.Uses);
    const a: u16 = @intCast(tile * 32);
    const mask: u16 = ~(tileRows() * 4 - 1);
    for (0..3) |l| {
        const p = planeOf(@intCast(l));
        for (0..p.rows) |row| for (0..p.cols) |col| {
            if (tileAddr(vdp.vw(p.addr(col, row))) == a & mask) u.layer[l] += 1;
        };
    }
    readSprites();
    for (sprites.list[0..@intCast(sprites.n)]) |s| {
        const first = tileAddr(s.word);
        if (a -% first < @as(u16, s.w) * s.h * tileRows() * 4) u.sprites += 1;
    }
    return u;
}

// marks the pixels of a plane the picture shows, with the scroll and window rules of Vdp.fetch
fn markSeen(layer: c_int, seen: []bool, w: usize, h: usize) void {
    const tall = @intFromBool(vdp.dbl());
    const b: u16 = if (layer == c.LAYER_B) 1 else 0;
    const width: u16 = if (vdp.h40()) 320 else 256;
    const table = @as(u16, vdp.regs[13] & 0x3f) << 10;
    const mask = ([4]u16{ 0, 7, 0xf8, 0xff })[vdp.regs[11] & 3];
    const by_column = vdp.regs[11] & 4 != 0;
    // the column left of the first one, only seen while the plane is scrolled by a part of a column
    const edge = if (!by_column) vdp.vsram[b] else if (vdp.h40()) vdp.vsram[38] & vdp.vsram[39] else 0;
    for (0..vdp.activeLines() << tall) |line| {
        const hs = vdp.vw(table +% (@as(u16, @intCast(line >> tall)) & mask) * 4 +% b * 2);
        for (0..width) |x| {
            const inside = inWindow(@intCast(x / 16), @intCast(line >> tall >> 3));
            var px = x;
            var py = line;
            if (layer == c.LAYER_WINDOW) {
                if (!inside) continue;
            } else {
                if (layer == c.LAYER_A and inside) continue;
                const fine = hs & 15;
                const vs = if (x < fine) edge else if (by_column) vdp.vsram[(x - fine) / 16 * 2 + b] else vdp.vsram[b];
                px = x -% hs;
                py = line + vs;
            }
            seen[py % h * w + px % w] = true;
        }
    }
}

fn inWindow(col: u8, row: u8) bool {
    const wh = vdp.regs[17];
    const wv = vdp.regs[18];
    return (col >= wh & 0x1f) == (wh & 0x80 != 0) or (row >= wv & 0x1f) == (wv & 0x80 != 0);
}

export fn plane_draw(layer: c_int, priority: bool) c.Image {
    const S = struct {
        var seen: [1024 * 1024]bool = undefined;
    };
    const p = planeOf(layer);
    const rows = tileRows();
    const w = @as(usize, p.cols) * 8;
    const h = @as(usize, p.rows) * rows;
    const seen = S.seen[0 .. w * h];
    @memset(seen, false);
    markSeen(layer, seen, w, h);
    const clear = vdp.colors[vdp.regs[7] & 0x3f];
    for (0..p.rows) |row| for (0..p.cols) |col| {
        const word = vdp.vw(p.addr(col, row));
        const at = row * rows * w + col * 8;
        cell(canvas[at..].ptr, w, tileAddr(word), word, rows, clear);
        if (priority and word & 0x8000 != 0) for (0..rows) |y| for (canvas[at + y * w ..][0..8]) |*o| {
            o.* = half(o.*) + half(orchid) | 0xff000000;
        };
    };
    for (0..h) |y| for (0..w) |x| {
        const i = y * w + x;
        if (!seen[i]) {
            canvas[i] = half(half(canvas[i])) | 0xff000000;
        } else if (!seen[y * w + (x + 1) % w] or !seen[y * w + (x + w - 1) % w] or !seen[(y + 1) % h * w + x] or !seen[(y + h - 1) % h * w + x]) canvas[i] = orchid;
    };
    return image(w, h);
}

fn half(color: u32) u32 {
    return color >> 1 & 0x7f7f7f;
}

export fn sprites_read() *const c.Sprites {
    readSprites();
    return &sprites;
}

// walks the list like the vdp: links and heights from its cache, the rest from vram
fn readSprites() void {
    const wide = vdp.h40();
    const tall = vdp.dbl();
    const rows = tileRows();
    const total: u8 = if (wide) 80 else 64;
    sprites.n = 0;
    sprites.lines = @as(c_int, vdp.activeLines()) << @intFromBool(tall);
    sprites.max_sprites = if (wide) 20 else 16;
    sprites.max_pixels = if (wide) 320 else 256;
    @memset(&sprites.line, std.mem.zeroes(c.SpriteLine));
    var i: u8 = 0;
    for (sprites.list[0..total]) |*s| {
        const e = vdp.sat[@as(usize, i) * 4 ..][0..4];
        const table = @as(u16, @truncate(vdp.satBase())) +% @as(u16, if (wide) i else i & 63) * 8;
        const y: i16 = @intCast((@as(u16, e[0]) << 8 | e[1]) & @as(u16, if (tall) 0x3ff else 0x1ff));
        s.* = .{
            .index = i,
            .link = e[3] & 0x7f,
            .w = (e[2] >> 2 & 3) + 1,
            .h = (e[2] & 3) + 1,
            .word = vdp.vw(table +% 4),
            .x = @as(i16, @intCast(vdp.vw(table +% 6) & 0x1ff)) - 128,
            .y = y - @as(i16, if (tall) 256 else 128),
        };
        sprites.n += 1;
        for (0..s.h * rows) |k| {
            const line = @as(i32, s.y) + @as(i32, @intCast(k));
            if (line < 0 or line >= sprites.lines) continue;
            sprites.line[@intCast(line)].sprites += 1;
            sprites.line[@intCast(line)].pixels += @as(u16, s.w) * 8;
        }
        i = s.link;
        if (i == 0 or i >= 80) break;
    }
}

export fn sprites_draw() c.Image {
    const w = 320;
    const rows = tileRows();
    @memset(canvas[0 .. w * 512], 0);
    for (sprites.list[0..@intCast(sprites.n)], 0..) |s, i| for (0..s.w) |x| for (0..s.h) |y| {
        const col = if (s.word & 0x800 != 0) s.w - 1 - x else x;
        const row = if (s.word & 0x1000 != 0) s.h - 1 - y else y;
        const tile = tileAddr(s.word) +% @as(u16, @intCast(x * s.h + y)) * rows * 4;
        cell(canvas[(i / 10 * 64 + row * rows) * w + i % 10 * 32 + col * 8 ..].ptr, w, tile, s.word, rows, 0);
    };
    return image(w, 512);
}

comptime {
    for (.{ .{ c.Record, events.Record }, .{ c.Dma, events.Dma }, .{ c.LineLoad, events.Line } }) |t| {
        std.debug.assert(@sizeOf(t[0]) == @sizeOf(t[1]));
    }
    std.debug.assert(@backingInt(debug.Event.z80_reset) == c.EVENT_Z80_RESET);
}

export fn events_read() c.Events {
    wanted = true;
    view = events.view(app.shell.paused);
    view.load(load[0..view.lines]);
    const pixel: c_int = if (vdp.h40()) 8 else 10;
    // the picture starts 13 border pixels after slot 6
    const left = (6 * 2 + 13) * pixel;
    return .{
        .lines = view.lines,
        .active = view.active,
        .n = @intCast(view.parts[0].len + view.parts[1].len),
        .dmas = @intCast(view.dmas[0].len + view.dmas[1].len),
        .beam = if (view.beam) |b| @intCast(b) else -1,
        .left = left,
        .right = left + pixel * @as(c_int, if (vdp.h40()) 320 else 256),
        .load = @ptrCast(&load),
    };
}

// what comes in long runs, drawn under the rest
fn bulk(kind: debug.Event) bool {
    return switch (kind) {
        .vram, .cram, .vsram, .status, .hv => true,
        else => false,
    };
}

// a row per line: `w` pixels of time, then `bars` pixels for how full the line is
export fn events_draw(colors: [*]const u32, kinds: u32, w_: c_int, bars_: c_int) c.Image {
    const w: usize = @intCast(w_);
    const bars: usize = @intCast(bars_);
    const stride = w + bars;
    const px = canvas[0 .. stride * view.lines];
    @memset(px, 0);
    const blank = @as(u32, view.lines - view.active) * line_mclk;
    if (kinds >> c.EVENT_OFF & 1 != 0) {
        var it = view.spans();
        while (it.next()) |s| if (!s.show and s.to > blank) span(px, stride, w, @max(s.from, blank), s.to, colors[c.EVENT_OFF]);
    }
    for (view.dmas) |list| for (list) |d| {
        const kind = @backingInt(d.start.kind);
        const t = d.start.time();
        if (kinds >> @intCast(kind) & 1 != 0) span(px, stride, w, t, t + d.time, colors[kind] & 0xffffff | 0x60000000);
    };
    for ([_]bool{ true, false }) |pass| for (view.parts) |list| for (list) |r| {
        const kind = @backingInt(r.kind);
        if (bulk(r.kind) != pass or kinds >> @intCast(kind) & 1 == 0) continue;
        const at = r.time() % line_mclk;
        const from = at * w / line_mclk;
        const to = @max(from + @as(usize, if (pass) 1 else 3), (at + 16) * w / line_mclk);
        @memset(px[r.line * stride + from ..][0 .. @min(to, w) - from], colors[kind]);
    };
    for (load[0..view.lines], 0..) |l, y| {
        const room = bars - bars / 6;
        const row = px[y * stride + stride - room ..][0..room];
        @memset(row, 0x20ffffff);
        const n = @min(room, @as(usize, l.used) * room / @max(l.room, 1));
        @memset(row[0..n], if (l.used + 1 >= l.room) 0xff4a9cff else 0xffc8b496);
    }
    return image(stride, view.lines);
}

// colours the time from one mclk of the frame to another
fn span(px: []u32, stride: usize, w: usize, from: u32, to: u32, color: u32) void {
    const end = @min(to, @as(u32, view.lines) * line_mclk);
    var t = from;
    while (t < end) {
        const line = t / line_mclk;
        const stop = @min(end, (line + 1) * line_mclk);
        const row = px[line * stride ..][0..w];
        @memset(row[(t - line * line_mclk) * w / line_mclk .. (stop - line * line_mclk) * w / line_mclk], color);
        t = stop;
    }
}

// the event closest to a place of the map, single events before runs of writes
export fn events_find(kinds: u32, line: c_int, at: c_int, rows: c_int, reach: c_int) ?*const c.Record {
    var best: ?*const events.Record = null;
    var score: u32 = std.math.maxInt(u32);
    for (view.parts) |list| for (list) |*r| {
        const off = @abs(@as(i32, r.line) - line);
        if (off > rows or kinds >> @intCast(@backingInt(r.kind)) & 1 == 0) continue;
        const d = @abs(@as(i32, @intCast(r.time() % line_mclk)) + 8 - at);
        const s = off * line_mclk + if (bulk(r.kind)) d + line_mclk / 2 else d;
        if (d <= @as(u32, @intCast(reach)) and s <= score) {
            best = r;
            score = s;
        }
    };
    return @ptrCast(best);
}

export fn events_dma(i: c_int) ?*const c.Dma {
    return @ptrCast(view.dma(@intCast(i)));
}
