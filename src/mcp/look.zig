// tools that read and patch the console where it stands: inspect, write, trace
const std = @import("std");
const core = @import("md");
const main = @import("main.zig");
const console = @import("console.zig");
const debug = core.debug;
const hist = debug.trace;
const expr = debug.expr;
const log = debug.log;
const symbols = debug.symbols;
const Reply = main.Reply;
const Error = main.Error;
const Expr = main.Expr;
const Cpu = hist.Cpu;
const Space = debug.Space;
const md = &console.md;
const vdp = &console.md.vdp;

// memory

fn sizeOf(space: Space) u32 {
    return switch (space) {
        .m68k => 0x1000000,
        .z80, .vram => 0x10000,
        .cram => @sizeOf(@TypeOf(vdp.cram)),
        .vsram => @sizeOf(@TypeOf(vdp.vsram)),
        .vdp_reg => vdp.regs.len,
    };
}

// digits of an address
fn digits(space: Space) usize {
    return if (space == .m68k) 6 else 4;
}

// symbols of sgdk are ram addresses like $E0FF1234
fn onBus(space: Space, addr: u32) u32 {
    return if (space == .m68k) addr & 0xffffff else addr;
}

// a byte `write` can change, null for registers, holes and past the end
fn place(space: Space, a: u32) ?*u8 {
    if (a >= sizeOf(space)) return null;
    return switch (space) {
        .m68k => md.byteAt(a),
        .z80 => if (a < 0x4000) &md.sub.ram[a & 0x1fff] else null,
        .vram => &vdp.vram[a],
        // words in the byte order of the pc, which is little endian
        .cram => &std.mem.asBytes(&vdp.cram)[a ^ 1],
        .vsram => &std.mem.asBytes(&vdp.vsram)[a ^ 1],
        .vdp_reg => null,
    };
}

fn peek(space: Space, a: u32) ?u8 {
    return switch (space) {
        .z80 => expr.peekZ80(@intCast(a)),
        .vdp_reg => vdp.regs[a],
        else => if (place(space, a)) |p| p.* else null,
    };
}

fn hexBytes(r: *Reply, what: []const u8, text: []const u8, max: usize) Error![]u8 {
    const buf = try r.arena.alloc(u8, text.len);
    var n: usize = 0;
    for (text) |ch| if (ch != ' ') {
        buf[n] = ch;
        n += 1;
    };
    // each byte lands before the digits still to read
    const bytes = std.fmt.hexToBytes(buf, buf[0..n]) catch return r.fail("{s} must be pairs of hex digits", .{what});
    if (bytes.len == 0 or bytes.len > max) return r.fail("{s} must be 1 to {d} bytes", .{ what, max });
    return bytes;
}

fn within(r: *Reply, what: []const u8, n: u32, max: u32) Error!u32 {
    return if (n >= 1 and n <= max) n else r.fail("{s} must be 1 to {d}", .{ what, max });
}

fn row(r: *Reply, name: []const u8, comptime fmt: []const u8, list: anytype) Error!void {
    for (list, 0..) |v, i| try r.print("{s}" ++ fmt, .{ if (i == 0) name else " ", v });
    try r.print("\n", .{});
}

// code

fn pcOf(cpu: Cpu) u32 {
    return if (cpu == .z80) md.sub.cpu.pc else md.cpu.pc -% 4 & 0xffffff;
}

fn decode(cpu: Cpu, addr: u32, buf: *[96]u8) debug.dis68k.Ins {
    return if (cpu == .z80) debug.disz80.decode(hist.byte, @truncate(addr), buf) else debug.dis68k.decode(hist.word, addr, buf);
}

fn spaceOf(cpu: Cpu) Space {
    return if (cpu == .z80) .z80 else .m68k;
}

// ` name+$12`, empty when no symbol is close
fn label(cpu: Cpu, addr: u32, buf: *[256]u8) []const u8 {
    buf[0] = ' ';
    hist.nameOf(cpu, addr, buf[1..]);
    return if (buf[1] == '$') "" else std.mem.sliceTo(buf, 0);
}

