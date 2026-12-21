// usage: test-z80 [dir] [filter]
// runs the SingleStepTests z80 json suite, then zexdoc and zexall from refs/tests/zexall
const std = @import("std");
const Z80 = @import("md").Z80;

const Bus = struct {
    ram: [0x10000]u8 = @splat(0),
    t: u64 = 0,
    ports: []const std.json.Value = &.{},
    port_i: usize = 0,
    port_bad: bool = false,

    pub fn fetch(b: *Bus, a: u16) u8 {
        b.t += 4;
        return b.ram[a];
    }
    pub fn read(b: *Bus, a: u16) u8 {
        b.t += 3;
        return b.ram[a];
    }
    pub fn write(b: *Bus, a: u16, v: u8) void {
        b.t += 3;
        b.ram[a] = v;
    }
    pub fn in(b: *Bus, port: u16) u8 {
        b.t += 4;
        const e = b.nextPort(port, 'r') orelse return 0xff;
        return @intCast(e.array.items[1].integer);
    }
    pub fn out(b: *Bus, port: u16, v: u8) void {
        b.t += 4;
        const e = b.nextPort(port, 'w') orelse return;
        if (e.array.items[1].integer != v) b.port_bad = true;
    }
    fn nextPort(b: *Bus, p: u16, kind: u8) ?std.json.Value {
        if (b.port_i >= b.ports.len) return null;
        const e = b.ports[b.port_i];
        b.port_i += 1;
        const it = e.array.items;
        if (it[0].integer != p or it[2].string[0] != kind) b.port_bad = true;
        return e;
    }
    pub fn idle(b: *Bus, t: u32) void {
        b.t += t;
    }
    pub fn int(_: *Bus) bool {
        return false;
    }
};

const State = struct {
    pc: u16,
    sp: u16,
    a: u8,
    b: u8,
    c: u8,
    d: u8,
    e: u8,
    f: u8,
    h: u8,
    l: u8,
    i: u8,
    r: u8,
    ei: u1,
    wz: u16,
    ix: u16,
    iy: u16,
    af_: u16,
    bc_: u16,
    de_: u16,
    hl_: u16,
    im: u2,
    p: u1,
    q: u8,
    iff1: u1,
    iff2: u1,
    ram: []const [2]u16,
};
const Test = struct {
    name: []const u8,
    initial: State,
    final: State,
    cycles: []const std.json.Value,
    ports: []const std.json.Value = &.{},
};

const Cpu = Z80(Bus);
const regs = "bcdehlfa";

fn load(cpu: *Cpu, bus: *Bus, s: State) void {
    cpu.* = .{};
    inline for (regs, 0..) |n, k| cpu.r[k] = @field(s, &.{n});
    inline for (.{ s.ix, s.iy }, 0..) |v, k| {
        cpu.r[8 + 2 * k] = @truncate(v >> 8);
        cpu.r[9 + 2 * k] = @truncate(v);
    }
    inline for (.{ s.bc_, s.de_, s.hl_, s.af_ }, 0..) |v, k| {
        cpu.alt[2 * k] = @truncate(v >> 8);
        cpu.alt[2 * k + 1] = @truncate(v);
    }
    std.mem.swap(u8, &cpu.alt[6], &cpu.alt[7]); // af' is stored f, a
    cpu.pc = s.pc;
    cpu.sp = s.sp;
    cpu.wz = s.wz;
    cpu.i = s.i;
    cpu.rfsh = s.r;
    cpu.im = s.im;
    cpu.iff1 = s.iff1 == 1;
    cpu.iff2 = s.iff2 == 1;
    cpu.ei = s.ei == 1;
    cpu.p = s.p == 1;
    cpu.q = s.q;
    for (s.ram) |e| bus.ram[e[0]] = @intCast(e[1]);
}

fn save(cpu: *const Cpu) State {
    var s: State = undefined;
    inline for (regs, 0..) |n, k| @field(s, &.{n}) = cpu.r[k];
    const pair = struct {
        fn f(r: []const u8, k: usize) u16 {
            return @as(u16, r[k]) << 8 | r[k + 1];
        }
    }.f;
    s.ix = pair(&cpu.r, 8);
    s.iy = pair(&cpu.r, 10);
    s.bc_ = pair(&cpu.alt, 0);
    s.de_ = pair(&cpu.alt, 2);
    s.hl_ = pair(&cpu.alt, 4);
    s.af_ = @as(u16, cpu.alt[7]) << 8 | cpu.alt[6];
    s.pc = cpu.pc;
    s.sp = cpu.sp;
    s.wz = cpu.wz;
    s.i = cpu.i;
    s.r = cpu.rfsh;
    s.im = cpu.im;
    s.iff1 = @intFromBool(cpu.iff1);
    s.iff2 = @intFromBool(cpu.iff2);
    s.ei = @intFromBool(cpu.ei);
    s.p = @intFromBool(cpu.p);
    s.q = cpu.q;
    s.ram = &.{};
    return s;
}

