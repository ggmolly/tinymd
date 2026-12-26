// gdb remote serial protocol over tcp on 127.0.0.1, for one client at a time
// packets are described in the appendix "Remote Protocol" of the gdb manual
const std = @import("std");
const builtin = @import("builtin");
const app = @import("app.zig");
const memory = @import("memory.zig");
const c = app.c;
const md = &app.md;
const debug = app.core.debug;

const windows = builtin.os.tag == .windows;
const Socket = if (windows) isize else c_int;
const Poll = extern struct { fd: Socket, events: c_short, got: c_short = 0 };

extern fn socket(family: c_int, kind: c_int, protocol: c_int) Socket;
extern fn setsockopt(s: Socket, level: c_int, name: c_int, value: *const c_int, len: c_int) c_int;
extern fn bind(s: Socket, addr: *const std.c.sockaddr.in, len: c_int) c_int;
extern fn listen(s: Socket, backlog: c_int) c_int;
extern fn accept(s: Socket, addr: ?*anyopaque, len: ?*c_int) Socket;
extern fn recv(s: Socket, buf: [*]u8, len: usize, flags: c_int) c_int;
extern fn send(s: Socket, buf: [*]const u8, len: usize, flags: c_int) c_int;
const os = if (windows) struct {
    extern "ws2_32" fn WSAStartup(version: u16, data: *align(8) [512]u8) c_int;
    extern "ws2_32" fn closesocket(s: Socket) c_int;
    extern "ws2_32" fn WSAPoll(fds: *Poll, n: c_ulong, ms: c_int) c_int;
    const close = closesocket;
    const poll = WSAPoll;
    const pollin = 0x300;
} else struct {
    extern fn close(s: Socket) c_int;
    extern fn poll(fds: *Poll, n: c_ulong, ms: c_int) c_int;
    const pollin = 1;
};

const packet_size = 0x1000;
var server: ?Socket = null;
var client: ?Socket = null;
var port: u16 = 0;
var in: [packet_size + 4]u8 = undefined;
var in_len: usize = 0;
var ack = true;
var running = false; // what gdb believes
var greeted = false; // the first byte was gdb's, any web page can connect too
// breakpoints gdb asked for, at the addresses it knows: linkers may set bits the 68000 doesn't have
const Mine = struct { type: u8, addr: u32, len: u32 };
var mine: [debug.breaks.list.len]Mine = undefined;
var mine_n: usize = 0;

pub fn connected() bool {
    return client != null;
}

// called once per frame of the interface, even when the game is paused
pub fn update() void {
    if (cfg().gdb != (server != null) or port != cfg().port) restart();
    const s = server orelse return;
    if (app.rom == null) return;
    if (client == null) {
        if (!ready(s, 0)) return;
        client = valid(accept(s, null, null)) orelse return;
        if (@hasDecl(std.c.SO, "NOSIGPIPE")) _ = setsockopt(client.?, std.c.SOL.SOCKET, std.c.SO.NOSIGPIPE, &1, 4);
        _ = setsockopt(client.?, 6, 1, &1, 4); // TCP_NODELAY
        in_len = 0;
        ack = true;
        running = false;
        greeted = false;
    }
    if (running and app.shell.paused) {
        running = false;
        var buf: [packet_size + 4]u8 = undefined;
        var w = begin(&buf);
        stopReply(&w, 2) catch unreachable;
        finish(&w);
    } else if (greeted and !running) app.shell.paused = true;
    // gdb asks many small questions while the game is stopped, so give it the time the game would take
    const end = c.SDL_GetTicks() + 12;
    while (client != null and ready(client.?, if (running) 0 else 2)) {
        receive();
        if (c.SDL_GetTicks() >= end) break;
    }
}

fn cfg() *c.Log {
    return &app.cfg.log;
}

fn valid(s: Socket) ?Socket {
    return if (s == -1) null else s;
}

fn ready(s: Socket, ms: c_int) bool {
    var p: Poll = .{ .fd = s, .events = os.pollin };
    return os.poll(&p, 1, ms) > 0;
}