pub fn cpuBlock(r: *Reply, z80: bool) Error!void {
    const cpu = &md.cpu;
    const sr = cpu.sr;
    const super = sr & 0x2000 != 0;
    var name: [256]u8 = undefined;
    var buf: [96]u8 = undefined;
    const pc = pcOf(.m68k);
    try r.print("pc=${X:0>6}{s}: {s}\n", .{ pc, label(.m68k, pc, &name), decode(.m68k, pc, &buf).text });
    try row(r, "d=", "{X:0>8}", &cpu.d);
    try row(r, "a=", "{X:0>8}", &cpu.a);
    try r.print("sr={X:0>4} [{s}{s}I{d}", .{ sr, if (sr & 0x8000 != 0) "T " else "", if (super) "S " else "", sr >> 8 & 7 });
    for ("XNZVC", 0..) |flag, i| if (sr >> @intCast(4 - i) & 1 != 0) try r.print(" {c}", .{flag});
    try r.print("] {s}={X:0>8} {t}\n", .{ if (super) "usp" else "ssp", cpu.sp_alt, cpu.state });
    if (!z80) return;
    const sub = &md.sub;
    try r.print("z80 pc=${X:0>4}: {s} ", .{ sub.cpu.pc, decode(.z80, sub.cpu.pc, &buf).text });
    inline for (.{ "af", "bc", "de", "hl", "ix", "iy", "sp" }) |n| try r.print(" " ++ n ++ "={X:0>4}", .{expr.eval("z." ++ n).?});
    try r.print(" {s}\n", .{if (sub.reset) "reset" else if (sub.busreq) "busreq" else if (sub.cpu.halted) "halted" else "run"});
}

fn message(w: *std.Io.Writer, i: usize) !void {
    const m = &log.list[i % log.list.len];
    var buf: [160]u8 = undefined;
    try w.print("f{d} ${[pc]X:0>[n]}{[cpu]s}", .{ .frame = m.frame, .pc = m.pc, .n = digits(if (m.z80) .z80 else .m68k), .cpu = if (m.z80) " z80" else "" });
    if (m.count > 1) try w.print(" x{d}", .{m.count});
    try w.print(" {s}\n", .{log.describe(m, &buf)});
}

pub fn logLine(r: *Reply, i: usize) Error!void {
    try message(&r.text.writer, i);
}

pub const InspectArgs = struct {
    what: enum { cpu, mem, disasm, stack, vdp, sprites, log, eval, find, symbols },
    cpu: Cpu = .m68k,
    space: Space = .m68k,
    addr: ?Expr = null,
    len: ?u32 = null,
    text: ?[]const u8 = null,
    out: ?[]const u8 = null,
};

pub fn inspect(a: InspectArgs, r: *Reply) Error!void {
    try console.need(r);
    switch (a.what) {
        .cpu => {
            try console.where(r);
            try cpuBlock(r, true);
        },
        .mem => try memory(a, r),
        .disasm => try disasm(a, r),
        .stack => try stack(a.cpu, r),
        .vdp => try video(r),
        .sprites => try sprites(r),
        .log => try messages(a, r),
        .eval => {
            const text = a.text orelse return r.fail("what=eval needs text", .{});
            const v = try (Expr{ .text = text }).get(r, "text");
            var name: [256]u8 = undefined;
            try r.print("= ${X:0>8} ({d}){s}\n", .{ v, v, label(.m68k, v, &name) });
        },
        .find => try find(a, r),
        .symbols => try names(a, r),
    }
}

fn memory(a: InspectArgs, r: *Reply) Error!void {
    const start = onBus(a.space, try (a.addr orelse return r.fail("what=mem needs addr", .{})).get(r, "addr"));
    const end = sizeOf(a.space);
    if (start >= end) return r.fail("addr is past the end of {t}", .{a.space});
    const n = @min(end - start, try within(r, "len", a.len orelse 64, if (a.out != null) 1 << 24 else 512));
    if (a.out) |path| {
        const bytes = try r.arena.alloc(u8, n);
        for (bytes, start..) |*b, i| b.* = peek(a.space, @intCast(i)) orelse 0;
        try console.save(r, path, bytes);
        return r.print("wrote {d} bytes to {s}\n", .{ n, path });
    }
    for (0..n) |i| {
        const at = start + @as(u32, @intCast(i));
        if (i % 16 == 0) try r.print("{[nl]s}${[at]X:0>[n]}:", .{ .nl = if (i == 0) "" else "\n", .at = at, .n = digits(a.space) });
        if (peek(a.space, at)) |b| try r.print(" {X:0>2}", .{b}) else try r.print(" --", .{});
    }
    try r.print("\n", .{});
}

