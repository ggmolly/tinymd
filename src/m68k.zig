const std = @import("std");

fn sext(v: anytype) u32 {
    const I = @Int(.signed, @bitSizeOf(@TypeOf(v)));
    return @bitCast(@as(i32, @as(I, @bitCast(v))));
}

fn msb(comptime T: type) T {
    return 1 << (@bitSizeOf(T) - 1);
}

fn Size(comptime s: u2) type {
    return switch (s) {
        0 => u8,
        1 => u16,
        else => u32,
    };
}

// addressing mode classes as bitmasks over: dn an (an) (an)+ -(an) d16 d8 abs.w abs.l d16pc d8pc imm
const ea_all = 0xfff;
const ea_data = 0xffd;
const ea_alt = 0x1ff;
const ea_dalt = 0x1fd;
const ea_malt = 0x1fc;
const ea_ctrl = 0x7e4;

fn eaOk(mode: u3, reg: u3, mask: u12) bool {
    const i: u4 = if (mode < 7) mode else if (reg < 5) @as(u4, 7) + reg else return false;
    return mask >> i & 1 != 0;
}

const Alu = enum { add, sub, addx, subx, cmp, and_, or_, eor, neg, negx, not, clr, tst };
const imm_ops = [_]Alu{ .or_, .and_, .sub, .add, .tst, .eor, .cmp }; // by opcode bits 11-9, 4 is unused
const unary_ops = [_]Alu{ .negx, .clr, .neg, .not, .tst, .tst };