fn restart() void {
    if (client != null) leave(false);
    if (server) |s| _ = os.close(s);
    server = null;
    port = cfg().port;
    if (!cfg().gdb) return;
    server = open(port) orelse {
        cfg().gdb = false;
        return app.notice("Port {d} is already used", .{port});
    };
}

fn open(p: u16) ?Socket {
    if (windows) {
        var data: [512]u8 align(8) = undefined;
        _ = os.WSAStartup(0x202, &data);
    }
    const s = valid(socket(std.c.AF.INET, 1, 0)) orelse return null;
    // elsewhere than on windows, this only lets a port be used again right after its last user
    if (!windows) _ = setsockopt(s, std.c.SOL.SOCKET, std.c.SO.REUSEADDR, &1, 4);
    const addr: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, p), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    if (bind(s, &addr, @sizeOf(std.c.sockaddr.in)) == 0 and listen(s, 1) == 0) return s;
    _ = os.close(s);
    return null;
}

// the client is gone, its breakpoints go with it
fn leave(pause: bool) void {
    _ = os.close(client.?);
    client = null;
    while (mine_n != 0) removeBreak(0);
    app.shell.paused = pause;
}

fn receive() void {
    const got = recv(client.?, in[in_len..].ptr, in.len - in_len, 0);
    if (got <= 0) return leave(!greeted and app.shell.paused);
    if (!greeted) {
        if (std.mem.indexOfScalar(u8, "+$\x03", in[0]) == null) return leave(app.shell.paused);
        greeted = true;
        app.shell.paused = true;
    }
    in_len += @intCast(got);
    var used: usize = 0;
    while (take(in[used..in_len])) |f| {
        used += f.used;
        switch (f.what) {
            .bad => write("-"),
            .interrupt => app.shell.paused = true,
            .packet => |p| {
                if (ack) write("+");
                var buf: [packet_size + 4]u8 = undefined;
                var w = begin(&buf);
                const answers = handle(p, &w) catch blk: {
                    w.end = 1;
                    w.writeAll("E01") catch unreachable;
                    break :blk true;
                };
                if (answers) finish(&w);
                if (p.len != 0 and (p[0] == 'D' or p[0] == 'k')) return leave(p[0] == 'k');
            },
        }
    }
    if (used == 0 and in_len == in.len) used = in_len; // no packet is this long
    std.mem.copyForwards(u8, &in, in[used..in_len]);
    in_len -= used;
}

const Found = struct { used: usize, what: union(enum) { bad, interrupt, packet: []u8 } };

// the first packet or ctrl-c of `buf`, null until all of it is there
fn take(buf: []u8) ?Found {
    const start = std.mem.indexOfAny(u8, buf, "$\x03") orelse return null;
    if (buf[start] == 3) return .{ .used = start + 1, .what = .interrupt };
    const end = std.mem.indexOfScalarPos(u8, buf, start, '#') orelse return null;
    if (end + 2 >= buf.len) return null;
    const body = buf[start + 1 .. end];
    const sum = std.fmt.parseInt(u8, buf[end + 1 ..][0..2], 16) catch null;
    if (sum != checksum(body)) return .{ .used = end + 3, .what = .bad };
    var n: usize = 0;
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        const escaped = body[i] == '}' and i + 1 < body.len;
        if (escaped) i += 1;
        body[n] = if (escaped) body[i] ^ 0x20 else body[i];
        n += 1;
    }
    return .{ .used = end + 3, .what = .{ .packet = body[0..n] } };
}

fn checksum(s: []const u8) u8 {
    var sum: u8 = 0;
    for (s) |b| sum +%= b;
    return sum;
}

fn begin(buf: *[packet_size + 4]u8) std.Io.Writer {
    var w: std.Io.Writer = .fixed(buf);
    w.writeByte('$') catch unreachable;
    return w;
}

fn finish(w: *std.Io.Writer) void {
    w.print("#{x:0>2}", .{checksum(w.buffered()[1..])}) catch unreachable;
    write(w.buffered());
}

fn write(bytes: []const u8) void {
    const flags = if (@hasDecl(std.c.MSG, "NOSIGNAL")) std.c.MSG.NOSIGNAL else 0;
    var left = bytes;
    while (left.len != 0) {
        const n = send(client.?, left.ptr, left.len, flags);
        if (n <= 0) return; // the next recv finds the same error
        left = left[@intCast(n)..];
    }
}