fn disasm(a: InspectArgs, r: *Reply) Error!void {
    const mask: u32 = if (a.cpu == .z80) 0xffff else 0xfffffe;
    const pc = pcOf(a.cpu);
    var at = (if (a.addr) |e| try e.get(r, "addr") else pc) & mask;
    for (0..try within(r, "len", a.len orelse 16, 64)) |_| {
        var buf: [96]u8 = undefined;
        const ins = decode(a.cpu, at, &buf);
        if (a.cpu == .m68k) if (symbols.at(at)) |name| try r.print("{s}:\n", .{name});
        try r.print("{[mark]c}${[at]X:0>[n]}  {[text]s}\n", .{ .mark = @as(u8, if (at == pc) '>' else ' '), .at = at, .n = digits(spaceOf(a.cpu)), .text = ins.text });
        at = at + ins.len & mask;
    }
}

fn stack(cpu: Cpu, r: *Reply) Error!void {
    const t = hist.follow(cpu);
    const shown = @min(t.n, 32);
    for (0..shown) |i| {
        const n = t.n - 1 - i;
        const f = &t.frames[n];
        const addr = if (i == 0) t.last.pc else t.frames[n + 1].from;
        var buf: [256]u8 = undefined;
        const name = label(cpu, addr, &buf);
        try r.print("#{[i]d} ${[addr]X:0>[n]}{[name]s}", .{ .i = i, .addr = addr, .n = digits(spaceOf(cpu)), .name = name });
        if (f.vec != 0) {
            try r.print(" (", .{});
            try hist.cause(cpu, f.vec, &r.text.writer);
            try r.print(")", .{});
        } else if (name.len == 0 and n != 0 and f.entry != 0) try r.print(" (in ${X})", .{f.entry});
        try r.print("\n", .{});
    }
    if (t.n > shown) try r.print("{d} more\n", .{t.n - shown});
}

fn onOff(on: bool) []const u8 {
    return if (on) "on" else "off";
}

fn video(r: *Reply) Error!void {
    const g = &vdp.regs;
    try row(r, "regs=", "{X:0>2}", g);
    const vint, const hint, const xint = .{ g[1] & 0x20 != 0, g[0] & 0x10 != 0, g[11] & 8 != 0 };
    try r.print("{s} v{s} display={s} ints={s}{s}{s}{s}", .{
        if (vdp.h40()) "h40" else "h32",
        if (vdp.activeLines() == 240) "30" else "28",
        onOff(g[1] & 0x40 != 0),
        if (vint) "v" else "",
        if (hint) "h" else "",
        if (xint) "x" else "",
        if (vint or hint or xint) "" else "none",
    });
    const cols = ([4]u16{ 32, 64, 32, 128 })[g[16] & 3];
    try r.print(" plane_a=${X:0>4} plane_b=${X:0>4} window=${X:0>4} sprites=${X:0>4} hscroll=${X:0>4} size={d}x{d}", .{
        @as(u16, g[2] & 0x38) << 10,
        @as(u16, g[4] & 7) << 13,
        @as(u16, g[3]) << 10 & @as(u16, if (vdp.h40()) 0xf000 else 0xf800),
        vdp.satBase(),
        @as(u16, g[13] & 0x3f) << 10,
        cols,
        // a table never holds more than 4096 cells, bigger sizes repeat it
        @min(4096 / cols, (@as(u16, g[16] >> 4 & 3) + 1) * 32),
    });
    try r.print(" autoinc={d} bg={d}:{d} hint_every={d} dma={s} shadow={s} interlace={s}\n", .{
        g[15],
        g[7] >> 4,
        g[7] & 15,
        @as(u16, g[10]) + 1,
        onOff(g[1] & 0x10 != 0),
        onOff(g[12] & 8 != 0),
        if (vdp.dbl()) "double" else onOff(g[12] & 2 != 0),
    });
    try r.print("status=${X:0>4} frame={d} line={d} slot={d}\ncram:\n", .{ vdp.flags(), vdp.frame, vdp.vcounter, vdp.hslot });
    for (0..4) |i| try row(r, "", "{X:0>4}", vdp.cram[i * 16 ..][0..16]);
    try r.print("vsram:\n", .{});
    for (0..2) |i| try row(r, "", "{X:0>4}", vdp.vsram[i * 20 ..][0..20]);
}

