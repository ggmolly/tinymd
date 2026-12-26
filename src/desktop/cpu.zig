// what the processor panels read and control
const std = @import("std");
const app = @import("app.zig");
const c = app.c;
const md = &app.md;
const debug = app.core.debug;
const run = debug.run;
const breaks = debug.breaks;
const trace = debug.trace;
const Cpu = trace.Cpu;

export var cpu_cursor: [2]c.Cursor = @splat(.{ .addr = 0, .set = false });
export var cpu_active: c_int = c.SPACE_M68K;

var was_paused = false;
var stepped: u64 = 0;

fn which(cpu: c_int) Cpu {
    return @fromBackingInt(@intCast(cpu));
}

// called before each frame of the interface
pub fn update() void {
    if (app.rom == null) return;
    const paused = app.shell.paused;
    if (paused) run.hold();
    // a breakpoint made from another panel shows the code it stopped
    if (paused and !was_paused and !app.panelOpen(c.PANEL_68000) and !app.panelOpen(c.PANEL_Z80)) switch (run.why) {
        .breakpoint, .watchpoint, .alert => app.cfg.panels |= @as(u32, 1) << (if (run.by == .z80) c.PANEL_Z80 else c.PANEL_68000),
        else => {},
    };
    if (!paused and was_paused) run.why = .none;
    was_paused = paused;
    const profile = app.panelOpen(c.PANEL_PROFILER);
    if (profile and !trace.show.profile) trace.restartProfile();
    trace.show = .{ .history = app.panelOpen(c.PANEL_TRACE), .calls = app.panelOpen(c.PANEL_CALLS), .profile = profile };
}

// true when the key was used
pub fn keyDown(k: c.SDL_Keycode, mod: c.SDL_Keymod) bool {
    const open = [2]bool{ app.panelOpen(c.PANEL_68000), app.panelOpen(c.PANEL_Z80) };
    if (!open[0] and !open[1]) return false;
    const cpu: c_int = if (open[@intCast(cpu_active)]) cpu_active else 1 - cpu_active;
    const cursor = cpu_cursor[@intCast(cpu)];
    switch (k) {
        c.SDLK_F9 => if (cursor.set) break_toggle(cpu, cursor.addr) else {
            app.shell.paused = !app.shell.paused;
        },
        c.SDLK_F10 => cpu_go(cpu, if (mod & c.SDL_KMOD_SHIFT != 0) c.GO_OUT else c.GO_OVER, 0),
        c.SDLK_F12 => cpu_go(cpu, c.GO_INTO, 0),
        else => return false,
    }
    return true;
}

// a step runs until the next frame of the player, showing that would only blink
export fn cpu_paused() bool {
    return app.shell.paused or c.SDL_GetTicks() - stepped < 80;
}

export fn cpu_go(cpu: c_int, how: c_int, addr: u32) void {
    if (cpu_paused()) stepped = c.SDL_GetTicks();
    run.go(which(cpu), @fromBackingInt(@intCast(how)), addr);
    app.shell.paused = false;
}

export fn cpu_state(cpu: c_int) [*:0]const u8 {
    const S = struct {
        var buf: [128]u8 = undefined;
    };
    if (app.shell.paused and run.by == which(cpu)) switch (run.why) {
        .breakpoint, .watchpoint => {
            const n = breaks.last.text(S.buf[0..127]).len;
            S.buf[n] = 0;
            return S.buf[0..n :0];
        },
        .alert => return "Stopped by a message",
        else => {},
    };
    if (which(cpu) == .z80) return if (md.sub.reset) "Held in reset" else if (md.sub.busreq) "The 68000 has its bus" else if (md.sub.cpu.halted) "Waits for an interrupt" else "";
    return switch (md.cpu.state) {
        .run => "",
        .stopped => "Waits for an interrupt",
        .halted => "Dead after a double fault",
    };
}

// registers in the order of the tables of cpu.cpp

fn z80Pair(i: c_int) ?struct { *u8, *u8 } {
    const z = &md.sub.cpu;
    return switch (i) {
        0 => .{ &z.r[7], &z.r[6] },
        1...3 => .{ &z.r[@intCast(i * 2 - 2)], &z.r[@intCast(i * 2 - 1)] },
        4 => .{ &z.alt[7], &z.alt[6] },
        5...7 => .{ &z.alt[@intCast(i * 2 - 10)], &z.alt[@intCast(i * 2 - 9)] },
        8, 9 => .{ &z.r[@intCast(i * 2 - 8)], &z.r[@intCast(i * 2 - 7)] },
        else => null,
    };
}

export fn cpu_reg(cpu: c_int, i: c_int) u32 {
    if (which(cpu) == .m68k) return switch (i) {
        0...15 => if (i & 1 == 0) md.cpu.d[@intCast(i >> 1)] else md.cpu.a[@intCast(i >> 1)],
        16 => cpu_pc(cpu),
        17 => md.cpu.sr,
        else => md.cpu.sp_alt,
    };
    const z = &md.sub.cpu;
    if (z80Pair(i)) |p| return @as(u32, p[0].*) << 8 | p[1].*;
    return switch (i) {
        10 => z.sp,
        11 => z.pc,
        12 => z.i,
        13 => z.rfsh,
        14 => z.im,
        else => @intFromBool(z.iff1),
    };
}