// writes the answer to a packet, false when there is none or when it comes later
fn handle(p: []u8, w: *std.Io.Writer) !bool {
    if (p.len == 0) return true;
    const args = p[1..];
    switch (p[0]) {
        '?' => try stopReply(w, 5),
        'g' => for (0..18) |i| try w.print("{x:0>8}", .{register(i)}),
        'G' => {
            if (args.len != 18 * 8) return error.Length;
            for (0..18) |i| setRegister(i, try number(args[i * 8 ..][0..8]));
            try w.writeAll("OK");
        },
        'p' => {
            const i = try number(args);
            if (i < 18) try w.print("{x:0>8}", .{register(i)}) else return error.Register;
        },
        'P' => {
            const i, const v = std.mem.cutScalar(u8, args, '=') orelse return error.Syntax;
            if (try number(i) >= 18) return error.Register;
            setRegister(try number(i), try number(v));
            try w.writeAll("OK");
        },
        'm' => {
            const at, const len = try pair(args);
            if (len > packet_size / 2) return error.Length;
            for (0..len) |i| {
                const b = md.byteAt(at +% @as(u32, @intCast(i))) orelse if (i == 0) return error.Unmapped else break;
                try w.print("{x:0>2}", .{b.*});
            }
        },
        'M', 'X' => {
            const where, const data = std.mem.cutScalar(u8, args, ':') orelse return error.Syntax;
            const at, const len = try pair(where);
            const bytes = if (p[0] == 'X') data else try std.fmt.hexToBytes(@constCast(data), data);
            if (bytes.len != len) return error.Length;
            for (bytes, 0..) |b, i| if (!memory.poke(c.MEM_BUS, at +% @as(u32, @intCast(i)) & 0xffffff, b)) return error.Unmapped;
            try w.writeAll("OK");
        },
        'Z', 'z' => {
            const kind, const rest = std.mem.cutScalar(u8, args, ',') orelse return error.Syntax;
            const at, const len = try pair(rest);
            const m: Mine = .{ .type = try std.fmt.parseInt(u8, kind, 16), .addr = at, .len = len };
            if (m.type > 4) return true;
            const known = for (mine[0..mine_n], 0..) |old, i| {
                if (std.meta.eql(old, m)) break i;
            } else null;
            if (p[0] == 'z') {
                if (known) |i| removeBreak(i);
            } else if (known == null) {
                if (mine_n == mine.len or !debug.breaks.add(breakOf(m))) return error.Full;
                mine[mine_n] = m;
                mine_n += 1;
            }
            try w.writeAll("OK");
        },
        // the first instruction runs alone, so a breakpoint on it doesn't stop the game again
        'c', 'C', 's', 'S' => {
            if (step() or p[0] | 0x20 == 's') {
                try stopReply(w, 5);
                return true;
            }
            running = true;
            app.shell.paused = false;
            return false;
        },
        'k' => return false,
        'H', 'T', 'D' => try w.writeAll("OK"),
        else => if (std.mem.startsWith(u8, p, "qSupported")) {
            try w.print("PacketSize={x};QStartNoAckMode+;qXfer:features:read+;swbreak+;hwbreak+", .{packet_size});
        } else if (std.mem.eql(u8, p, "QStartNoAckMode")) {
            ack = false;
            try w.writeAll("OK");
        } else if (std.mem.eql(u8, p, "qAttached")) {
            try w.writeByte('1');
        } else if (std.mem.cutPrefix(u8, p, "qXfer:features:read:target.xml:")) |range| {
            const from, const len = try pair(range);
            const rest = target[@min(from, target.len)..];
            const part = rest[0..@min(rest.len, len, packet_size - 1)];
            try w.writeByte(if (part.len == rest.len) 'l' else 'm');
            try w.writeAll(part);
        },
    }
    return true;
}