fn sprites(r: *Reply) Error!void {
    var i: u8 = 0;
    for (0..if (vdp.h40()) 80 else 64) |_| {
        const s = vdp.sprite(i);
        try r.print("#{d} x={d} y={d} {d}x{d} tile=${X:0>3} pal={d} pri={d} flip={s} link={d}\n", .{
            i,              s.x,              s.y,          s.w * 8,                                                  s.h * 8,
            s.word & 0x7ff, s.word >> 13 & 3, s.word >> 15, ([_][]const u8{ "-", "h", "v", "hv" })[s.word >> 11 & 3], s.link,
        });
        i = s.link;
        if (i == 0 or i >= 80) break;
    }
}

fn messages(a: InspectArgs, r: *Reply) Error!void {
    const held = log.n - log.first();
    const shown = @min(held, try within(r, "len", a.len orelse 20, 100));
    try r.print("{d} messages, showing the last {d}\n", .{ log.n, shown });
    for (log.n - shown..log.n) |i| try logLine(r, i);
    const path = a.out orelse return;
    var file: std.Io.Writer.Allocating = .init(r.arena);
    for (log.first()..log.n) |i| try message(&file.writer, i);
    try console.save(r, path, file.written());
    try r.print("wrote {d} lines to {s}\n", .{ held, path });
}

fn find(a: InspectArgs, r: *Reply) Error!void {
    const bytes = try hexBytes(r, "text", a.text orelse return r.fail("what=find needs text", .{}), 64);
    const start = debug.breaks.real(a.space, if (a.addr) |e| try e.get(r, "addr") else 0);
    const Area = struct { base: u32 = 0, bytes: []const u8 = &.{} };
    const areas: [2]Area = switch (a.space) {
        .m68k => .{ .{ .bytes = md.rom }, .{ .base = 0xff0000, .bytes = &md.ram } },
        .z80 => .{ .{ .bytes = &md.sub.ram }, .{} },
        .vram => .{ .{ .bytes = &vdp.vram }, .{} },
        else => return r.fail("what=find looks in m68k, z80 or vram", .{}),
    };
    var n: usize = 0;
    var last: usize = 0;
    for (areas) |area| {
        var at: usize = @min(start -| area.base, area.bytes.len);
        while (std.mem.findPos(u8, area.bytes, at, bytes)) |i| : (at = i + 1) {
            if (n == 32) return r.print("\nmore after ${[last]X:0>[n]}\n", .{ .last = last, .n = digits(a.space) });
            last = area.base + i;
            try r.print("{[gap]s}${[last]X:0>[n]}", .{ .gap = if (n == 0) "" else if (n % 8 == 0) "\n" else " ", .last = last, .n = digits(a.space) });
            n += 1;
        }
    }
    try r.print("{s}\n", .{if (n == 0) "not found" else ""});
}

fn names(a: InspectArgs, r: *Reply) Error!void {
    if (a.addr) |e| {
        const addr = onBus(.m68k, try e.get(r, "addr"));
        var buf: [256]u8 = undefined;
        const name = label(.m68k, addr, &buf);
        return if (name.len == 0) r.print("no symbol near\n", .{}) else r.print("${X:0>6} ={s}\n", .{ addr, name });
    }
    var n: usize = 0;
    for (symbols.list) |s| {
        if (std.ascii.findIgnoreCase(s.text, a.text orelse "") == null) continue;
        if (n < 50) try r.print("${X:0>6} {s}\n", .{ s.addr, s.text });
        n += 1;
    }
    if (n == 0) try r.print("no symbols\n", .{});
    if (n > 50) try r.print("{d} more\n", .{n - 50});
}

pub const WriteArgs = struct {
    space: Space = .m68k,
    addr: ?Expr = null,
    hex: ?[]const u8 = null,
    reg: ?[]const u8 = null,
    value: ?Expr = null,
};

pub fn write(a: WriteArgs, r: *Reply) Error!void {
    try console.need(r);
    if (a.reg == null and a.value == null) {
        if (a.addr) |addr| if (a.hex) |hex| return patch(r, a.space, addr, hex);
    } else if (a.addr == null and a.hex == null) {
        if (a.reg) |reg| if (a.value) |v| return setRegister(r, reg, v);
    }
    return r.fail("give addr and hex, or reg and value", .{});
}

