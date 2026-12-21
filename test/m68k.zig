// usage: test-m68k [dir] [name-filter] | test-m68k bench
// runs a 68000 test suite: SingleStepTests binary *.json.bin or TomHarte *.json.gz files, comparing
// registers, prefetch queue, ram, cycles and every bus transaction; bench measures raw core speed
const std = @import("std");
const core = @import("md");

const Tx = struct { kind: u8, addr: u32 = 0, data: u16 = 0, mask: u16 = 0xffff, len: u32 = 4 };
const max_tx = 512;

const TestBus = struct {
    mem: *[1 << 24]u8,
    tx: [max_tx]Tx = undefined,
    n: usize = 0,
    cycles: u64 = 0,
    record: bool = true,

    pub const tas_writeback = true;

    fn add(b: *TestBus, t: Tx) void {
        b.cycles += t.len;
        if (!b.record) return;
        if (t.kind == 'n' and b.n > 0 and b.tx[b.n - 1].kind == 'n') {
            b.tx[b.n - 1].len += t.len;
        } else if (b.n < max_tx) {
            b.tx[b.n] = t;
            b.n += 1;
        }
    }
    fn byteTx(kind: u8, a: u32, v: u8) Tx {
        return .{ .kind = kind, .addr = a, .data = @as(u16, v) * 0x101, .mask = if (a & 1 != 0) 0xff else 0xff00 };
    }
    pub fn read8(b: *TestBus, a: u32) u8 {
        b.add(byteTx('r', a, b.mem[a]));
        return b.mem[a];
    }
    pub fn read16(b: *TestBus, a: u32) u16 {
        const v = std.mem.readInt(u16, b.mem[a..][0..2], .big);
        b.add(.{ .kind = 'r', .addr = a, .data = v });
        return v;
    }
    pub fn write8(b: *TestBus, a: u32, v: u8) void {
        b.mem[a] = v;
        b.add(byteTx('w', a, v));
    }
    pub fn write16(b: *TestBus, a: u32, v: u16) void {
        std.mem.writeInt(u16, b.mem[a..][0..2], v, .big);
        b.add(.{ .kind = 'w', .addr = a, .data = v });
    }
    pub fn idle(b: *TestBus, n: u32) void {
        b.add(.{ .kind = 'n', .len = n });
    }
    pub fn ipl(_: *TestBus) u3 {
        return 0;
    }
    pub fn iack(b: *TestBus, _: u3) void {
        b.add(.{ .kind = 'n', .len = 4 });
    }
};

const Cpu = core.M68k(TestBus);

// registers in suite order: d0-d7 a0-a6 usp ssp sr pc
const reg_names = [_][]const u8{ "d0", "d1", "d2", "d3", "d4", "d5", "d6", "d7", "a0", "a1", "a2", "a3", "a4", "a5", "a6", "usp", "ssp", "sr", "pc" };
const State = struct { regs: [19]u32, pf: [2]u32, ram: []const [2]u32 }; // ram as (address, byte)
const Case = struct { name: []const u8, ini: State, fin: State, cycles: u32, tx: []const Tx };

// suite transactions with idle runs merged; address error cycles ("re"/"we") are idle time on our bus
fn addTx(list: *std.ArrayList(Tx), a: std.mem.Allocator, t: Tx) !void {
    if (t.kind == 'n' and list.items.len > 0 and list.items[list.items.len - 1].kind == 'n') {
        list.items[list.items.len - 1].len += t.len;
    } else try list.append(a, t);
}

const Bin = struct {
    buf: []const u8,
    pos: usize = 0,
    fn u(r: *Bin, comptime T: type) T {
        defer r.pos += @sizeOf(T);
        return std.mem.readInt(T, r.buf[r.pos..][0..@sizeOf(T)], .little);
    }
    fn state(r: *Bin, a: std.mem.Allocator) !State {
        r.pos += 8;
        var s: State = undefined;
        for (&s.regs) |*x| x.* = r.u(u32);
        s.pf = .{ r.u(u32), r.u(u32) };
        const ram = try a.alloc([2]u32, r.u(u32) * 2);
        var i: usize = 0;
        while (i < ram.len) : (i += 2) {
            const addr = r.u(u32);
            const w = r.u(u16);
            ram[i] = .{ addr, w >> 8 };
            ram[i + 1] = .{ addr + 1, w & 0xff };
        }
        s.ram = ram;
        return s;
    }
    fn case(r: *Bin, a: std.mem.Allocator) !Case {
        r.pos += 16;
        const nlen = r.u(u32);
        const name = r.buf[r.pos..][0..nlen];
        r.pos += nlen;
        const ini = try r.state(a);
        const fin = try r.state(a);
        r.pos += 8;
        const cycles = r.u(u32);
        var tx: std.ArrayList(Tx) = .empty;
        for (0..r.u(u32)) |_| {
            const kind = r.u(u8);
            var t: Tx = .{ .kind = 'n', .len = r.u(u32) };
            if (kind != 0) {
                _ = r.u(u32);
                const addr = r.u(u32);
                const data = r.u(u32);
                const uds = r.u(u32);
                const lds = r.u(u32);
                if (kind < 4) t = .{
                    .kind = if (kind == 1) 'w' else 'r',
                    .addr = addr,
                    .data = @truncate(data),
                    .mask = @as(u16, if (uds != 0) 0xff00 else 0) | @as(u16, if (lds != 0) 0xff else 0),
                };
            }
            try addTx(&tx, a, t);
        }
        return .{ .name = name, .ini = ini, .fin = fin, .cycles = cycles, .tx = tx.items };
    }
};

