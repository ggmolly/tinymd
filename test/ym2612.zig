// differential test of src/ym2612.zig against the original Nuked-OPN2 c code, plus speed and output range
const std = @import("std");
const core = @import("md");
const c = @import("c");

const segments = 24;
const segment_cycles = 1 << 21;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    c.OPN2_SetChipType(c.ym3438_mode_ym2612 | c.ym3438_mode_readmode);
    var prng = std.Random.DefaultPrng.init(0x2612);
    const r = prng.random();
    var ref: c.ym3438_t = undefined;
    var ym: core.Ym2612 = .{};
    var buf: [2]i16 = undefined;
    var reads: u64 = 0;
    var writes: u64 = 0;
    var active: u64 = 0;
    for (0..segments) |seg| {
        c.OPN2_Reset(&ref);
        ym.reset();
        const gap: u32 = @as(u32, 2) << @intCast(seg % 12);
        var data_port: ?u2 = null;
        for (0..segment_cycles) |i| {
            if (r.uintLessThan(u32, gap) == 0) {
                const port, const v = if (data_port) |p| .{ p, value(r) } else addr(r);
                data_port = if (data_port == null) port | 1 else null;
                c.OPN2_Write(&ref, port, v);
                ym.write(port, v);
                writes += 1;
            }
            c.OPN2_Clock(&ref, &buf);
            const out = ym.clock();
            active += @intFromBool(@abs(out[0]) > 3);
            if (out[0] != buf[0] or out[1] != buf[1]) {
                std.debug.print("segment {d} cycle {d}: got {any} expected {any}\n", .{ seg, i, out, buf });
                return error.Mismatch;
            }
            if (r.uintLessThan(u32, 8) == 0) {
                const p = r.int(u2);
                const got = ym.read(p);
                const exp = c.OPN2_Read(&ref, p);
                reads += 1;
                if (got != exp) {
                    std.debug.print("segment {d} cycle {d}: read {d} got {x} expected {x}\n", .{ seg, i, p, got, exp });
                    return error.Mismatch;
                }
            }
        }
    }
    std.debug.print("ym2612: {d} cycles ({d} with sound), {d} writes, {d} reads bit-exact\n", .{ segments * segment_cycles, active, writes, reads });

    // full volume: all channels algorithm 7, tl 0, all operators keyed on
    ym.reset();
    c.OPN2_Reset(&ref);
    var lo: i32 = 0;
    var hi: i32 = 0;
    const loud = [_][2]u8{ .{ 0x22, 0 }, .{ 0x2b, 0 } } ++ patch();
    for (loud) |w| inline for (.{ 0, 2 }) |bank| {
        pokeBoth(&ym, &ref, bank, w);
    };
    for (0..6) |ch| pokeBoth(&ym, &ref, 0, .{ 0x28, @intCast(0xf0 | ch + ch / 3) });
    var sum: [2]i32 = .{ 0, 0 };
    for (0..24 * 200000) |i| {
        const out = ym.clock();
        sum[0] += out[0];
        sum[1] += out[1];
        if (i % 24 == 23) {
            lo = @min(lo, sum[0], sum[1]);
            hi = @max(hi, sum[0], sum[1]);
            sum = .{ 0, 0 };
        }
    }
    std.debug.print("full volume 24-cycle sum range: {d}..{d}\n", .{ lo, hi });

    // speed, same loaded state for both
    for (0..2) |_| {
        const n = 50_000_000;
        var acc: i32 = 0;
        var t = std.Io.Timestamp.now(io, .awake);
        for (0..n) |_| acc +%= ym.clock()[0];
        const zig_ns = t.untilNow(io, .awake).toNanoseconds();
        t = std.Io.Timestamp.now(io, .awake);
        for (0..n) |_| {
            c.OPN2_Clock(&ref, &buf);
            acc +%= buf[0];
        }
        const c_ns = t.untilNow(io, .awake).toNanoseconds();
        std.debug.print("speed: zig {d} Mclk/s, c {d} Mclk/s ({d})\n", .{ @divTrunc(n * 1000, zig_ns), @divTrunc(n * 1000, c_ns), acc });
    }

    var psg: core.Psg = .{};
    for ([_]u8{ 0x80, 0x00, 0x90, 0xa0, 0x00, 0xb0, 0xc0, 0x00, 0xd0, 0xe7, 0xf0 }) |v| psg.write(v);
    var plo: i16 = 0;
    var phi: i16 = 0;
    for (0..100000) |_| {
        const s = psg.tick();
        plo = @min(plo, s);
        phi = @max(phi, s);
    }
    std.debug.print("psg full volume range: {d}..{d}\n", .{ plo, phi });
}

fn pokeBoth(ym: *core.Ym2612, ref: *c.ym3438_t, bank: u2, w: [2]u8) void {
    var buf: [2]i16 = undefined;
    for ([2]u2{ bank, bank | 1 }, w) |p, v| {
        ym.write(p, v);
        c.OPN2_Write(ref, p, v);
        for (0..32) |_| {
            _ = ym.clock();
            c.OPN2_Clock(ref, &buf);
        }
    }
}

fn patch() [3 * (4 * 4 + 4)][2]u8 {
    var p: [3 * (4 * 4 + 4)][2]u8 = undefined;
    var n: usize = 0;
    for (0..3) |ch| {
        for ([_]u8{ 0x30, 0x40, 0x50, 0x80 }, [_]u8{ 0x01, 0x00, 0x1f, 0x0f }) |reg, v| for (0..4) |op| {
            p[n] = .{ @intCast(reg + op * 4 + ch), v };
            n += 1;
        };
        for ([_]u8{ 0xb0, 0xb4, 0xa4, 0xa0 }, [_]u8{ 0x07, 0xc0, 0x22, 0x69 }) |reg, v| {
            p[n] = .{ @intCast(reg + ch), v };
            n += 1;
        }
    }
    return p;
}

// mostly meaningful registers, sometimes test registers or anything
fn addr(r: std.Random) struct { u2, u8 } {
    const bank: u2 = if (r.boolean()) 0 else 2;
    const reg: u8 = switch (r.uintLessThan(u8, 100)) {
        0 => 0x21,
        1 => 0x2c,
        2...6 => 0x27,
        7...9 => 0x22,
        10...14 => 0x24 + r.uintLessThan(u8, 3),
        15...34 => 0x28,
        35...44 => 0x2a,
        45...47 => 0x2b,
        48...79 => 0x30 + r.uintLessThan(u8, 0x70),
        80...97 => 0xa0 + r.uintLessThan(u8, 0x18),
        else => r.int(u8),
    };
    return .{ bank, reg };
}

fn value(r: std.Random) u8 {
    // test registers are dangerous, keep them mostly cleared
    return if (r.uintLessThan(u8, 4) == 0) 0 else r.int(u8);
}