export fn cpu_set_reg(cpu: c_int, i: c_int, v: u32) void {
    if (which(cpu) == .m68k) return switch (i) {
        0...15 => (if (i & 1 == 0) &md.cpu.d[@intCast(i >> 1)] else &md.cpu.a[@intCast(i >> 1)]).* = v,
        16 => md.jump(v),
        17 => md.cpu.setSr(@truncate(v)),
        else => md.cpu.sp_alt = v,
    };
    const z = &md.sub.cpu;
    if (z80Pair(i)) |p| {
        p[0].* = @truncate(v >> 8);
        p[1].* = @truncate(v);
    } else switch (i) {
        10 => z.sp = @truncate(v),
        11 => {
            z.pc = @truncate(v);
            z.halted = false;
        },
        12 => z.i = @truncate(v),
        13 => z.rfsh = @truncate(v),
        14 => z.im = @intCast(@min(v, 2)),
        else => {
            z.iff1 = v & 1 != 0;
            z.iff2 = z.iff1;
        },
    }
}

export fn cpu_pc(cpu: c_int) u32 {
    return if (which(cpu) == .z80) md.sub.cpu.pc else md.cpu.pc -% 4 & 0xffffff;
}

// disassembly

fn decode(cpu: Cpu, addr: u32, buf: *[96]u8) debug.dis68k.Ins {
    return if (cpu == .z80) debug.disz80.decode(trace.byte, @truncate(addr), buf) else debug.dis68k.decode(trace.word, addr, buf);
}

fn copy(out: []u8, text: []const u8) void {
    const n = @min(text.len, out.len - 1);
    @memcpy(out[0..n], text[0..n]);
    out[n] = 0;
}

export fn code_lines(cpu: c_int, addr: u32, out: [*]c.CodeLine, n: c_int) void {
    var at = addr;
    for (out[0..@intCast(n)]) |*l| {
        var buf: [96]u8 = undefined;
        const ins = decode(which(cpu), at, &buf);
        const target = ins.target orelse 0;
        l.addr = at;
        l.target = target;
        l.jumps = ins.target != null;
        l.len = ins.len;
        l.mark = if (breaks.at(which(cpu), breaks.real(@fromBackingInt(@intCast(cpu)), at))) |i| (if (breaks.list[i].on) 1 else 2) else 0;
        copy(&l.text, ins.text);
        l.name[0] = 0;
        if (which(cpu) == .m68k) if (debug.symbols.at(at)) |name| copy(&l.name, name);
        at = at +% ins.len & @as(u32, if (which(cpu) == .z80) 0xffff else 0xffffff);
    }
}

// instructions have no fixed length: starts far enough before to fall in step with the code
export fn code_back(cpu: c_int, addr: u32, n: c_int) u32 {
    const unit: u32 = if (which(cpu) == .z80) 1 else 2;
    var at = addr;
    for (0..@intCast(n)) |_| {
        var prev = at -| unit;
        var from = at -| 16 * unit;
        search: while (from < at) : (from += unit) {
            var p = from;
            while (p < at) {
                var buf: [96]u8 = undefined;
                const next = p + decode(which(cpu), p, &buf).len;
                if (next == at) {
                    prev = p;
                    break :search;
                }
                p = next;
            }
        }
        at = prev;
    }
    return at;
}

// breakpoints

comptime {
    if (@sizeOf(c.Break) != @sizeOf(breaks.Break) or @offsetOf(c.Break, "cond") != @offsetOf(breaks.Break, "cond")) @compileError("cpu.h and breaks.zig differ");
}

export fn break_add(space: c_int, kind: c_int, lo: u32, hi: u32) bool {
    return breaks.add(.{ .space = @fromBackingInt(@intCast(space)), .kind = @intCast(kind), .lo = lo, .hi = hi });
}

export fn break_toggle(cpu: c_int, addr: u32) void {
    const space: debug.Space = @fromBackingInt(@intCast(cpu));
    if (breaks.at(which(cpu), breaks.real(space, addr))) |i| breaks.remove(i) else _ = breaks.add(.{ .space = space, .lo = addr, .hi = addr });
}

export fn break_remove(i: c_int) void {
    breaks.remove(@intCast(i));
}

export fn break_changed() void {
    breaks.changed();
}

export fn break_list(n: *c_int) *c.Break {
    n.* = @intCast(breaks.n);
    return @ptrCast(&breaks.list);
}

export fn break_hit() c_int {
    return if (app.shell.paused and (run.why == .breakpoint or run.why == .watchpoint)) @intCast(breaks.last.i) else -1;
}

// calls, the innermost first

export fn call_rows(cpu: c_int) c_int {
    return @intCast(trace.follow(which(cpu)).n);
}