const JState = struct {
    d0: u32,
    d1: u32,
    d2: u32,
    d3: u32,
    d4: u32,
    d5: u32,
    d6: u32,
    d7: u32,
    a0: u32,
    a1: u32,
    a2: u32,
    a3: u32,
    a4: u32,
    a5: u32,
    a6: u32,
    usp: u32,
    ssp: u32,
    sr: u32,
    pc: u32,
    prefetch: [2]u32,
    ram: []const [2]u32,

    fn state(j: JState) State {
        var s: State = .{ .regs = undefined, .pf = j.prefetch, .ram = j.ram };
        inline for (reg_names, 0..) |n, i| s.regs[i] = @field(j, n);
        s.regs[18] +%= 4; // tomharte pc is the opcode address
        return s;
    }
};
const JCase = struct { name: []const u8, initial: JState, final: JState, length: u32, transactions: []const std.json.Value };

fn jsonCases(a: std.mem.Allocator, gz: []const u8) ![]Case {
    var in: std.Io.Reader = .fixed(gz);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var dec: std.compress.flate.Decompress = .init(&in, .gzip, &window);
    const text = try dec.reader.allocRemaining(a, .unlimited);
    const js = try std.json.parseFromSliceLeaky([]const JCase, a, text, .{ .ignore_unknown_fields = true });
    const cases = try a.alloc(Case, js.len);
    for (js, cases) |j, *c| {
        var tx: std.ArrayList(Tx) = .empty;
        for (j.transactions) |v| {
            const f = v.array.items;
            const kind = f[0].string[0];
            var t: Tx = .{ .kind = 'n', .len = @intCast(f[1].integer) };
            if (kind != 'n') {
                const addr: u32 = @intCast(f[3].integer);
                const data: u16 = @intCast(f[5].integer);
                t = if (f[4].string[1] == 'b') TestBus.byteTx(if (kind == 'w') 'w' else 'r', addr, @truncate(data)) else .{ .kind = if (kind == 'w') 'w' else 'r', .addr = addr, .data = data };
            }
            try addTx(&tx, a, t);
        }
        c.* = .{ .name = j.name, .ini = j.initial.state(), .fin = j.final.state(), .cycles = j.length, .tx = tx.items };
    }
    return cases;
}

fn regs(cpu: *const Cpu) [19]u32 {
    var g: [19]u32 = undefined;
    for (0..8) |i| g[i] = cpu.d[i];
    for (0..7) |i| g[8 + i] = cpu.a[i];
    const sup = cpu.sr & 0x2000 != 0;
    g[15] = if (sup) cpu.sp_alt else cpu.a[7];
    g[16] = if (sup) cpu.a[7] else cpu.sp_alt;
    g[17] = cpu.sr;
    g[18] = cpu.pc;
    return g;
}

fn printTx(label: []const u8, tx: []const Tx) void {
    std.debug.print("    {s}:", .{label});
    for (tx) |t| {
        if (t.kind == 'n') std.debug.print(" n{d}", .{t.len}) else std.debug.print(" {c}:{x}={x}", .{ t.kind, t.addr, t.data & t.mask });
    }
    std.debug.print("\n", .{});
}