pub fn M68k(comptime Bus: type) type {
    return struct {
        const Cpu = @This();
        const Fault = error{AddressError};
        const C = 1;
        const V = 2;
        const Z = 4;
        const N = 8;
        const X = 16;
        const S = 0x2000;
        const T = 0x8000;

        d: [8]u32 = @splat(0),
        a: [8]u32 = @splat(0), // a[7] is the active stack pointer
        sp_alt: u32 = 0, // inactive stack pointer: usp in supervisor mode, ssp in user mode
        sr: u16 = 0x2700,
        pc: u32 = 0, // address of the next prefetch, opcode address + 4
        ird: u16 = 0,
        irc: u16 = 0,
        state: enum(u8) { run, stopped, halted } = .run,
        last_ipl: u3 = 0,
        ipl: u3 = 0, // level sampled 4 clocks before the latest boundary
        prog: bool = false, // the current operand is pc relative (program space)
        fault_addr: u32 = 0,
        fault_info: u16 = 0,
        ipc: u32 = 0, // pc value pushed by an address error, follows the microcode pc register
        pi_reg: u3 = 0, // last (an)+ increment, undone when its access faults
        pi_n: u32 = 0,
        trace: bool = false, // trace exception pending for the next step
        bus: *Bus = undefined,

        pub fn reset(cpu: *Cpu, bus: *Bus) void {
            cpu.bus = bus;
            cpu.state = .run;
            cpu.trace = false;
            cpu.setSr(0x2700);
            bus.idle(14);
            cpu.a[7] = cpu.rd(u32, 0) catch unreachable;
            cpu.fill(cpu.rd(u32, 4) catch unreachable, 2) catch {
                cpu.state = .halted;
            };
        }

        pub fn step(cpu: *Cpu, bus: *Bus) void {
            cpu.bus = bus;
            if (cpu.state == .halted) return bus.idle(4);
            if (cpu.trace) {
                cpu.trace = false;
                return cpu.trap(9, cpu.pc -% 4) catch cpu.addressError();
            }
            const lvl = cpu.ipl;
            const nmi = lvl == 7 and cpu.last_ipl != 7;
            cpu.last_ipl = lvl;
            if (lvl > (cpu.sr >> 8 & 7) or nmi) {
                const ret = if (cpu.state == .stopped) cpu.pc else cpu.pc -% 4;
                cpu.state = .run;
                cpu.idle(6);
                return cpu.exception(@as(u8, lvl) + 24, ret, lvl) catch cpu.addressError();
            }
            if (cpu.state == .stopped) return cpu.idle(4);
            cpu.trace = cpu.sr & T != 0;
            cpu.prog = false;
            cpu.ipc = cpu.pc -% 2;
            cpu.pi_n = 0;
            cpu.exec(cpu.ird) catch return cpu.addressError();
        }

        // bus access

        fn check(cpu: *Cpu, addr: u32, comptime write: bool, prog: bool) Fault!void {
            if (addr & 1 == 0) return;
            cpu.fault_addr = addr;
            cpu.fault_info = @as(u16, if (write) 0 else 0x10) | @as(u16, if (prog) 2 else 1) | (cpu.sr >> 11 & 4);
            cpu.a[cpu.pi_reg] -%= cpu.pi_n;
            cpu.bus.idle(4);
            return error.AddressError;
        }

        fn rd(cpu: *Cpu, comptime W: type, addr: u32) Fault!W {
            switch (W) {
                u8 => return cpu.cycle().read8(addr & 0xffffff),
                u16 => {
                    try cpu.check(addr, false, cpu.prog);
                    return cpu.cycle().read16(addr & 0xffffff);
                },
                else => {
                    const hi: u32 = try cpu.rd(u16, addr);
                    return hi << 16 | try cpu.rd(u16, addr +% 2);
                },
            }
        }

        // long writes go high word first, unless lo_first (read-modify-write and predecrement)
        fn wr(cpu: *Cpu, comptime W: type, addr: u32, v: W, lo_first: bool) Fault!void {
            switch (W) {
                u8 => cpu.cycle().write8(addr & 0xffffff, v),
                u16 => {
                    try cpu.check(addr, true, false);
                    cpu.cycle().write16(addr & 0xffffff, v);
                },
                else => if (lo_first) {
                    try cpu.wr(u16, addr +% 2, @truncate(v), false);
                    try cpu.wr(u16, addr, @truncate(v >> 16), false);
                } else {
                    try cpu.wr(u16, addr, @truncate(v >> 16), false);
                    try cpu.wr(u16, addr +% 2, @truncate(v), false);
                },
            }
        }

        // consume irc and refill it from pc (np)
        fn fetch(cpu: *Cpu) Fault!u16 {
            const w = cpu.irc;
            try cpu.check(cpu.pc, false, true);
            cpu.irc = cpu.cycle().read16(cpu.pc & 0xffffff);
            cpu.pc +%= 2;
            return w;
        }

        fn fetch32(cpu: *Cpu) Fault!u32 {
            const hi: u32 = try cpu.fetch();
            return hi << 16 | try cpu.fetch();
        }

        fn prefetch(cpu: *Cpu) Fault!void {
            cpu.ird = try cpu.fetch();
        }

        // refill the whole queue from addr, with `gap` idle cycles between the two reads
        fn fill(cpu: *Cpu, addr: u32, gap: u32) Fault!void {
            cpu.pc = addr;
            _ = try cpu.fetch();
            cpu.idle(gap);
            try cpu.prefetch();
        }

        fn idle(cpu: *Cpu, n: u32) void {
            if (n < 4) return if (n != 0) cpu.bus.idle(n);
            cpu.bus.idle(n - 4);
            cpu.cycle().idle(4);
        }

        // ipl reaches the interrupt latch ~3.5 clocks before the boundary (fx68k: 2 phi2
        // synchronizer stages, latched at t3 of the last microcycle), so sample it 4 clocks early
        fn cycle(cpu: *Cpu) *Bus {
            cpu.ipl = cpu.bus.ipl();
            return cpu.bus;
        }

        fn setSr(cpu: *Cpu, v: u16) void {
            if ((v ^ cpu.sr) & S != 0) std.mem.swap(u32, &cpu.a[7], &cpu.sp_alt);
            cpu.sr = v & 0xa71f;
        }

        fn push(cpu: *Cpu, v: u32) Fault!void {
            cpu.a[7] -%= 4;
            try cpu.wr(u32, cpu.a[7], v, false);
        }

        fn pop(cpu: *Cpu, comptime W: type) Fault!W {
            const v = try cpu.rd(W, cpu.a[7]);
            cpu.a[7] +%= @max(2, @sizeOf(W));
            return v;
        }

        // effective address

        // brief extension word: base + d8 + xn
        fn index(cpu: *Cpu, base: u32, w: u16) u32 {
            const x = if (w & 0x8000 != 0) cpu.a[w >> 12 & 7] else cpu.d[w >> 12 & 7];
            return base +% (if (w & 0x800 != 0) x else sext(@as(u16, @truncate(x)))) +% sext(@as(u8, @truncate(w)));
        }

        fn incr(comptime W: type, reg: u3) u32 {
            return if (W == u8 and reg == 7) 2 else @sizeOf(W);
        }

        fn ea(cpu: *Cpu, comptime W: type, mode: u3, reg: u3) Fault!u32 {
            cpu.pi_n = 0;
            switch (mode) {
                2 => return cpu.a[reg],
                3 => {
                    // only long accesses leave (an) unchanged when they fault
                    cpu.pi_reg = reg;
                    cpu.pi_n = if (W == u32) 4 else 0;
                    defer cpu.a[reg] +%= incr(W, reg);
                    return cpu.a[reg];
                },
                4 => {
                    cpu.idle(2);
                    if (W != u32) cpu.ipc +%= 2;
                    cpu.a[reg] -%= incr(W, reg);
                    return cpu.a[reg];
                },
                5 => return cpu.a[reg] +% sext(try cpu.fetch()),
                6 => {
                    cpu.idle(2);
                    return cpu.index(cpu.a[reg], try cpu.fetch());
                },
                else => switch (reg) {
                    0 => {
                        cpu.ipc +%= 2;
                        return sext(try cpu.fetch());
                    },
                    1 => {
                        cpu.ipc +%= 4;
                        return cpu.fetch32();
                    },
                    2 => {
                        cpu.prog = true;
                        const base = cpu.pc -% 2;
                        return base +% sext(try cpu.fetch());
                    },
                    else => {
                        cpu.prog = true;
                        cpu.idle(2);
                        return cpu.index(cpu.pc -% 2, try cpu.fetch());
                    },
                },
            }
        }

        fn imm(cpu: *Cpu, comptime W: type) Fault!W {
            cpu.ipc +%= @max(2, @sizeOf(W));
            return if (W == u32) cpu.fetch32() else @truncate(try cpu.fetch());
        }

        fn src(cpu: *Cpu, comptime W: type, mode: u3, reg: u3) Fault!W {
            return switch (mode) {
                0 => @truncate(cpu.d[reg]),
                1 => @truncate(cpu.a[reg]),
                else => if (mode == 7 and reg == 4) cpu.imm(W) else cpu.rd(W, try cpu.ea(W, mode, reg)),
            };
        }

        fn setD(cpu: *Cpu, comptime W: type, reg: u3, v: W) void {
            cpu.d[reg] = cpu.d[reg] & ~@as(u32, std.math.maxInt(W)) | v;
        }

        // flags

        fn nz(v: anytype) u16 {
            return @as(u16, @intFromBool(v == 0)) << 2 | @as(u16, @intFromBool(v & msb(@TypeOf(v)) != 0)) << 3;
        }

        fn logic(cpu: *Cpu, v: anytype) @TypeOf(v) {
            cpu.sr = cpu.sr & 0xfff0 | nz(v);
            return v;
        }

        fn arith(cpu: *Cpu, comptime W: type, comptime sub: bool, comptime x: bool, comptime setx: bool, d: W, s: W) W {
            const xin: W = if (x) @intCast(cpu.sr >> 4 & 1) else 0;
            const r1 = if (sub) @subWithOverflow(d, s) else @addWithOverflow(d, s);
            const r2 = if (sub) @subWithOverflow(r1[0], xin) else @addWithOverflow(r1[0], xin);
            const r = r2[0];
            const c: u16 = r1[1] | r2[1];
            const v = (if (sub) (d ^ s) & (d ^ r) else ~(d ^ s) & (d ^ r)) & msb(W) != 0;
            var f = c | @as(u16, @intFromBool(v)) << 1 | nz(r);
            if (x) f = f & ~@as(u16, Z) | (if (r == 0) cpu.sr & Z else 0);
            cpu.sr = if (setx) cpu.sr & 0xffe0 | f | c << 4 else cpu.sr & 0xfff0 | f;
            return r;
        }

        fn alu(cpu: *Cpu, comptime W: type, comptime k: Alu, d: W, s: W) W {
            return switch (k) {
                .add => cpu.arith(W, false, false, true, d, s),
                .sub => cpu.arith(W, true, false, true, d, s),
                .addx => cpu.arith(W, false, true, true, d, s),
                .subx => cpu.arith(W, true, true, true, d, s),
                .cmp => cpu.arith(W, true, false, false, d, s),
                .neg => cpu.arith(W, true, false, true, 0, d),
                .negx => cpu.arith(W, true, true, true, 0, d),
                .and_ => cpu.logic(d & s),
                .or_ => cpu.logic(d | s),
                .eor => cpu.logic(d ^ s),
                .not => cpu.logic(~d),
                .clr => cpu.logic(@as(W, 0)),
                .tst => cpu.logic(d),
            };
        }

        // <ea> op= s, as read-modify-write with the exact queue/bus order
        fn modify(cpu: *Cpu, comptime W: type, comptime k: Alu, mode: u3, reg: u3, s: W) Fault!void {
            const writes = k != .cmp and k != .tst;
            if (mode == 0) {
                const r = cpu.alu(W, k, @truncate(cpu.d[reg]), s);
                try cpu.prefetch();
                if (writes) cpu.setD(W, reg, r);
                if (W == u32) cpu.idle(switch (k) {
                    .tst => 0,
                    .cmp, .neg, .negx, .not, .clr => 2,
                    else => 4,
                });
            } else {
                const addr = try cpu.ea(W, mode, reg);
                const r = cpu.alu(W, k, try cpu.rd(W, addr), s);
                try cpu.prefetch();
                if (writes) try cpu.wr(W, addr, r, true);
            }
        }

        fn cond(cpu: *Cpu, cc: u4) bool {
            const f = cpu.sr;
            const c = f & C != 0;
            const v = f & V != 0;
            const z = f & Z != 0;
            const n = f & N != 0;
            const t = switch (cc >> 1) {
                0 => true,
                1 => !c and !z,
                2 => !c,
                3 => !z,
                4 => !v,
                5 => !n,
                6 => n == v,
                else => n == v and !z,
            };
            return t != (cc & 1 != 0);
        }

        // exceptions

        // group 1/2 frame, interrupts acknowledge after pushing the low pc word
        fn exception(cpu: *Cpu, vec: u8, ret: u32, lvl: ?u3) Fault!void {
            const old = cpu.sr;
            var sr = (old | S) & ~@as(u16, T);
            if (lvl) |l| sr = sr & ~@as(u16, 0x700) | @as(u16, l) << 8;
            cpu.setSr(sr);
            cpu.a[7] -%= 6;
            try cpu.wr(u16, cpu.a[7] +% 4, @truncate(ret), false);
            if (lvl) |l| {
                cpu.bus.iack(l);
                cpu.idle(4);
            }
            try cpu.wr(u16, cpu.a[7], old, false);
            try cpu.wr(u16, cpu.a[7] +% 2, @truncate(ret >> 16), false);
            cpu.prog = false;
            try cpu.fill(try cpu.rd(u32, @as(u32, vec) * 4), 2);
        }

        fn trap(cpu: *Cpu, vec: u8, ret: u32) Fault!void {
            cpu.idle(4);
            try cpu.exception(vec, ret, null);
        }

        // illegal, privilege and line a/f exceptions are not traced
        fn illegal(cpu: *Cpu, vec: u8) Fault!void {
            cpu.trace = false;
            try cpu.trap(vec, cpu.pc -% 4);
        }

        fn privileged(cpu: *Cpu) Fault!bool {
            if (cpu.sr & S != 0) return true;
            try cpu.illegal(8);
            return false;
        }

        // group 0 frame; a fault while building it halts the cpu (double fault)
        fn addressError(cpu: *Cpu) void {
            cpu.groupZero() catch {
                cpu.state = .halted;
            };
        }

        fn groupZero(cpu: *Cpu) Fault!void {
            cpu.idle(8);
            const old = cpu.sr;
            cpu.setSr((old | S) & ~@as(u16, T));
            cpu.a[7] -%= 14;
            const sp = cpu.a[7];
            const pc = cpu.ipc;
            cpu.prog = false;
            try cpu.wr(u16, sp +% 12, @truncate(pc), false);
            try cpu.wr(u16, sp +% 8, old, false);
            try cpu.wr(u16, sp +% 10, @truncate(pc >> 16), false);
            try cpu.wr(u16, sp +% 6, cpu.ird, false);
            try cpu.wr(u16, sp +% 4, @truncate(cpu.fault_addr), false);
            try cpu.wr(u16, sp, cpu.ird & 0xffe0 | cpu.fault_info, false);
            try cpu.wr(u16, sp +% 2, @truncate(cpu.fault_addr >> 16), false);
            try cpu.fill(try cpu.rd(u32, 12), 2);
        }

        // instructions

        fn exec(cpu: *Cpu, op: u16) Fault!void {
            const mode: u3 = @truncate(op >> 3);
            const reg: u3 = @truncate(op);
            const rx: u3 = @truncate(op >> 9);
            const size: u2 = @truncate(op >> 6);
            switch (op >> 12) {
                0x0 => if (op & 0x100 != 0) {
                    if (mode == 1) return cpu.movep(op, reg, rx);
                    return cpu.bitOp(op, mode, reg, @truncate(cpu.d[rx]), false);
                } else switch (rx) {
                    4 => return cpu.bitOp(op, mode, reg, 0, true),
                    7 => return cpu.illegal(4),
                    else => if (mode == 7 and reg == 4 and size < 2 and (rx < 2 or rx == 5)) {
                        return cpu.immSr(rx, size);
                    } else switch (size) {
                        inline 0...2 => |s| {
                            if (!eaOk(mode, reg, ea_dalt)) return cpu.illegal(4);
                            const i = try cpu.imm(Size(s));
                            switch (rx) {
                                inline 0, 1, 2, 3, 5, 6 => |o| try cpu.modify(Size(s), imm_ops[o], mode, reg, i),
                                else => unreachable,
                            }
                        },
                        else => return cpu.illegal(4),
                    },
                },
                0x1 => return cpu.move(u8, op, mode, reg, rx),
                0x2 => return cpu.move(u32, op, mode, reg, rx),
                0x3 => return cpu.move(u16, op, mode, reg, rx),
                0x4 => return cpu.misc(op, mode, reg, rx, size),
                0x5 => if (size == 3) {
                    const cc: u4 = @truncate(op >> 8);
                    if (mode == 1) return cpu.dbcc(cc, reg);
                    if (!eaOk(mode, reg, ea_dalt)) return cpu.illegal(4);
                    const t = cpu.cond(cc);
                    const v: u8 = if (t) 0xff else 0;
                    if (mode == 0) {
                        try cpu.prefetch();
                        cpu.setD(u8, reg, v);
                        if (t) cpu.idle(2);
                    } else {
                        const addr = try cpu.ea(u8, mode, reg);
                        _ = try cpu.rd(u8, addr);
                        try cpu.prefetch();
                        try cpu.wr(u8, addr, v, false);
                    }
                } else {
                    const q: u32 = if (rx == 0) 8 else rx;
                    if (mode == 1) {
                        if (size == 0) return cpu.illegal(4);
                        cpu.a[reg] = if (op & 0x100 != 0) cpu.a[reg] -% q else cpu.a[reg] +% q;
                        try cpu.prefetch();
                        return cpu.idle(4);
                    }
                    if (!eaOk(mode, reg, ea_dalt)) return cpu.illegal(4);
                    switch (size) {
                        inline 0...2 => |s| if (op & 0x100 != 0)
                            try cpu.modify(Size(s), .sub, mode, reg, @intCast(q))
                        else
                            try cpu.modify(Size(s), .add, mode, reg, @intCast(q)),
                        else => unreachable,
                    }
                },
                0x6 => {
                    const cc: u4 = @truncate(op >> 8);
                    const base = cpu.pc -% 2;
                    const disp = if (op & 0xff == 0) sext(cpu.irc) else sext(@as(u8, @truncate(op)));
                    if (cc == 1) {
                        cpu.idle(2);
                        try cpu.push(if (op & 0xff == 0) cpu.pc else base);
                        cpu.ipc = base +% disp;
                        return cpu.fill(base +% disp, 0);
                    }
                    if (cpu.cond(cc)) {
                        cpu.idle(2);
                        return cpu.fill(base +% disp, 0);
                    }
                    cpu.idle(4);
                    if (op & 0xff == 0) _ = try cpu.fetch();
                    return cpu.prefetch();
                },
                0x7 => {
                    if (op & 0x100 != 0) return cpu.illegal(4);
                    cpu.d[rx] = cpu.logic(sext(@as(u8, @truncate(op))));
                    return cpu.prefetch();
                },
                0x8, 0xc => {
                    const is_and = op >> 12 == 0xc;
                    if (size == 3) {
                        if (!eaOk(mode, reg, ea_data)) return cpu.illegal(4);
                        const s = try cpu.src(u16, mode, reg);
                        return if (is_and) cpu.mul(op & 0x100 != 0, s, rx) else cpu.div(op & 0x100 != 0, s, rx);
                    }
                    if (op & 0x1f0 == 0x100) return cpu.abcd(!is_and, mode == 1, reg, rx);
                    if (is_and and op & 0x130 == 0x100) return cpu.exg(op, reg, rx);
                    switch (size) {
                        inline 0...2 => |s| if (is_and)
                            try cpu.binary(Size(s), .and_, op, mode, reg, rx)
                        else
                            try cpu.binary(Size(s), .or_, op, mode, reg, rx),
                        else => unreachable,
                    }
                },
                0x9, 0xd => {
                    const add = op >> 12 == 0xd;
                    if (size == 3) {
                        if (!eaOk(mode, reg, ea_all)) return cpu.illegal(4);
                        const s = if (op & 0x100 != 0) try cpu.src(u32, mode, reg) else sext(try cpu.src(u16, mode, reg));
                        cpu.a[rx] = if (add) cpu.a[rx] +% s else cpu.a[rx] -% s;
                        try cpu.prefetch();
                        return cpu.idle(if (op & 0x100 == 0 or mode < 2 or (mode == 7 and reg == 4)) 4 else 2);
                    }
                    switch (size) {
                        inline 0...2 => |s| {
                            const W = Size(s);
                            if (op & 0x130 == 0x100) {
                                if (add) return cpu.addx(W, .addx, mode == 1, reg, rx);
                                return cpu.addx(W, .subx, mode == 1, reg, rx);
                            }
                            if (add) return cpu.binary(W, .add, op, mode, reg, rx);
                            return cpu.binary(W, .sub, op, mode, reg, rx);
                        },
                        else => unreachable,
                    }
                },
                0xb => {
                    if (size == 3) {
                        if (!eaOk(mode, reg, ea_all)) return cpu.illegal(4);
                        const s = if (op & 0x100 != 0) try cpu.src(u32, mode, reg) else sext(try cpu.src(u16, mode, reg));
                        _ = cpu.alu(u32, .cmp, cpu.a[rx], s);
                        try cpu.prefetch();
                        return cpu.idle(2);
                    }
                    switch (size) {
                        inline 0...2 => |s| {
                            const W = Size(s);
                            if (op & 0x100 == 0) return cpu.binary(W, .cmp, op, mode, reg, rx);
                            if (mode != 1) return cpu.binary(W, .eor, op, mode, reg, rx);
                            cpu.ipc +%= 2;
                            const ya = try cpu.ea(W, 3, reg);
                            cpu.pi_n = if (W == u32) 2 else 0;
                            const y = try cpu.rd(W, ya);
                            const xa = try cpu.ea(W, 3, rx);
                            cpu.pi_n = incr(W, rx);
                            const x = try cpu.rd(W, xa);
                            _ = cpu.alu(W, .cmp, x, y);
                            return cpu.prefetch();
                        },
                        else => unreachable,
                    }
                },
                0xe => return cpu.shift(op, mode, reg, rx, size),
                0xa => return cpu.illegal(10),
                else => return cpu.illegal(11),
            }
        }

        // add/sub/and/or/cmp <ea>,Dn and add/sub/and/or/eor Dn,<ea>
        fn binary(cpu: *Cpu, comptime W: type, comptime k: Alu, op: u16, mode: u3, reg: u3, rx: u3) Fault!void {
            if (op & 0x100 != 0 or k == .eor) {
                if (!eaOk(mode, reg, if (k == .eor) ea_dalt else ea_malt)) return cpu.illegal(4);
                return cpu.modify(W, k, mode, reg, @truncate(cpu.d[rx]));
            }
            const logical = k == .and_ or k == .or_;
            if (!eaOk(mode, reg, if (logical or W == u8) ea_data else ea_all)) return cpu.illegal(4);
            const r = cpu.alu(W, k, @truncate(cpu.d[rx]), try cpu.src(W, mode, reg));
            try cpu.prefetch();
            if (k != .cmp) cpu.setD(W, rx, r);
            if (W == u32) cpu.idle(if (k != .cmp and (mode < 2 or (mode == 7 and reg == 4))) 4 else 2);
        }

        fn addx(cpu: *Cpu, comptime W: type, comptime k: Alu, mem: bool, ry: u3, rx: u3) Fault!void {
            if (!mem) {
                cpu.setD(W, rx, cpu.alu(W, k, @truncate(cpu.d[rx]), @truncate(cpu.d[ry])));
                try cpu.prefetch();
                return if (W == u32) cpu.idle(4);
            }
            cpu.idle(2);
            cpu.ipc +%= 2;
            if (W == u32) {
                const s_lo: u32 = try cpu.rd(u16, cpu.a[ry] -% 2);
                cpu.a[ry] -%= 4;
                const s = @as(u32, try cpu.rd(u16, cpu.a[ry])) << 16 | s_lo;
                const d_lo: u32 = try cpu.rd(u16, cpu.a[rx] -% 2);
                cpu.a[rx] -%= 4;
                const d = @as(u32, try cpu.rd(u16, cpu.a[rx])) << 16 | d_lo;
                const r = cpu.alu(u32, k, d, s);
                try cpu.wr(u16, cpu.a[rx] +% 2, @truncate(r), false);
                try cpu.prefetch();
                return cpu.wr(u16, cpu.a[rx], @truncate(r >> 16), false);
            }
            cpu.a[ry] -%= incr(W, ry);
            const s = try cpu.rd(W, cpu.a[ry]);
            cpu.a[rx] -%= incr(W, rx);
            const r = cpu.alu(W, k, try cpu.rd(W, cpu.a[rx]), s);
            try cpu.prefetch();
            try cpu.wr(W, cpu.a[rx], r, false);
        }

        fn bcd(cpu: *Cpu, sub: bool, d: u8, s: u8) u8 {
            const x: u16 = cpu.sr >> 4 & 1;
            var r: u16 = undefined;
            var v: bool = undefined;
            if (sub) {
                const lcor = ((d & 0xf) -% (s & 0xf) -% x) & 0x10 != 0;
                const r1 = @as(u16, d) -% s -% x;
                r = r1 -% @as(u16, if (lcor) 6 else 0);
                if (r1 & 0x100 != 0) r -%= 0x60;
                v = r & 0x80 == 0 and r1 & 0x80 != 0;
            } else {
                const r1 = @as(u16, d) + s + x;
                r = r1 + @as(u16, if ((d & 0xf) + (s & 0xf) + x > 9) 6 else 0);
                if (r > 0x9f) r += 0x60;
                v = r & 0x80 != 0 and r1 & 0x80 == 0;
            }
            const c: u16 = @intFromBool(r & 0x300 != 0);
            const z: u16 = if (r & 0xff != 0) 0 else cpu.sr & Z;
            cpu.sr = cpu.sr & 0xffe0 | c * (X | C) | @as(u16, @intFromBool(v)) << 1 | z | (r & 0x80) >> 4;
            return @truncate(r);
        }

        fn abcd(cpu: *Cpu, sub: bool, mem: bool, ry: u3, rx: u3) Fault!void {
            if (!mem) {
                cpu.setD(u8, rx, cpu.bcd(sub, @truncate(cpu.d[rx]), @truncate(cpu.d[ry])));
                try cpu.prefetch();
                return cpu.idle(2);
            }
            cpu.idle(2);
            cpu.a[ry] -%= incr(u8, ry);
            const s = try cpu.rd(u8, cpu.a[ry]);
            cpu.a[rx] -%= incr(u8, rx);
            const d = try cpu.rd(u8, cpu.a[rx]);
            const r = cpu.bcd(sub, d, s);
            try cpu.prefetch();
            try cpu.wr(u8, cpu.a[rx], r, false);
        }

        fn exg(cpu: *Cpu, op: u16, ry: u3, rx: u3) Fault!void {
            switch (op & 0x1f8) {
                0x140 => std.mem.swap(u32, &cpu.d[rx], &cpu.d[ry]),
                0x148 => std.mem.swap(u32, &cpu.a[rx], &cpu.a[ry]),
                0x188 => std.mem.swap(u32, &cpu.d[rx], &cpu.a[ry]),
                else => return cpu.illegal(4),
            }
            try cpu.prefetch();
            cpu.idle(2);
        }

        fn mul(cpu: *Cpu, signed: bool, s: u16, rx: u3) Fault!void {
            const d: u16 = @truncate(cpu.d[rx]);
            try cpu.prefetch();
            if (signed) {
                cpu.d[rx] = cpu.logic(@as(u32, @bitCast(@as(i32, @as(i16, @bitCast(d))) * @as(i16, @bitCast(s)))));
                cpu.idle(34 + 2 * @as(u32, @popCount(s ^ (s << 1))));
            } else {
                cpu.d[rx] = cpu.logic(@as(u32, d) * s);
                cpu.idle(34 + 2 * @as(u32, @popCount(s)));
            }
        }

        fn div(cpu: *Cpu, signed: bool, s: u16, rx: u3) Fault!void {
            const n = cpu.d[rx];
            if (s == 0) {
                cpu.sr &= ~@as(u16, N | Z | V | C);
                cpu.idle(8);
                return cpu.exception(5, cpu.pc -% 2, null);
            }
            var cycles: u32 = undefined;
            var q: u32 = undefined;
            var r: u32 = undefined;
            var ok: bool = undefined;
            if (signed) {
                const sn: i32 = @bitCast(n);
                const ss: i32 = @as(i16, @bitCast(s));
                const an = @abs(sn);
                const as = @abs(ss);
                var m: u32 = if (sn < 0) 7 else 6;
                if (an >> 16 >= as) {
                    cycles = (m + 2) * 2;
                    ok = false;
                } else {
                    m += 55;
                    if (ss >= 0) m = if (sn >= 0) m - 1 else m + 1;
                    var aq = an / as;
                    for (0..15) |_| {
                        if (aq & 0x8000 == 0) m += 1;
                        aq <<= 1;
                    }
                    cycles = m * 2;
                    const qi = @divTrunc(sn, ss);
                    ok = qi >= -0x8000 and qi <= 0x7fff;
                    q = @bitCast(qi);
                    r = @bitCast(@rem(sn, ss));
                }
            } else if (n >> 16 >= s) {
                cycles = 10;
                ok = false;
            } else {
                var m: u32 = 38;
                const hd = @as(u32, s) << 16;
                var dd = n;
                for (0..15) |_| {
                    const t = dd;
                    dd <<= 1;
                    if (t & 0x80000000 != 0) {
                        dd -%= hd;
                    } else {
                        m += 2;
                        if (dd >= hd) {
                            dd -%= hd;
                            m -= 1;
                        }
                    }
                }
                cycles = m * 2;
                q = n / s;
                r = n % s;
                ok = true;
            }
            cpu.idle(cycles - 4);
            if (ok) {
                cpu.d[rx] = r << 16 | (q & 0xffff);
                _ = cpu.logic(@as(u16, @truncate(q)));
            } else {
                cpu.sr = cpu.sr & 0xfff0 | N | V;
            }
            try cpu.prefetch();
        }

        fn move(cpu: *Cpu, comptime W: type, op: u16, mode: u3, reg: u3, rx: u3) Fault!void {
            const dm: u3 = @truncate(op >> 6);
            if (!eaOk(mode, reg, if (W == u8) ea_data else ea_all) or !eaOk(dm, rx, if (W == u8) ea_dalt else ea_alt)) return cpu.illegal(4);
            const v = try cpu.src(W, mode, reg);
            if (dm == 1) {
                cpu.a[rx] = sext(v);
                return cpu.prefetch();
            }
            if (dm == 0) {
                cpu.setD(W, rx, cpu.logic(v));
                return cpu.prefetch();
            }
            // with a memory source the second abs.l word is fetched after the write
            const mem_src = mode >= 2 and !(mode == 7 and reg == 4);
            const late = dm == 7 and rx == 1 and mem_src;
            const ipc = cpu.pc +% @as(u32, if (dm == 7 and rx == 1 and !late) 2 else 0);
            if (dm == 4) {
                // the queue refills first, a long move keeps the opcode in ird until written
                const next = try cpu.fetch();
                if (W != u32) cpu.ird = next;
                cpu.a[rx] -%= incr(W, rx);
                cpu.ipc = ipc;
                cpu.pi_reg = rx;
                cpu.pi_n = if (W == u32) 0 -% incr(W, rx) else 0;
                try cpu.wr(W, cpu.a[rx], cpu.logic(v), true);
                cpu.ird = next;
                return;
            }
            const addr = if (late) @as(u32, try cpu.fetch()) << 16 | cpu.irc else try cpu.ea(W, dm, rx);
            cpu.ipc = ipc;
            cpu.pi_n = if (dm == 3) incr(W, rx) else 0;
            // flags seen by a faulting long write depend on the microcode path
            if (W != u32) {
                _ = cpu.logic(v);
            } else if (mem_src) {
                _ = if (dm < 4 or late) cpu.logic(@as(u16, @truncate(v))) else cpu.logic(v);
            } else if (dm == 7) {
                _ = cpu.logic(v);
            } else if (dm > 3) cpu.sr = cpu.sr & ~@as(u16, N | Z) | nz(v);
            try cpu.wr(W, addr, v, false);
            _ = cpu.logic(v);
            if (late) _ = try cpu.fetch();
            return cpu.prefetch();
        }

        fn misc(cpu: *Cpu, op: u16, mode: u3, reg: u3, rx: u3, size: u2) Fault!void {
            if (op & 0x1c0 == 0x180) { // chk
                if (!eaOk(mode, reg, ea_data)) return cpu.illegal(4);
                const bound: i16 = @bitCast(try cpu.src(u16, mode, reg));
                const v: i16 = @bitCast(@as(u16, @truncate(cpu.d[rx])));
                cpu.sr &= ~@as(u16, N | Z | V | C);
                if (v == 0) cpu.sr |= Z;
                if (v < 0) cpu.sr |= N;
                if (v > bound or v < 0) {
                    cpu.idle(if (v > bound or v -% bound > 0) 8 else 10);
                    return cpu.exception(6, cpu.pc -% 2, null);
                }
                cpu.idle(6);
                return cpu.prefetch();
            }
            if (op & 0x1c0 == 0x1c0) { // lea
                if (!eaOk(mode, reg, ea_ctrl)) return cpu.illegal(4);
                cpu.a[rx] = try cpu.ea(u32, mode, reg);
                if (mode == 6 or (mode == 7 and reg == 3)) cpu.idle(2);
                return cpu.prefetch();
            }
            switch (op >> 6 & 0x3f) {
                0x00...0x02, 0x08...0x0a, 0x10...0x12, 0x18...0x1a, 0x28...0x2a => {
                    if (!eaOk(mode, reg, ea_dalt)) return cpu.illegal(4);
                    switch (size) {
                        inline 0...2 => |s| switch (rx) {
                            inline 0...5 => |o| try cpu.modify(Size(s), unary_ops[o], mode, reg, 0),
                            else => unreachable,
                        },
                        else => unreachable,
                    }
                },
                0x03 => { // move from sr
                    if (!eaOk(mode, reg, ea_dalt)) return cpu.illegal(4);
                    if (mode == 0) {
                        try cpu.prefetch();
                        cpu.setD(u16, reg, cpu.sr);
                        return cpu.idle(2);
                    }
                    const addr = try cpu.ea(u16, mode, reg);
                    _ = try cpu.rd(u16, addr);
                    try cpu.prefetch();
                    return cpu.wr(u16, addr, cpu.sr, false);
                },
                0x13, 0x1b => { // move to ccr/sr
                    if (!eaOk(mode, reg, ea_data)) return cpu.illegal(4);
                    if (rx == 3 and !try cpu.privileged()) return;
                    const v = try cpu.src(u16, mode, reg);
                    cpu.setSr(if (rx == 3) v else cpu.sr & 0xff00 | (v & 0xff));
                    cpu.idle(4);
                    return cpu.fill(cpu.pc -% 2, 0);
                },
                0x20 => { // nbcd
                    if (!eaOk(mode, reg, ea_dalt)) return cpu.illegal(4);
                    if (mode == 0) {
                        cpu.setD(u8, reg, cpu.bcd(true, 0, @truncate(cpu.d[reg])));
                        try cpu.prefetch();
                        return cpu.idle(2);
                    }
                    const addr = try cpu.ea(u8, mode, reg);
                    const r = cpu.bcd(true, 0, try cpu.rd(u8, addr));
                    try cpu.prefetch();
                    return cpu.wr(u8, addr, r, false);
                },
                0x21 => { // swap / pea
                    if (mode == 0) {
                        cpu.d[reg] = cpu.logic(std.math.rotl(u32, cpu.d[reg], 16));
                        return cpu.prefetch();
                    }
                    if (!eaOk(mode, reg, ea_ctrl)) return cpu.illegal(4);
                    const addr = try cpu.ea(u32, mode, reg);
                    if (mode == 6 or (mode == 7 and reg == 3)) cpu.idle(2);
                    if (mode == 7 and reg < 2) {
                        try cpu.push(addr);
                        return cpu.prefetch();
                    }
                    try cpu.prefetch();
                    return cpu.push(addr);
                },
                0x22, 0x23, 0x32, 0x33 => { // ext / movem
                    if (mode == 0 and op & 0x400 == 0) {
                        if (op & 0x40 != 0) {
                            cpu.d[reg] = cpu.logic(sext(@as(u16, @truncate(cpu.d[reg]))));
                        } else {
                            cpu.setD(u16, reg, cpu.logic(@as(u16, @truncate(sext(@as(u8, @truncate(cpu.d[reg])))))));
                        }
                        return cpu.prefetch();
                    }
                    const to_reg = op & 0x400 != 0;
                    if (!eaOk(mode, reg, if (to_reg) 0x7ec else 0x1f4)) return cpu.illegal(4);
                    if (op & 0x40 != 0) return cpu.movem(u32, to_reg, mode, reg);
                    return cpu.movem(u16, to_reg, mode, reg);
                },
                0x2b => { // tas
                    if (op == 0x4afc or !eaOk(mode, reg, ea_dalt)) return cpu.illegal(4);
                    if (mode == 0) {
                        _ = cpu.logic(@as(u8, @truncate(cpu.d[reg])));
                        cpu.d[reg] |= 0x80;
                        return cpu.prefetch();
                    }
                    const addr = try cpu.ea(u8, mode, reg);
                    const v = cpu.logic(try cpu.rd(u8, addr));
                    cpu.idle(2);
                    if (Bus.tas_writeback) cpu.cycle().write8(addr & 0xffffff, v | 0x80) else cpu.idle(4);
                    return cpu.prefetch();
                },
                0x39 => return cpu.misc4e(op, reg),
                0x3a, 0x3b => { // jsr / jmp
                    if (!eaOk(mode, reg, ea_ctrl)) return cpu.illegal(4);
                    var next = cpu.pc;
                    const addr = switch (mode) {
                        2 => blk: {
                            next -%= 2;
                            break :blk cpu.a[reg];
                        },
                        5 => blk: {
                            cpu.idle(2);
                            break :blk cpu.a[reg] +% sext(cpu.irc);
                        },
                        6 => blk: {
                            cpu.idle(6);
                            break :blk cpu.index(cpu.a[reg], cpu.irc);
                        },
                        else => switch (reg) {
                            0 => blk: {
                                cpu.idle(2);
                                break :blk sext(cpu.irc);
                            },
                            1 => blk: {
                                const hi: u32 = try cpu.fetch();
                                next = cpu.pc;
                                break :blk hi << 16 | cpu.irc;
                            },
                            2 => blk: {
                                cpu.idle(2);
                                break :blk cpu.pc -% 2 +% sext(cpu.irc);
                            },
                            else => blk: {
                                cpu.idle(6);
                                break :blk cpu.index(cpu.pc -% 2, cpu.irc);
                            },
                        },
                    };
                    if (op & 0x40 == 0) cpu.ipc = next;
                    cpu.pc = addr;
                    _ = try cpu.fetch();
                    if (op & 0x40 == 0) try cpu.push(next);
                    return cpu.prefetch();
                },
                else => return cpu.illegal(4),
            }
        }

        fn misc4e(cpu: *Cpu, op: u16, reg: u3) Fault!void {
            switch (op & 0x3f) {
                0x00...0x0f => return cpu.trap(@as(u8, @truncate(op & 15)) + 32, cpu.pc -% 2),
                0x10...0x17 => { // link
                    const disp = sext(try cpu.fetch());
                    try cpu.push(cpu.a[reg]);
                    cpu.a[reg] = cpu.a[7];
                    cpu.a[7] +%= disp;
                    return cpu.prefetch();
                },
                0x18...0x1f => { // unlk
                    cpu.ipc +%= 2;
                    const v = try cpu.rd(u32, cpu.a[reg]);
                    cpu.a[7] = cpu.a[reg] +% 4;
                    cpu.a[reg] = v;
                    return cpu.prefetch();
                },
                0x20...0x2f => { // move usp
                    if (!try cpu.privileged()) return;
                    if (op & 8 != 0) cpu.a[reg] = cpu.sp_alt else cpu.sp_alt = cpu.a[reg];
                    return cpu.prefetch();
                },
                0x30 => { // reset
                    if (!try cpu.privileged()) return;
                    cpu.idle(128);
                    return cpu.prefetch();
                },
                0x31 => return cpu.prefetch(),
                0x32 => { // stop
                    if (!try cpu.privileged()) return;
                    cpu.setSr(cpu.irc);
                    cpu.state = .stopped;
                    return cpu.idle(4);
                },
                0x33 => { // rte
                    if (!try cpu.privileged()) return;
                    const sr = try cpu.pop(u16);
                    const pc = try cpu.pop(u32);
                    cpu.setSr(sr);
                    return cpu.fill(pc, 0);
                },
                0x35 => return cpu.fill(try cpu.pop(u32), 0),
                0x36 => { // trapv
                    try cpu.prefetch();
                    if (cpu.sr & V != 0) return cpu.exception(7, cpu.pc -% 4, null);
                },
                0x37 => { // rtr
                    const ccr = try cpu.pop(u16);
                    const pc = try cpu.pop(u32);
                    cpu.sr = cpu.sr & 0xff00 | (ccr & 0x1f);
                    return cpu.fill(pc, 0);
                },
                else => return cpu.illegal(4),
            }
        }

        fn movem(cpu: *Cpu, comptime W: type, to_reg: bool, mode: u3, reg: u3) Fault!void {
            const mask = try cpu.fetch();
            const start = if (mode == 3 or mode == 4) cpu.a[reg] else try cpu.ea(W, mode, reg);
            cpu.ipc = cpu.pc;
            if (to_reg) {
                var addr = start;
                for (0..16) |i| if (mask >> @intCast(i) & 1 != 0) {
                    const v = sext(try cpu.rd(W, addr));
                    if (i < 8) cpu.d[i] = v else cpu.a[i - 8] = v;
                    addr +%= @sizeOf(W);
                };
                _ = try cpu.rd(u16, addr);
                if (mode == 3) cpu.a[reg] = addr;
            } else if (mode == 4) {
                var addr = start;
                for (0..16) |i| if (mask >> @intCast(i) & 1 != 0) {
                    addr -%= @sizeOf(W);
                    const r = 15 - i;
                    try cpu.wr(W, addr, @truncate(if (r < 8) cpu.d[r] else cpu.a[r - 8]), true);
                };
                cpu.a[reg] = addr;
            } else {
                var addr = start;
                for (0..16) |i| if (mask >> @intCast(i) & 1 != 0) {
                    try cpu.wr(W, addr, @truncate(if (i < 8) cpu.d[i] else cpu.a[i - 8]), false);
                    addr +%= @sizeOf(W);
                };
            }
            try cpu.prefetch();
        }

        fn movep(cpu: *Cpu, op: u16, reg: u3, rx: u3) Fault!void {
            var addr = cpu.a[reg] +% sext(try cpu.fetch());
            const n: u5 = if (op & 0x40 != 0) 4 else 2;
            if (op & 0x80 == 0) {
                var v: u32 = 0;
                for (0..n) |_| {
                    v = v << 8 | try cpu.rd(u8, addr);
                    addr +%= 2;
                }
                if (n == 4) cpu.d[rx] = v else cpu.setD(u16, rx, @truncate(v));
            } else {
                var i: u5 = n;
                while (i > 0) : (addr +%= 2) {
                    i -= 1;
                    try cpu.wr(u8, addr, @truncate(cpu.d[rx] >> i * 8), false);
                }
            }
            try cpu.prefetch();
        }

        fn dbcc(cpu: *Cpu, cc: u4, reg: u3) Fault!void {
            if (cpu.cond(cc)) {
                cpu.idle(4);
                _ = try cpu.fetch();
                return cpu.prefetch();
            }
            const target = cpu.pc -% 2 +% sext(cpu.irc);
            const cnt = @as(u16, @truncate(cpu.d[reg])) -% 1;
            cpu.ipc +%= 2;
            cpu.idle(2);
            if (cnt != 0xffff) {
                try cpu.fill(target, 0);
                return cpu.setD(u16, reg, cnt);
            }
            cpu.setD(u16, reg, cnt);
            try cpu.check(target, false, true);
            _ = cpu.cycle().read16(target & 0xffffff);
            _ = try cpu.fetch();
            return cpu.prefetch();
        }

        fn bitOp(cpu: *Cpu, op: u16, mode: u3, reg: u3, bit_dyn: u8, static: bool) Fault!void {
            const k: u2 = @truncate(op >> 6);
            if (!eaOk(mode, reg, if (k == 0) (if (static) ea_data & ~@as(u12, 0x800) else ea_data) else ea_dalt)) return cpu.illegal(4);
            const bit = if (static) @as(u8, @truncate(try cpu.fetch())) else bit_dyn;
            if (mode == 7 and reg == 4) { // btst dn,#imm
                const v: u8 = @truncate(try cpu.fetch());
                cpu.sr = cpu.sr & ~@as(u16, Z) | @as(u16, @intFromBool(v >> @truncate(bit) & 1 == 0)) << 2;
                try cpu.prefetch();
                return cpu.idle(2);
            }
            if (mode == 0) {
                const m = @as(u32, 1) << @truncate(bit);
                const v = cpu.d[reg];
                cpu.sr = cpu.sr & ~@as(u16, Z) | @as(u16, @intFromBool(v & m == 0)) << 2;
                try cpu.prefetch();
                switch (k) {
                    0 => return cpu.idle(2),
                    1 => cpu.d[reg] = v ^ m,
                    2 => cpu.d[reg] = v & ~m,
                    3 => cpu.d[reg] = v | m,
                }
                return cpu.idle(@as(u32, if (k == 2) 4 else 2) + @as(u32, if (bit & 31 >= 16) 2 else 0));
            }
            const m = @as(u8, 1) << @truncate(bit);
            const addr = try cpu.ea(u8, mode, reg);
            const v = try cpu.rd(u8, addr);
            cpu.sr = cpu.sr & ~@as(u16, Z) | @as(u16, @intFromBool(v & m == 0)) << 2;
            try cpu.prefetch();
            try switch (k) {
                0 => {},
                1 => cpu.wr(u8, addr, v ^ m, false),
                2 => cpu.wr(u8, addr, v & ~m, false),
                3 => cpu.wr(u8, addr, v | m, false),
            };
        }

        // andi/ori/eori to ccr/sr
        fn immSr(cpu: *Cpu, rx: u3, size: u2) Fault!void {
            if (size == 1 and !try cpu.privileged()) return;
            const m: u16 = if (size == 0) 0xff else 0xffff;
            const i = try cpu.fetch() & m;
            cpu.setSr(switch (rx) {
                0 => cpu.sr | i,
                1 => cpu.sr & (i | ~m),
                else => cpu.sr ^ i,
            });
            cpu.idle(8);
            return cpu.fill(cpu.pc -% 2, 0);
        }

        fn shift(cpu: *Cpu, op: u16, mode: u3, reg: u3, rx: u3, size: u2) Fault!void {
            const left = op & 0x100 != 0;
            if (size == 3) {
                if (rx > 3 or !eaOk(mode, reg, ea_malt)) return cpu.illegal(4);
                const addr = try cpu.ea(u16, mode, reg);
                const r = cpu.shiftOp(u16, @truncate(rx), left, try cpu.rd(u16, addr), 1);
                try cpu.prefetch();
                return cpu.wr(u16, addr, r, false);
            }
            const cnt: u6 = if (op & 0x20 != 0) @truncate(cpu.d[rx]) else if (rx == 0) 8 else rx;
            switch (size) {
                inline 0...2 => |s| {
                    const W = Size(s);
                    cpu.setD(W, reg, cpu.shiftOp(W, @truncate(op >> 3), left, @truncate(cpu.d[reg]), cnt));
                    try cpu.prefetch();
                    cpu.idle(@as(u32, if (W == u32) 4 else 2) + 2 * @as(u32, cnt));
                },
                else => unreachable,
            }
        }

        // kind: 0 as, 1 ls, 2 rox, 3 ro
        fn shiftOp(cpu: *Cpu, comptime W: type, kind: u2, left: bool, v: W, cnt: u6) W {
            const top = msb(W);
            var r = v;
            var x = cpu.sr & X != 0;
            var c = false;
            var ov = false;
            for (0..cnt) |_| {
                c = if (left) r & top != 0 else r & 1 != 0;
                if (left) {
                    const n = r << 1 | @as(W, if (kind == 2 and x) 1 else if (kind == 3 and c) 1 else 0);
                    if ((n ^ r) & top != 0) ov = true;
                    r = n;
                } else {
                    const in = switch (kind) {
                        0 => r & top != 0,
                        1 => false,
                        2 => x,
                        3 => c,
                    };
                    r = r >> 1 | (if (in) top else 0);
                }
                if (kind != 3) x = c;
            }
            if (kind == 2) c = x;
            var f = nz(r) | @intFromBool(c) | @as(u16, @intFromBool(ov and kind == 0)) << 1;
            f |= if (kind == 3 or cnt == 0) cpu.sr & X else @as(u16, @intFromBool(x)) << 4;
            cpu.sr = cpu.sr & 0xffe0 | f;
            return r;
        }
    };
}