const target = blk: {
    var s: []const u8 =
        \\<?xml version="1.0"?><!DOCTYPE target SYSTEM "gdb-target.dtd"><target version="1.0">
        \\<architecture>m68k:68000</architecture><feature name="org.gnu.gdb.m68k.core">
    ;
    for ([_][]const u8{ "d0", "d1", "d2", "d3", "d4", "d5", "d6", "d7", "a0", "a1", "a2", "a3", "a4", "a5", "fp", "sp", "ps", "pc" }) |name|
        s = s ++ "<reg name=\"" ++ name ++ "\" bitsize=\"32\"" ++ (if (name[1] == 'c') " type=\"code_ptr\"/>" else if (name[0] == 'a' or name[1] == 'p') " type=\"data_ptr\"/>" else "/>");
    break :blk s ++ "</feature></target>";
};

fn number(s: []const u8) !u32 {
    return std.fmt.parseInt(u32, s, 16);
}

fn pair(s: []const u8) !struct { u32, u32 } {
    const a, const b = std.mem.cutScalar(u8, s, ',') orelse return error.Syntax;
    return .{ try number(a), try number(b) };
}

fn pc() u32 {
    return if (md.cpu.state == .stopped) md.cpu.pc else md.cpu.pc -% 4;
}

// in the order of the target description
fn register(i: usize) u32 {
    return switch (i) {
        0...7 => md.cpu.d[i],
        8...15 => md.cpu.a[i - 8],
        16 => md.cpu.sr,
        else => pc(),
    };
}

fn setRegister(i: usize, v: u32) void {
    const cpu = &md.cpu;
    switch (i) {
        0...7 => cpu.d[i] = v,
        8...15 => cpu.a[i - 8] = v,
        16 => cpu.setSr(@truncate(v)),
        else => if (v != pc()) {
            cpu.state = .run;
            cpu.pc = v +% 4;
            cpu.ird = debug.trace.word(v);
            cpu.irc = debug.trace.word(v +% 2);
        },
    }
}

// runs one instruction of the program, interrupts that come before it are played to their end
// true when something else than the step stops the game
fn step() bool {
    for (mine[0..mine_n]) |m| if (find(m)) |b| {
        b.hits = 0;
    };
    const at = pc();
    const sp = md.cpu.a[7];
    const end = md.clock + 2 * 3420 * 313;
    while (true) {
        const interrupted = md.cpu.ipl > md.cpu.sr >> 8 & 7 or (md.cpu.ipl == 7 and md.cpu.last_ipl != 7);
        debug.run.hold(); // a breakpoint here was already reported
        if (instruction()) return true;
        if (!interrupted) return false;
        while (pc() != at or md.cpu.a[7] != sp) if (md.clock > end or instruction()) return true;
    }
}

fn instruction() bool {
    defer debug.run.stopped = .none;
    if (debug.exec()) return true;
    md.cpu.step(md);
    md.mixer.n = 0; // too short to be heard
    return debug.run.stopped != .none;
}

// the breakpoint list may hold others made in the window
fn find(m: Mine) ?*debug.breaks.Break {
    const want = breakOf(m);
    for (debug.breaks.list[0..debug.breaks.n]) |*b| {
        if (b.space == .m68k and b.lo == want.lo and b.hi == want.hi and b.kind == want.kind and b.cond[0] == 0 and b.on and b.stops) return b;
    }
    return null;
}

fn breakOf(m: Mine) debug.breaks.Break {
    const lo = debug.breaks.real(.m68k, m.addr);
    return switch (m.type) {
        0, 1 => .{ .lo = lo, .hi = lo, .kind = 1 },
        else => .{ .lo = lo, .hi = lo +| (@max(m.len, 1) - 1), .kind = ([_]u8{ 4, 2, 6 })[m.type - 2] },
    };
}

fn removeBreak(i: usize) void {
    if (find(mine[i])) |b| debug.breaks.remove(@intCast(b - &debug.breaks.list[0]));
    mine_n -= 1;
    mine[i] = mine[mine_n];
}