// runs one case, prints the mismatch details when verbose
fn run(c: Case, bus: *TestBus, verbose: bool) bool {
    const mem = bus.mem;
    for (c.ini.ram) |r| mem[r[0]] = @truncate(r[1]);
    defer {
        for (c.ini.ram) |r| mem[r[0]] = 0;
        for (c.fin.ram) |r| mem[r[0]] = 0;
        for (bus.tx[0..bus.n]) |t| if (t.kind == 'w') @memset(mem[t.addr & 0xfffffe ..][0..2], 0);
    }
    var cpu: Cpu = .{};
    const g = c.ini.regs;
    for (0..8) |i| cpu.d[i] = g[i];
    for (0..7) |i| cpu.a[i] = g[8 + i];
    cpu.sr = @truncate(g[17]);
    const sup = cpu.sr & 0x2000 != 0;
    cpu.a[7] = if (sup) g[16] else g[15];
    cpu.sp_alt = if (sup) g[15] else g[16];
    cpu.pc = g[18];
    cpu.ird = @truncate(c.ini.pf[0]);
    cpu.irc = @truncate(c.ini.pf[1]);
    bus.n = 0;
    bus.cycles = 0;
    cpu.step(bus);

    const got = regs(&cpu);
    var what: ?[]const u8 = null;
    for (got, c.fin.regs, reg_names) |x, e, n| if (x != e) {
        if (verbose) std.debug.print("  {s} exp {x} got {x}\n", .{ n, e, x });
        what = n;
        break;
    };
    if (what == null and (cpu.ird != c.fin.pf[0] or cpu.irc != c.fin.pf[1])) what = "prefetch";
    if (what == null) for (c.fin.ram) |r| if (mem[r[0]] != r[1]) {
        what = "ram";
        break;
    };
    if (what == null and bus.cycles != c.cycles) what = "cycles";
    if (what == null and bus.n != c.tx.len) what = "transactions";
    if (what == null) for (c.tx, bus.tx[0..bus.n]) |e, a| {
        if (e.kind != a.kind or e.len != a.len or (e.kind != 'n' and ((e.addr ^ a.addr) & 0xfffffe != 0 or (e.data ^ a.data) & e.mask != 0))) {
            what = "transactions";
            break;
        }
    };
    const w = what orelse return true;
    if (verbose) {
        std.debug.print("  FAIL {s}: {s} (cycles exp {d} got {d})\n    initial:", .{ c.name, w, c.cycles, bus.cycles });
        for (reg_names, g) |n, v| std.debug.print(" {s}={x}", .{ n, v });
        std.debug.print(" pf={x},{x}\n", .{ c.ini.pf[0], c.ini.pf[1] });
        printTx("exp", c.tx);
        printTx("got", bus.tx[0..bus.n]);
    }
    return false;
}

// lea $10000,a0; lea $20000,a1; move.w #255,d4; then a loop of moves, alu, shifts, branches, jsr/rts and dbra
const bench_code = [_]u16{
    0x41f9, 0x0001, 0x0000, 0x43f9, 0x0002, 0x0000, 0x383c, 0x00ff, 0x3218, 0xd481, 0xb543, 0xe78a, 0x2302, 0x3a28, 0x0002, 0x0245,
    0x0ff0, 0xb245, 0x6702, 0x5246, 0x4a10, 0x6602, 0x1086, 0x4eba, 0x000a, 0x51cc, 0xffdc, 0x6000, 0xffc8, 0x4843, 0x4e75,
};

fn bench(io: std.Io, bus: *TestBus) void {
    const mem = bus.mem;
    bus.record = false;
    std.mem.writeInt(u32, mem[0..4], 0x8000, .big);
    std.mem.writeInt(u32, mem[4..8], 0x400, .big);
    for (bench_code, 0..) |w, i| std.mem.writeInt(u16, mem[0x400 + i * 2 ..][0..2], w, .big);
    var cpu: Cpu = .{};
    cpu.reset(bus);
    const n = 50_000_000;
    const t0 = std.Io.Clock.awake.now(io);
    for (0..n) |_| cpu.step(bus);
    const s = @as(f64, @floatFromInt(t0.durationTo(std.Io.Clock.awake.now(io)).nanoseconds)) / 1e9;
    std.debug.print("bench: {d} instr in {d:.3} s, {d:.1} M instr/s, {d:.1}x real time at 7.67 MHz\n", .{
        n, s, n / s / 1e6, @as(f64, @floatFromInt(bus.cycles)) / 7.67e6 / s,
    });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const io = init.io;
    const gpa = init.gpa;
    var bus: TestBus = .{ .mem = try gpa.create([1 << 24]u8) };
    @memset(bus.mem, 0);
    if (args.len > 1 and std.mem.eql(u8, args[1], "bench")) return bench(io, &bus);
    const path = if (args.len > 1) args[1] else "refs/tests/m68000/v1";
    const filter = if (args.len > 2) args[2] else "";

    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if ((std.mem.endsWith(u8, e.name, ".json.bin") or std.mem.endsWith(u8, e.name, ".json.gz")) and std.mem.indexOf(u8, e.name, filter) != null)
            try names.append(gpa, try init.arena.allocator().dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    var total: usize = 0;
    var passed: usize = 0;
    for (names.items) |name| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const buf = try dir.readFileAlloc(io, name, a, .limited(64 << 20));
        var cases: []Case = undefined;
        if (std.mem.endsWith(u8, name, ".gz")) cases = try jsonCases(a, buf) else {
            var r: Bin = .{ .buf = buf, .pos = 4 };
            cases = try a.alloc(Case, r.u(u32));
            for (cases) |*c| c.* = try r.case(a);
        }
        var ok: usize = 0;
        var first: ?Case = null;
        for (cases) |c| {
            if (run(c, &bus, false)) ok += 1 else if (first == null) first = c;
        }
        if (first) |c| _ = run(c, &bus, true);
        std.debug.print("{s}: {d}/{d}\n", .{ name, ok, cases.len });
        total += cases.len;
        passed += ok;
    }
    std.debug.print("total {d}/{d} ({d:.3}%)\n", .{ passed, total, @as(f64, @floatFromInt(passed)) * 100 / @as(f64, @floatFromInt(@max(total, 1))) });
}