fn patch(r: *Reply, space: Space, addr: Expr, hex: []const u8) Error!void {
    const start = onBus(space, try addr.get(r, "addr"));
    const bytes = try hexBytes(r, "hex", hex, 65536);
    var old: [16]u8 = undefined;
    for (0..bytes.len) |i| {
        const at = start +| @as(u32, @intCast(i));
        const p = place(space, at) orelse
            return r.fail("nothing writable at ${[at]X:0>[n]} (register or hole), nothing was written", .{ .at = at, .n = digits(space) });
        if (i < old.len) old[i] = p.*;
    }
    for (bytes, start..) |b, i| {
        const at: u32 = @intCast(i);
        const p = place(space, at).?;
        switch (space) {
            .vram, .cram, .vsram => vdp.poke(space, @intCast(at), b),
            else => p.* = b,
        }
        if (@intFromPtr(p) -% @intFromPtr(&md.sram) < md.sram.len) md.sram_dirty = true;
    }
    // the 68000 already holds the next 4 bytes, without this it would run the old ones
    const ahead = debug.breaks.real(space, pcOf(.m68k)) + 3 -% debug.breaks.real(space, start);
    if (space == .m68k and md.cpu.state == .run and ahead < bytes.len + 3) md.jump(md.cpu.pc - 4);
    try r.print("wrote {[len]d} bytes at ${[at]X:0>[n]}", .{ .len = bytes.len, .at = start, .n = digits(space) });
    if (bytes.len > old.len) return r.print("\n", .{});
    try r.print(" (was", .{});
    for (old[0..bytes.len]) |b| try r.print(" {X:0>2}", .{b});
    try r.print(")\n", .{});
}

const Register = enum { d0, d1, d2, d3, d4, d5, d6, d7, a0, a1, a2, a3, a4, a5, a6, a7, sp, pc, sr };

fn setRegister(r: *Reply, reg: []const u8, value: Expr) Error!void {
    var buf: [3]u8 = undefined;
    const name = std.ascii.lowerString(&buf, reg[0..@min(reg.len, buf.len)]);
    const which = std.meta.stringToEnum(Register, name) orelse return r.fail("unknown register {s}: d0-d7 a0-a7 sp pc sr", .{reg});
    const v = try value.get(r, "value");
    const old = expr.eval(name).?;
    switch (which) {
        .pc => md.jump(v),
        .sr => md.cpu.setSr(@truncate(v)),
        .sp => md.cpu.a[7] = v,
        else => (if (name[0] == 'd') &md.cpu.d else &md.cpu.a)[name[1] - '0'] = v,
    }
    try r.print("{s} = ${X:0>8} (was ${X:0>8})\n", .{ name, expr.eval(name).?, old });
}

pub const TraceArgs = struct { cpu: Cpu = .m68k, count: u32 = 40, out: ?[]const u8 = null };

pub fn trace(a: TraceArgs, r: *Reply) Error!void {
    try console.need(r);
    const count = try within(r, "count", a.count, 200);
    const kept = if (a.cpu == .m68k) hist.m68k.len() else hist.z80.len();
    if (kept == 0) return r.fail("no history yet: run first", .{});
    var rows: [4096]hist.Row = undefined;
    const n = if (a.cpu == .m68k) hist.fold(&hist.m68k, &rows) else hist.fold(&hist.z80, &rows);
    const shown = rows[n -| count..n];
    try r.print("{t} history: {d} instructions kept, last {d} rows\n", .{ a.cpu, kept, shown.len });
    for (shown) |line| {
        if (line.repeats != 0) {
            try r.print("  x{d}: the {d} lines above\n", .{ line.repeats, line.len });
            continue;
        }
        var buf: [96]u8 = undefined;
        const pc = if (a.cpu == .m68k) hist.m68k.at(line.step).pc else hist.z80.at(line.step).pc;
        try r.print("${[pc]X:0>[n]}  {[text]s}  ", .{ .pc = pc, .n = digits(spaceOf(a.cpu)), .text = hist.text(a.cpu, line.step, &buf) });
        hist.changes(a.cpu, line.step, &r.text.writer);
        r.text.shrinkRetainingCapacity(std.mem.trimEnd(u8, r.text.written(), " ").len);
        try r.print("\n", .{});
    }
    const path = a.out orelse return;
    var file: std.Io.Writer.Allocating = .init(r.arena);
    for (0..kept) |i| try hist.print(a.cpu, @intCast(i), &file.writer);
    try console.save(r, path, file.written());
    try r.print("wrote {d} lines to {s}\n", .{ kept, path });
}
