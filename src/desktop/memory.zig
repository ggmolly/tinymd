// what the memory panels read and change
const std = @import("std");
const app = @import("app.zig");
const search = @import("search.zig");
const c = app.c;
const md = &app.md;
const debug = app.core.debug;
const origin = debug.origin;

var game: ?[*]u8 = null;
var last_clock: u64 = 0;

// called before each frame of the interface
pub fn update() void {
    const rom = app.rom orelse return;
    if (rom.ptr != game) {
        // what was frozen, edited or searched belongs to the other game
        for (list()) |*w| w.frozen = false;
        edits_n = 0;
        search_start();
        game = rom.ptr;
    }
    // the clock goes back with a restart, a rewind or an older state, and past writes with it
    if (origin.on != app.cfg.memory.origin or md.clock < last_clock) origin.clear();
    origin.on = app.cfg.memory.origin;
    last_clock = md.clock;
}

// called after each frame of the game
pub fn frame() void {
    for (list()) |*w| if (w.frozen) if (watchPlace(w)) |a| {
        _ = store(w.mem, a, w.size, w.value);
    };
}

// a memory holds the addresses base to base + size - 1
export fn mem_area(mem: c_int) c.Area {
    const m68k = c.SPACE_M68K;
    return switch (mem) {
        c.MEM_RAM => .{ .base = 0xff0000, .size = 0x10000, .space = m68k },
        c.MEM_ROM => .{ .base = 0, .size = @intCast(md.rom.len), .space = m68k },
        c.MEM_SAVE => if (md.eeprom.size != 0)
            .{ .base = 0, .size = md.eeprom.size, .space = -1 }
        else
            .{ .base = md.sram_start & 0xff0000, .size = @intCast(md.saveRam().len), .space = m68k },
        c.MEM_Z80 => .{ .base = 0, .size = md.sub.ram.len, .space = c.SPACE_Z80 },
        c.MEM_VRAM => .{ .base = 0, .size = md.vdp.vram.len, .space = c.SPACE_VRAM },
        c.MEM_CRAM => .{ .base = 0, .size = @sizeOf(@TypeOf(md.vdp.cram)), .space = c.SPACE_CRAM },
        c.MEM_VSRAM => .{ .base = 0, .size = @sizeOf(@TypeOf(md.vdp.vsram)), .space = c.SPACE_VSRAM },
        else => .{ .base = 0, .size = 0x1000000, .space = m68k },
    };
}

fn byteAt(mem: c_int, addr: u32) ?*u8 {
    const area = mem_area(mem);
    const i = addr -% area.base;
    if (i >= area.size) return null;
    return switch (mem) {
        c.MEM_RAM => &md.ram[i],
        c.MEM_ROM => &app.rom.?[i],
        c.MEM_SAVE => &md.sram[i],
        c.MEM_Z80 => &md.sub.ram[i],
        c.MEM_VRAM => &md.vdp.vram[i],
        // words in the byte order of the pc, which is little endian
        c.MEM_CRAM => &std.mem.asBytes(&md.vdp.cram)[i ^ 1],
        c.MEM_VSRAM => &std.mem.asBytes(&md.vdp.vsram)[i ^ 1],
        else => md.byteAt(i),
    };
}

// -1 where there is nothing to read
export fn mem_peek(mem: c_int, addr: u32) c_int {
    return if (byteAt(mem, addr)) |p| p.* else -1;
}

pub fn poke(mem: c_int, addr: u32, v: u8) bool {
    const p = byteAt(mem, addr) orelse return false;
    switch (mem) {
        c.MEM_VRAM, c.MEM_CRAM, c.MEM_VSRAM => md.vdp.poke(@fromBackingInt(@intCast(mem_area(mem).space)), @intCast(addr), v),
        else => p.* = v,
    }
    if (@intFromPtr(p) -% @intFromPtr(&md.sram) < md.sram.len) md.sram_dirty = true;
    return true;
}

// a value in the byte order of the processor that owns the memory
export fn mem_load(mem: c_int, addr: u32, size: u8, out: *u32) bool {
    var bytes: [4]u8 = undefined;
    for (bytes[0..size], 0..) |*b, i| b.* = (byteAt(mem, addr +% @as(u32, @intCast(i))) orelse return false).*;
    out.* = search.join(bytes[0..size], mem == c.MEM_Z80);
    return true;
}

fn store(mem: c_int, addr: u32, size: u8, v: u32) bool {
    for (0..size) |i| {
        const byte = if (mem == c.MEM_Z80) i else size - 1 - i;
        if (!poke(mem, addr +% @as(u32, @intCast(i)), @truncate(v >> @intCast(8 * byte)))) return false;
    }
    return true;
}

// edits made by hand, the oldest ones are forgotten
var edits: [256]struct { mem: c_int, addr: u32, old: u8 } = undefined;
var edits_n: usize = 0;
var edits_end: u8 = 0;

// `again` goes on with the byte of the last edit, one undo takes both back
export fn mem_edit(mem: c_int, addr: u32, v: u8, again: bool) bool {
    const old = (byteAt(mem, addr) orelse return false).*;
    if (!again) {
        edits[edits_end] = .{ .mem = mem, .addr = addr, .old = old };
        edits_end +%= 1;
        edits_n = @min(edits_n + 1, edits.len);
    }
    return poke(mem, addr, v);
}