// returns the name of the first mismatching field
fn check(t: *const Test, cpu: *const Cpu, bus: *const Bus) ?[]const u8 {
    const got = save(cpu);
    inline for (comptime std.meta.fieldNames(State)) |fl| {
        if (comptime std.mem.eql(u8, fl, "ram")) continue;
        if (@field(got, fl) != @field(t.final, fl)) return fl;
    }
    for (t.final.ram) |e| if (bus.ram[e[0]] != e[1]) return "ram";
    if (bus.t != t.cycles.len) return "cycles";
    if (bus.port_bad or bus.port_i != t.ports.len) return "ports";
    return null;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const path = if (args.len > 1) args[1] else "refs/tests/z80/v1";
    const filter = if (args.len > 2) args[2] else "";
    const bus = try gpa.create(Bus);
    var cpu: Cpu = .{};

    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| if (std.mem.endsWith(u8, e.name, ".json") and std.mem.indexOf(u8, e.name, filter) != null)
        try names.append(gpa, try init.arena.allocator().dupe(u8, e.name));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);

    var pass: usize = 0;
    var total: usize = 0;
    var bad_files: usize = 0;
    for (names.items) |name| {
        const text = try dir.readFileAlloc(io, name, gpa, .limited(64 << 20));
        defer gpa.free(text);
        const parsed = try std.json.parseFromSlice([]Test, gpa, text, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        var fails: usize = 0;
        for (parsed.value) |*t| {
            bus.* = .{ .ports = t.ports };
            load(&cpu, bus, t.initial);
            cpu.step(bus);
            total += 1;
            if (check(t, &cpu, bus)) |field| {
                if (fails < 2) std.debug.print("FAIL {s}: {s} (got pc {x} f {x}, want pc {x} f {x}, t {d}/{d})\n", .{ t.name, field, cpu.pc, cpu.r[6], t.final.pc, t.final.f, bus.t, t.cycles.len });
                fails += 1;
            } else pass += 1;
        }
        if (fails > 0) bad_files += 1;
    }
    std.debug.print("singlesteptests: {d}/{d} passed, {d} files with failures\n", .{ pass, total, bad_files });
    if (filter.len > 0) return;
    for ([_][]const u8{ "zexdoc", "zexall" }) |n| try zex(io, gpa, bus, n);
}

// cp/m shim: bdos at 5 prints (c=2 char in e, c=9 '$' string at de), jump to 0 ends the run
fn zex(io: std.Io, gpa: std.mem.Allocator, bus: *Bus, name: []const u8) !void {
    var buf: [64]u8 = undefined;
    const com = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.bufPrint(&buf, "refs/tests/zexall/{s}.com", .{name}), gpa, .limited(1 << 16));
    defer gpa.free(com);
    bus.* = .{};
    @memcpy(bus.ram[0x100..][0..com.len], com);
    bus.ram[5] = 0xc3; // jp 0xf000, where a ret waits; (6) doubles as the top of memory
    bus.ram[7] = 0xf0;
    bus.ram[0xf000] = 0xc9;
    var cpu: Cpu = .{};
    cpu.pc = 0x100;
    var errors: usize = 0;
    var line: [256]u8 = undefined;
    var len: usize = 0;
    std.debug.print("{s}:\n", .{name});
    while (cpu.pc != 0) {
        if (cpu.pc == 5) {
            const e = [1]u8{cpu.r[3]};
            const chars: []const u8 = if (cpu.r[1] == 2) &e else if (cpu.r[1] == 9)
                std.mem.sliceTo(bus.ram[@as(u16, cpu.r[2]) << 8 | cpu.r[3] ..], '$')
            else
                "";
            for (chars) |ch| {
                if (ch == '\n') {
                    std.debug.print("{s}\n", .{line[0..len]});
                    if (std.mem.indexOf(u8, line[0..len], "ERROR") != null) errors += 1;
                    len = 0;
                } else if (ch != '\r' and len < line.len) {
                    line[len] = ch;
                    len += 1;
                }
            }
        }
        cpu.step(bus);
    }
    std.debug.print("{s}: {d} errors, {d} T-states\n", .{ name, errors, bus.t });
}