fn stopReply(w: *std.Io.Writer, signal: u8) !void {
    for (mine[0..mine_n]) |m| switch (m.type) {
        0, 1 => if (m.addr & 0xffffff == pc() & 0xffffff) return w.writeAll(if (m.type == 0) "T05swbreak:;" else "T05hwbreak:;"),
        else => if ((find(m) orelse continue).hits != 0) return w.print("T05{s}:{x};", .{ ([_][]const u8{ "watch", "rwatch", "awatch" })[m.type - 2], m.addr }),
    };
    try w.print("T{x:0>2}", .{signal});
}

test "packets" {
    const t = std.testing;
    var buf = "+$m0,10#2a$OK".*;
    const f = take(&buf).?;
    try t.expectEqualStrings("m0,10", f.what.packet);
    // the second one is cut before its checksum
    try t.expectEqual(null, take(buf[f.used..]));
    for (2..f.used) |n| try t.expectEqual(null, take(buf[0..n]));
    var wrong = "$OK#9b".*;
    try t.expectEqual(.bad, take(&wrong).?.what);
    var junk = "$OK#zz".*;
    try t.expectEqual(.bad, take(&junk).?.what);
    var stop = "+\x03$?#3f".*;
    try t.expectEqual(.interrupt, take(&stop).?.what);
    // "}\x03" is "#", the checksum counts the escaped bytes
    var escaped = "$X0,2:}\x03}]#7a".*;
    try t.expectEqualStrings("X0,2:#}", take(&escaped).?.what.packet);
}

fn ask(comptime packet: []const u8, answer: []const u8) !void {
    var p = packet[0..].*;
    var buf: [packet_size + 4]u8 = undefined;
    var w = begin(&buf);
    if (try handle(&p, &w)) try std.testing.expectEqualStrings(answer, w.buffered()[1..]) else try std.testing.expectEqualStrings(answer, "later");
}

test "registers, memory, steps and breakpoints" {
    const t = std.testing;
    var rom: [0x400]u8 = @splat(0);
    // $200 moveq #5,d0  addq.l #1,d0  move.w d0,$ff0010  bra.s $200
    @memcpy(rom[1..8], &[_]u8{ 0xff, 0, 0, 0, 0, 2, 0 });
    @memcpy(rom[0x200..][0..12], &[_]u8{ 0x70, 5, 0x52, 0x80, 0x33, 0xc0, 0, 0xff, 0, 0x10, 0x60, 0xf4 });
    md.init(&rom, .{});
    debug.md = md;
    defer app.shell.paused = false;
    try ask("?", "T05");
    try ask("p11", "00000200");
    try ask("pf", "00ff0000");
    try ask("m200,4", "70055280");
    try t.expectError(error.Unmapped, ask("m800000,2", ""));
    try ask("s", "T05");
    try ask("p0", "00000005");
    try ask("P0=000000ff", "OK");
    try ask("s", "T05");
    try ask("p0", "00000100");
    try ask("X200,1:p", "OK");
    try ask("M201,1:07", "OK");
    // battery ram is saved to its file after a change
    try ask("M200001,1:55", "OK");
    try t.expect(md.sram_dirty);
    try ask("P11=200", "OK");
    try ask("s", "T05");
    try ask("p0", "00000007");
    // linkers put work ram at $e0ff0000
    try ask("Z2,e0ff0010,2", "OK");
    try ask("Z0,204,2", "OK");
    try ask("Z0,204,2", "OK");
    try t.expectEqual(2, debug.breaks.n);
    try t.expectEqual(0xff0011, debug.breaks.list[0].hi);
    try ask("c", "later");
    try t.expect(running and !app.shell.paused);
    try ask("z0,204,2", "OK");
    try ask("z2,e0ff0010,2", "OK");
    try t.expectEqual(0, debug.breaks.n);
    // one made in the window at the same place, which only counts
    _ = debug.breaks.add(.{ .lo = 0x204, .hi = 0x204, .stops = false, .hits = 7 });
    try ask("Z0,204,2", "OK");
    try ask("s", "T05");
    try ask("z0,204,2", "OK");
    try t.expectEqual(1, debug.breaks.n);
    try t.expect(!debug.breaks.list[0].stops and debug.breaks.list[0].hits >= 7);
    debug.breaks.n = 0;
    try ask("vMustReplyEmpty", "");
    running = false;
}