export fn mem_undo(mem: *c_int, addr: *u32) bool {
    if (edits_n == 0) return false;
    edits_n -= 1;
    edits_end -%= 1;
    const e = edits[edits_end];
    mem.* = e.mem;
    addr.* = e.addr;
    return poke(e.mem, e.addr, e.old);
}

// the memory panel shows ram on its own and everything else of the 68000 as one bus
export fn mem_place(space: c_int, addr: u32, mem: *c_int) u32 {
    const a = addr & 0xffffff;
    mem.* = switch (space) {
        c.SPACE_M68K => if (a >= 0xe00000) c.MEM_RAM else c.MEM_BUS,
        c.SPACE_Z80 => if (a < 0x4000) c.MEM_Z80 else c.MEM_BUS,
        c.SPACE_CRAM => c.MEM_CRAM,
        c.SPACE_VSRAM => c.MEM_VSRAM,
        else => c.MEM_VRAM,
    };
    return switch (mem.*) {
        c.MEM_RAM => a | 0xff0000,
        c.MEM_Z80 => a & 0x1fff,
        // the upper half of the z80 space is a window on the 68000 bus
        c.MEM_BUS => if (space == c.SPACE_M68K) a else if (a >= 0x8000) md.sub.bank | (a & 0x7fff) else 0xa00000 | a,
        else => a,
    };
}

export fn mem_origin(mem: c_int, addr: u32) c.Origin {
    const space = mem_area(mem).space;
    if (space >= 0 and mem != c.MEM_ROM and mem != c.MEM_SAVE) {
        const o = origin.at(@fromBackingInt(@intCast(space)), addr);
        if (o.value == mem_peek(mem, addr)) return .{ .by = @backingInt(o.by), .pc = o.pc, .src = o.src };
    }
    return .{ .by = c.BY_NONE, .pc = 0, .src = 0 };
}

// "12", "-3", "$ff", "%101" as the panels print them, or any expression
export fn mem_number(text: [*:0]const u8, out: *u32) bool {
    const s = std.mem.trim(u8, std.mem.span(text), " ");
    if (s.len == 0) return false;
    const base: u8 = switch (s[0]) {
        '$' => 16,
        '%' => 2,
        else => 10,
    };
    const v = std.fmt.parseInt(i64, if (base == 10) s else s[1..], base) catch {
        out.* = debug.expr.eval(s) orelse return false;
        return true;
    };
    out.* = std.math.cast(u32, v) orelse @bitCast(std.math.cast(i32, v) orelse return false);
    return true;
}

// an address typed for a memory, as a place inside it
export fn mem_address(mem: c_int, text: [*:0]const u8, out: *u32) bool {
    var a: u32 = undefined;
    if (!mem_number(text, &a)) return false;
    const area = mem_area(mem);
    if (area.space == c.SPACE_M68K) a &= 0xffffff;
    if (mem == c.MEM_RAM and a >= 0xe00000) a |= 0xff0000;
    if (a < area.base) a += area.base;
    out.* = a;
    return a - area.base < area.size;
}

export fn mem_print(out: [*]u8, len: usize, v: u32, size: u8, format: u8) void {
    const digits = @as(usize, size) * 2;
    _ = switch (format) {
        c.AS_HEX => app.printZ(out[0..len], "${[v]X:0>[n]}", .{ .v = v, .n = digits }),
        c.AS_BINARY => app.printZ(out[0..len], "%{[v]b:0>[n]}", .{ .v = v, .n = digits * 4 }),
        else => app.printZ(out[0..len], "{d}", .{search.number(v, size, format == c.AS_SIGNED)}),
    } catch {};
}

// search of a value

fn snapshot() *const search.Memory {
    const S = struct {
        var mem: search.Memory = undefined;
    };
    S.mem[0..search.ram_len].* = md.ram;
    S.mem[search.ram_len..].* = md.sub.ram;
    return &S.mem;
}

export fn search_start() void {
    search.start(snapshot());
}

export fn search_filter(want: u8, value: ?*const u32, size: u8, signed: bool) void {
    search.filter(snapshot(), .{ .want = @fromBackingInt(want), .value = if (value) |v| v.* else null, .size = size, .signed = signed });
}

export fn search_undoable() bool {
    return search.undoable;
}

export fn search_undo() void {
    search.undo();
}

export fn search_count() c_int {
    return @intCast(search.count());
}

export fn search_list(skip: c_int, out: [*]c.Hit, max: c_int, size: u8) c_int {
    var places: [128]u32 = undefined;
    const n = search.list(@intCast(skip), places[0..@min(places.len, @as(usize, @intCast(max)))]);
    for (places[0..n], out) |i, *h| {
        h.mem = if (i < search.ram_len) c.MEM_RAM else c.MEM_Z80;
        h.addr = if (i < search.ram_len) 0xff0000 + i else i - search.ram_len;
        h.last = search.last(i, size) orelse 0;
    }
    return @intCast(n);
}