export fn call_row(cpu: c_int, i: c_int, out: *c.Call) void {
    const t = trace.follow(which(cpu));
    const n: usize = t.n - 1 - @as(usize, @intCast(i));
    out.addr = if (i == 0) t.last.pc else t.frames[n + 1].from;
    trace.nameOf(which(cpu), out.addr, &out.name);
    const vec = t.frames[n].vec;
    const entry = t.frames[n].entry;
    var w: std.Io.Writer = .fixed(out.what[0 .. out.what.len - 1]);
    (if (vec == 0 and out.name[0] == '$' and n != 0 and entry != 0) w.print("in ${X}", .{entry}) else trace.cause(which(cpu), vec, &w)) catch {};
    out.what[w.end] = 0;
}

// trace

var rows: [4096]trace.Row = undefined;
var rows_n: usize = 0;
var rows_of: struct { cpu: c_int = -1, n: u32 = 0 } = .{};

export fn trace_rows(cpu: c_int) c_int {
    const n = if (which(cpu) == .m68k) trace.m68k.n else trace.z80.n;
    if (rows_of.cpu != cpu or rows_of.n != n) {
        rows_n = if (which(cpu) == .m68k) trace.fold(&trace.m68k, &rows) else trace.fold(&trace.z80, &rows);
        rows_of = .{ .cpu = cpu, .n = n };
    }
    return @intCast(rows_n);
}

export fn trace_row(cpu: c_int, i: c_int, out: *c.TraceRow) void {
    const row = rows[@intCast(i)];
    out.repeats = row.repeats;
    out.changes[0] = 0;
    if (row.repeats != 0) return;
    var buf: [96]u8 = undefined;
    copy(&out.text, trace.text(which(cpu), row.step, &buf));
    out.addr = if (which(cpu) == .m68k) trace.m68k.at(row.step).pc else trace.z80.at(row.step).pc;
    var w: std.Io.Writer = .fixed(out.changes[0 .. out.changes.len - 1]);
    trace.changes(which(cpu), row.step, &w);
    out.changes[w.end] = 0;
}

export fn trace_save(cpu: c_int) void {
    if (app.rom == null) return;
    var path: [1100]u8 = undefined;
    const file = c.SDL_IOFromFile(app.sidePath(&path, if (which(cpu) == .m68k) ".68000.txt" else ".z80.txt"), "wb") orelse return app.notice("Can't write next to the game", .{});
    var ok = true;
    for (0..if (which(cpu) == .m68k) trace.m68k.len() else trace.z80.len()) |i| {
        var line: [400]u8 = undefined;
        var w: std.Io.Writer = .fixed(&line);
        trace.print(which(cpu), @intCast(i), &w) catch unreachable;
        ok = c.SDL_WriteIO(file, &line, w.end) == w.end and ok;
    }
    ok = c.SDL_CloseIO(file) and ok;
    if (ok) app.notice("Trace saved next to the game", .{}) else app.notice("Can't write next to the game", .{});
}

// profiler

const Sort = struct { average: bool, by: c_int, down: bool };
var funcs: [trace.funcs.len + 1]*const trace.Func = undefined;
var sorted: Sort = undefined;

fn funcTime(f: *const trace.Func) *const trace.Time {
    return if (sorted.average) &f.sum else &f.last;
}

fn cycles(v: u64) f64 {
    return @as(f64, @floatFromInt(v)) / 7 / @as(f64, @floatFromInt(if (sorted.average) @max(1, trace.profile_frames) else 1));
}

export fn func_rows(average: bool, sort: c_int, down: bool) c_int {
    sorted = .{ .average = average, .by = sort, .down = down };
    var n: usize = 0;
    for (&trace.funcs) |*f| if (f.used and (funcTime(f).own != 0 or funcTime(f).total != 0)) {
        funcs[n] = f;
        n += 1;
    };
    if (funcTime(&trace.others).own != 0) {
        funcs[n] = &trace.others;
        n += 1;
    }
    std.mem.sortUnstable(*const trace.Func, funcs[0..n], {}, struct {
        fn before(_: void, a: *const trace.Func, b: *const trace.Func) bool {
            const x, const y = .{ funcTime(a), funcTime(b) };
            const order = switch (sorted.by) {
                c.SORT_CALLS => std.math.order(x.calls, y.calls),
                c.SORT_OWN => std.math.order(x.own, y.own),
                c.SORT_TOTAL => std.math.order(x.total, y.total),
                else => .eq,
            };
            if (order == .eq) return if (sorted.by == c.SORT_NAME and sorted.down) a.addr > b.addr else a.addr < b.addr;
            return (order == .gt) == sorted.down;
        }
    }.before);
    return @intCast(n);
}

export fn func_row(i: c_int, out: *c.FuncRow) void {
    const f = funcs[@intCast(i)];
    const t = funcTime(f);
    out.* = .{ .addr = f.addr, .calls = cycles(t.calls * 7), .own = cycles(t.own), .total = cycles(t.total) };
    if (f == &trace.others) copy(&out.name, "Others") else trace.nameOf(.m68k, f.addr, &out.name);
}

export fn func_frame() f64 {
    return @as(f64, if (md.pal) 313 else 262) * 3420 / 7;
}

export fn func_restart() void {
    trace.restartProfile();
}