// search of bytes, "4e 75" or a text: returns how many places were found, -1 when `what` is not hexadecimal
export fn mem_find(mem: c_int, what: [*:0]const u8, text: bool, out: [*]u32, max: c_int) c_int {
    var buf: [128]u8 = undefined;
    const s = std.mem.span(what);
    const bytes = if (text) s else parseBytes(&buf, s) orelse return -1;
    if (bytes.len == 0) return 0;
    const area = mem_area(mem);
    var n: c_int = 0;
    var a = area.base;
    while (a < area.base + area.size and n < max) : (a += 1) {
        for (bytes, 0..) |b, i| {
            if ((byteAt(mem, a + @as(u32, @intCast(i))) orelse break).* != b) break;
        } else {
            out[@intCast(n)] = a;
            n += 1;
        }
    }
    return n;
}

fn parseBytes(out: *[128]u8, text: []const u8) ?[]u8 {
    var hex: [256]u8 = undefined;
    var n: usize = 0;
    for (text) |ch| if (ch != ' ' and ch != '$') {
        if (n == hex.len) return null;
        hex[n] = ch;
        n += 1;
    };
    return std.fmt.hexToBytes(out, hex[0..n]) catch null;
}

// watches

export var watches: [c.WATCHES]c.Watch = std.mem.zeroes([c.WATCHES]c.Watch);
export var watch_count: c_int = 0;

fn list() []c.Watch {
    return watches[0..@intCast(watch_count)];
}

export fn watch_add(mem: c_int, addr: u32, size: u8) bool {
    if (watch_count == watches.len) return false;
    const w = &watches[@intCast(watch_count)];
    w.* = std.mem.zeroes(c.Watch);
    w.mem = @intCast(mem);
    w.size = size;
    _ = app.printZ(&w.where, "${X:0>4}", .{addr}) catch unreachable;
    watch_count += 1;
    return true;
}

export fn watch_remove(i: c_int) void {
    const l = list();
    const k: usize = @intCast(i);
    std.mem.copyForwards(c.Watch, l[k .. l.len - 1], l[k + 1 ..]);
    watch_count -= 1;
}

fn watchPlace(w: *const c.Watch) ?u32 {
    var a: u32 = undefined;
    return if (w.size != 0 and mem_address(w.mem, @ptrCast(&w.where), &a)) a else null;
}

export fn watch_place(w: *const c.Watch, out: *u32) bool {
    out.* = watchPlace(w) orelse return false;
    return true;
}

// size 0 watches the expression itself instead of the memory it points to
export fn watch_load(w: *const c.Watch, out: *u32) bool {
    if (w.size == 0) return mem_number(@ptrCast(&w.where), out);
    return mem_load(w.mem, watchPlace(w) orelse return false, w.size, out);
}

export fn watch_store(w: *c.Watch, v: u32) void {
    const a = watchPlace(w) orelse return;
    if (store(w.mem, a, w.size, v)) w.value = v;
}

test {
    _ = search;
}

test "numbers and addresses as typed" {
    var v: u32 = undefined;
    try std.testing.expect(mem_number("-2", &v) and v == 0xfffffffe);
    try std.testing.expect(mem_number(" $FFfe", &v) and v == 0xfffe);
    try std.testing.expect(mem_number("%101", &v) and v == 5);
    try std.testing.expect(!mem_number("$1ffffffff", &v));
    // sgdk symbols are ram addresses like $E0FF1234
    try std.testing.expect(mem_address(c.MEM_RAM, "$E0FF1234", &v) and v == 0xff1234);
    try std.testing.expect(mem_address(c.MEM_RAM, "$1234", &v) and v == 0xff1234);
    try std.testing.expect(!mem_address(c.MEM_VSRAM, "$50", &v));
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &.{ 0x4e, 0x75, 0x60 }, parseBytes(&buf, "4e75 60").?);
    try std.testing.expect(parseBytes(&buf, "4e7") == null);
}

test "values keep the byte order of their processor and the state of the vdp" {
    app.md.init(&(@as([0x200]u8, @splat(0))), .{});
    try std.testing.expect(store(c.MEM_Z80, 0x10, 2, 0x1234));
    try std.testing.expectEqual(0x34, md.sub.ram[0x10]);
    try std.testing.expect(store(c.MEM_CRAM, 2, 2, 0xffff));
    var v: u32 = undefined;
    try std.testing.expect(mem_load(c.MEM_CRAM, 2, 2, &v) and v == 0xeee);
    try std.testing.expectEqual(0xffffffff, md.vdp.colors[1]);
    md.vdp.regs[5] = 0x5c; // sprites at $b800
    try std.testing.expect(store(c.MEM_VRAM, 0xb808, 4, 0x00900f02));
    try std.testing.expectEqual([4]u8{ 0, 0x90, 0x0f, 2 }, md.vdp.sat[4..8].*);
    try std.testing.expect(store(c.MEM_BUS, 0xe00004, 2, 0xbeef));
    try std.testing.expectEqual(0xbe, md.ram[4]);
    try std.testing.expect(!store(c.MEM_BUS, 0xc00004, 2, 0x8f02));
}
