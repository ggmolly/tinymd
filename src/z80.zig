// SPDX-License-Identifier: AGPL-3.0-only AND LGPL-3.0-or-later
// block-repeat flags from Z80 (c) 1999-2026 Manuel Sainz de Baranda y Goñi
// zilog z80 with the undocumented behavior: x/y flags, memptr (wz), q latch, block-repeat flags
const S: u8 = 0x80;
const Z: u8 = 0x40;
const H: u8 = 0x10;
const P: u8 = 0x04;
const N: u8 = 0x02;
const C: u8 = 0x01;
const XY: u8 = 0x28;
const F = 6;
const A = 7;

fn szxy(v: u8) u8 {
    return (v & (S | XY)) | @as(u8, @intFromBool(v == 0)) << 6;
}

fn par(v: u8) u8 {
    return @as(u8, @intFromBool(@popCount(v) & 1 == 0)) << 2;
}

fn szp(v: u8) u8 {
    return szxy(v) | par(v);
}

fn sext(d: u8) u16 {
    return @bitCast(@as(i16, @as(i8, @bitCast(d))));
}

pub fn Z80(comptime Bus: type) type {
    return struct {
        const Cpu = @This();
        bus: *Bus = undefined,
        // b c d e h l f a, then ixh ixl iyh iyl
        r: [12]u8 = @splat(0),
        alt: [8]u8 = @splat(0),
        pc: u16 = 0,
        sp: u16 = 0,
        wz: u16 = 0,
        i: u8 = 0,
        rfsh: u8 = 0,
        im: u2 = 0,
        iff1: bool = false,
        iff2: bool = false,
        ei: bool = false, // ei just executed, interrupts wait one instruction
        p: bool = false, // last op was ld a,i/r
        q: u8 = 0, // flags written by the last op, read by scf/ccf
        halted: bool = false,
        xy: u8 = 0, // offset of the hl replacement in r: 0 hl, 4 ix, 6 iy

        pub fn reset(c: *Cpu) void {
            c.* = .{ .r = @splat(0xff), .alt = @splat(0xff), .sp = 0xffff };
        }

        pub fn step(c: *Cpu, bus: *Bus) void {
            c.bus = bus;
            var q = c.q;
            const p = c.p;
            c.q = 0;
            c.p = false;
            if (c.ei) c.ei = false else if (c.iff1 and bus.int()) return c.irq(p);
            if (c.halted) {
                c.incR();
                _ = bus.fetch(c.pc);
                return;
            }
            c.xy = 0;
            var o = c.op();
            while (o | 0x20 == 0xfd) {
                c.xy = if (o == 0xdd) 4 else 6;
                q = 0; // a prefix is an instruction of its own for the q latch
                o = c.op();
            }
            c.exec(o, q);
        }

        // mega drive puts 0xff on the data bus: im0 runs rst 38h, im2 reads the vector at i*256+0xff
        fn irq(c: *Cpu, p: bool) void {
            if (p) c.r[F] &= ~@as(u8, P);
            c.halted = false;
            c.iff1 = false;
            c.iff2 = false;
            c.incR();
            c.bus.idle(7);
            c.push(c.pc);
            c.pc = if (c.im == 2) c.rd16(@as(u16, c.i) << 8 | 0xff) else 0x38;
            c.wz = c.pc;
        }

        fn incR(c: *Cpu) void {
            c.rfsh = (c.rfsh & 0x80) | ((c.rfsh +% 1) & 0x7f);
        }
        fn op(c: *Cpu) u8 {
            c.incR();
            defer c.pc +%= 1;
            return c.bus.fetch(c.pc);
        }
        fn imm(c: *Cpu) u8 {
            defer c.pc +%= 1;
            return c.bus.read(c.pc);
        }
        fn imm16(c: *Cpu) u16 {
            const lo = c.imm();
            return @as(u16, c.imm()) << 8 | lo;
        }
        fn rd16(c: *Cpu, a: u16) u16 {
            const lo = c.bus.read(a);
            return @as(u16, c.bus.read(a +% 1)) << 8 | lo;
        }
        fn wr16(c: *Cpu, a: u16, v: u16) void {
            c.bus.write(a, @truncate(v));
            c.bus.write(a +% 1, @truncate(v >> 8));
        }
        fn push(c: *Cpu, v: u16) void {
            c.sp -%= 1;
            c.bus.write(c.sp, @truncate(v >> 8));
            c.sp -%= 1;
            c.bus.write(c.sp, @truncate(v));
        }
        fn pop(c: *Cpu) u16 {
            defer c.sp +%= 2;
            return c.rd16(c.sp);
        }
        fn ret(c: *Cpu) void {
            c.pc = c.pop();
            c.wz = c.pc;
        }
        fn call(c: *Cpu, t: u16) void {
            c.push(c.pc);
            c.pc = t;
            c.wz = t;
        }

        // register pair whose high byte is r[i]
        fn w(c: *Cpu, i: usize) u16 {
            return @as(u16, c.r[i]) << 8 | c.r[i + 1];
        }
        fn setW(c: *Cpu, i: usize, v: u16) void {
            c.r[i] = @truncate(v >> 8);
            c.r[i + 1] = @truncate(v);
        }
        fn hl(c: *Cpu) u16 {
            return c.w(4 + c.xy);
        }
        // bc de hl sp, or bc de hl af when af is set
        fn rpi(c: *Cpu, p: u2) usize {
            return @as(usize, p) * 2 + if (p == 2) c.xy else 0;
        }
        fn rp(c: *Cpu, p: u2, af: bool) u16 {
            if (p < 3) return c.w(c.rpi(p));
            return if (af) @as(u16, c.r[A]) << 8 | c.r[F] else c.sp;
        }
        fn setRp(c: *Cpu, p: u2, af: bool, v: u16) void {
            if (p < 3) return c.setW(c.rpi(p), v);
            if (af) {
                c.r[A] = @truncate(v >> 8);
                c.r[F] = @truncate(v);
            } else c.sp = v;
        }
        // index of register z, h/l become ixh/ixl/iyh/iyl under a prefix
        fn ri(c: *Cpu, z: u3) usize {
            return if (z == 4 or z == 5) z + c.xy else z;
        }
        // (hl) or (ix+d) with `extra` internal states after d
        fn ea(c: *Cpu, extra: u32) u16 {
            if (c.xy == 0) return c.hl();
            const d = c.imm();
            c.bus.idle(extra);
            c.wz = c.hl() +% sext(d);
            return c.wz;
        }
        fn setF(c: *Cpu, v: u8) void {
            c.r[F] = v;
            c.q = v;
        }
        fn cond(c: *Cpu, y: u3) bool {
            const mask = [4]u8{ Z, C, P, S };
            return (c.r[F] & mask[y >> 1] != 0) == (y & 1 == 1);
        }
        fn jr(c: *Cpu, t: bool) void {
            const d = c.imm();
            if (!t) return;
            c.bus.idle(5);
            c.pc +%= sext(d);
            c.wz = c.pc;
        }
        fn swap(a: []u8, b: []u8) void {
            for (a, b) |*x, *y| {
                const t = x.*;
                x.* = y.*;
                y.* = t;
            }
        }

        fn alu(c: *Cpu, y: u3, v: u8) void {
            const a = c.r[A];
            if (y >= 4 and y < 7) {
                const r = switch (y) {
                    4 => a & v,
                    5 => a ^ v,
                    else => a | v,
                };
                c.r[A] = r;
                return c.setF(szp(r) | if (y == 4) H else 0);
            }
            const sub = y >= 2;
            const cy: u16 = if (y & 1 == 1 and y != 7) c.r[F] & C else 0;
            const res: u16 = if (sub) a -% @as(u16, v) -% cy else a + @as(u16, v) + cy;
            const r: u8 = @truncate(res);
            const ov = if (sub) (a ^ v) & (a ^ r) else (a ^ r) & (v ^ r);
            const f = (r & S) | (szxy(r) & Z) | ((a ^ v ^ r) & H) | (ov & 0x80) >> 5 |
                @as(u8, @intFromBool(sub)) << 1 | (@as(u8, @truncate(res >> 8)) & C);
            c.setF(f | ((if (y == 7) v else r) & XY));
            if (y != 7) c.r[A] = r;
        }

        fn incDec(c: *Cpu, v: u8, dec: bool) u8 {
            const r = if (dec) v -% 1 else v +% 1;
            const ov = r == if (dec) @as(u8, 0x7f) else 0x80;
            c.setF((c.r[F] & C) | szxy(r) | ((r ^ v) & H) | @as(u8, @intFromBool(ov)) << 2 | @as(u8, @intFromBool(dec)) << 1);
            return r;
        }

        fn rot(c: *Cpu, y: u3, v: u8) u8 {
            const cin = c.r[F] & C;
            const r = switch (y) {
                0 => v << 1 | v >> 7,
                1 => v >> 1 | v << 7,
                2 => v << 1 | cin,
                3 => v >> 1 | cin << 7,
                4 => v << 1,
                5 => v >> 1 | (v & 0x80),
                6 => v << 1 | 1,
                7 => v >> 1,
            };
            c.setF(szp(r) | if (y & 1 == 0) v >> 7 else v & 1);
            return r;
        }

        fn addHl(c: *Cpu, v: u16) void {
            const x = c.hl();
            const res = @as(u32, x) + v;
            c.wz = x +% 1;
            c.setW(4 + c.xy, @truncate(res));
            c.setF((c.r[F] & (S | Z | P)) | @as(u8, @truncate(((res >> 8) & XY) | (((x ^ v ^ res) >> 8) & H) | res >> 16)));
        }

        fn adcSbc(c: *Cpu, v: u16, sub: bool) void {
            const x = c.hl();
            const cy: u32 = c.r[F] & C;
            const res: u32 = if (sub) @as(u32, x) -% v -% cy else @as(u32, x) + v + cy;
            const r: u16 = @truncate(res);
            const ov = if (sub) (x ^ v) & (x ^ r) else (x ^ r) & (v ^ r);
            c.wz = x +% 1;
            c.setW(4, r);
            c.setF((@as(u8, @truncate(r >> 8)) & (S | XY)) | @as(u8, @intFromBool(r == 0)) << 6 |
                (@as(u8, @truncate((x ^ v ^ r) >> 8)) & H) | (@as(u8, @truncate(ov >> 13)) & P) |
                @as(u8, @intFromBool(sub)) << 1 | (@as(u8, @truncate(res >> 16)) & C));
        }

        fn exec(c: *Cpu, o: u8, q: u8) void {
            const y: u3 = @truncate(o >> 3);
            const z: u3 = @truncate(o);
            const p: u2 = @truncate(o >> 4);
            const qq = y & 1 == 1;
            const f = c.r[F];
            switch (o >> 6) {
                0 => switch (z) {
                    0 => switch (y) {
                        0 => {},
                        1 => swap(c.r[6..8], c.alt[6..8]),
                        2 => {
                            c.bus.idle(1);
                            c.r[0] -%= 1;
                            c.jr(c.r[0] != 0);
                        },
                        3 => c.jr(true),
                        else => c.jr(c.cond(y - 4)),
                    },
                    1 => if (qq) {
                        c.bus.idle(7);
                        c.addHl(c.rp(p, false));
                    } else c.setRp(p, false, c.imm16()),
                    2 => {
                        const a = if (p < 2) c.w(@as(usize, p) * 2) else c.imm16();
                        if (p == 2) {
                            if (qq) c.setW(4 + c.xy, c.rd16(a)) else c.wr16(a, c.hl());
                            c.wz = a +% 1;
                        } else if (qq) {
                            c.r[A] = c.bus.read(a);
                            c.wz = a +% 1;
                        } else {
                            c.bus.write(a, c.r[A]);
                            c.wz = @as(u16, c.r[A]) << 8 | ((a +% 1) & 0xff);
                        }
                    },
                    3 => {
                        c.bus.idle(2);
                        const v = c.rp(p, false);
                        c.setRp(p, false, if (qq) v -% 1 else v +% 1);
                    },
                    4, 5 => if (y == 6) {
                        const a = c.ea(5);
                        const v = c.bus.read(a);
                        c.bus.idle(1);
                        c.bus.write(a, c.incDec(v, z == 5));
                    } else {
                        const i = c.ri(y);
                        c.r[i] = c.incDec(c.r[i], z == 5);
                    },
                    6 => if (y == 6) {
                        const a = c.ea(2);
                        c.bus.write(a, c.imm());
                    } else {
                        c.r[c.ri(y)] = c.imm();
                    },
                    7 => switch (y) {
                        0...3 => {
                            c.r[A] = c.rot(y, c.r[A]);
                            c.setF((f & (S | Z | P)) | (c.r[F] & (XY | C)));
                        },
                        4 => {
                            const a = c.r[A];
                            const lo = a & 0xf > 9 or f & H != 0;
                            const hi = a > 0x99 or f & C != 0;
                            const t = @as(u8, if (lo) 6 else 0) | @as(u8, if (hi) 0x60 else 0);
                            const r = if (f & N != 0) a -% t else a +% t;
                            c.r[A] = r;
                            c.setF(szp(r) | ((a ^ r) & H) | (f & N) | @intFromBool(hi));
                        },
                        5 => {
                            c.r[A] = ~c.r[A];
                            c.setF((f & (S | Z | P | C)) | H | N | (c.r[A] & XY));
                        },
                        // x/y come from a or the flags when the previous op wrote them
                        6 => c.setF((f & (S | Z | P)) | C | (((q ^ f) | c.r[A]) & XY)),
                        7 => c.setF(((f & (S | Z | P | C)) ^ C) | (f & C) << 4 | (((q ^ f) | c.r[A]) & XY)),
                    },
                },
                1 => if (o == 0x76) {
                    c.halted = true;
                } else if (z == 6) {
                    c.r[y] = c.bus.read(c.ea(5));
                } else if (y == 6) {
                    c.bus.write(c.ea(5), c.r[z]);
                } else {
                    c.r[c.ri(y)] = c.r[c.ri(z)];
                },
                2 => c.alu(y, if (z == 6) c.bus.read(c.ea(5)) else c.r[c.ri(z)]),
                else => switch (z) {
                    0 => {
                        c.bus.idle(1);
                        if (c.cond(y)) c.ret();
                    },
                    1 => if (!qq) c.setRp(p, true, c.pop()) else switch (p) {
                        0 => c.ret(),
                        1 => swap(c.r[0..6], c.alt[0..6]),
                        2 => c.pc = c.hl(),
                        3 => {
                            c.bus.idle(2);
                            c.sp = c.hl();
                        },
                    },
                    2 => {
                        c.wz = c.imm16();
                        if (c.cond(y)) c.pc = c.wz;
                    },
                    3 => switch (y) {
                        0 => {
                            c.wz = c.imm16();
                            c.pc = c.wz;
                        },
                        1 => c.cb(),
                        2 => {
                            const n = c.imm();
                            c.bus.out(@as(u16, c.r[A]) << 8 | n, c.r[A]);
                            c.wz = @as(u16, c.r[A]) << 8 | (n +% 1);
                        },
                        3 => {
                            const port = @as(u16, c.r[A]) << 8 | c.imm();
                            c.r[A] = c.bus.in(port);
                            c.wz = port +% 1;
                        },
                        4 => {
                            const v = c.rd16(c.sp);
                            c.bus.idle(1);
                            c.wr16(c.sp, c.hl());
                            c.bus.idle(2);
                            c.setW(4 + c.xy, v);
                            c.wz = v;
                        },
                        5 => swap(c.r[2..4], c.r[4..6]),
                        6, 7 => {
                            c.iff1 = y == 7;
                            c.iff2 = y == 7;
                            c.ei = y == 7;
                        },
                    },
                    4 => {
                        const t = c.imm16();
                        c.wz = t;
                        if (c.cond(y)) {
                            c.bus.idle(1);
                            c.call(t);
                        }
                    },
                    5 => if (!qq) {
                        c.bus.idle(1);
                        c.push(c.rp(p, true));
                    } else if (p == 2) c.ed() else {
                        const t = c.imm16();
                        c.bus.idle(1);
                        c.call(t);
                    },
                    6 => c.alu(y, c.imm()),
                    7 => {
                        c.bus.idle(1);
                        c.call(@as(u16, y) * 8);
                    },
                },
            }
        }

        fn cb(c: *Cpu) void {
            var a = c.hl();
            var o: u8 = undefined;
            if (c.xy != 0) {
                // ddcb d op: the opcode is a plain read, r counts only the two prefixes
                const d = c.imm();
                o = c.imm();
                c.bus.idle(2);
                a +%= sext(d);
                c.wz = a;
            } else o = c.op();
            const x = o >> 6;
            const y: u3 = @truncate(o >> 3);
            const z: u3 = @truncate(o);
            const mem = c.xy != 0 or z == 6;
            const v = if (mem) c.bus.read(a) else c.r[z];
            if (mem) c.bus.idle(1);
            const bit = @as(u8, 1) << y;
            if (x == 1) {
                const b = v & bit;
                return c.setF((c.r[F] & C) | H | (b & S) | (if (b == 0) Z | P else 0) | ((if (mem) @as(u8, @truncate(c.wz >> 8)) else v) & XY));
            }
            const r = switch (x) {
                0 => c.rot(y, v),
                2 => v & ~bit,
                else => v | bit,
            };
            // undocumented: ddcb ops also copy the result into register z
            if (z != 6) c.r[z] = r;
            if (mem) c.bus.write(a, r);
        }

        fn ed(c: *Cpu) void {
            c.xy = 0;
            const o = c.op();
            const y: u3 = @truncate(o >> 3);
            const z: u3 = @truncate(o);
            const p: u2 = @truncate(o >> 4);
            const qq = y & 1 == 1;
            const f = c.r[F];
            if (o >> 6 == 2 and z < 4 and y >= 4) return c.block(y, z);
            if (o >> 6 != 1) return;
            switch (z) {
                0 => {
                    const v = c.bus.in(c.w(0));
                    c.wz = c.w(0) +% 1;
                    c.setF((f & C) | szp(v));
                    if (y != 6) c.r[y] = v;
                },
                1 => {
                    c.bus.out(c.w(0), if (y == 6) 0 else c.r[y]);
                    c.wz = c.w(0) +% 1;
                },
                2 => {
                    c.bus.idle(7);
                    c.adcSbc(c.rp(p, false), !qq);
                },
                3 => {
                    const a = c.imm16();
                    if (qq) c.setRp(p, false, c.rd16(a)) else c.wr16(a, c.rp(p, false));
                    c.wz = a +% 1;
                },
                4 => {
                    const v = c.r[A];
                    c.r[A] = 0;
                    c.alu(2, v);
                },
                5 => {
                    c.iff1 = c.iff2;
                    c.ret();
                },
                6 => c.im = ([4]u2{ 0, 0, 1, 2 })[y & 3],
                7 => switch (y) {
                    0, 1 => {
                        c.bus.idle(1);
                        if (y == 0) c.i = c.r[A] else c.rfsh = c.r[A];
                    },
                    2, 3 => {
                        c.bus.idle(1);
                        const v = if (y == 2) c.i else c.rfsh;
                        c.r[A] = v;
                        c.setF((f & C) | szxy(v) | @as(u8, @intFromBool(c.iff2)) << 2);
                        c.p = true;
                    },
                    4, 5 => {
                        const a = c.hl();
                        const v = c.bus.read(a);
                        c.bus.idle(4);
                        const acc = c.r[A];
                        if (y == 4) {
                            c.bus.write(a, acc << 4 | v >> 4);
                            c.r[A] = (acc & 0xf0) | (v & 0xf);
                        } else {
                            c.bus.write(a, v << 4 | (acc & 0xf));
                            c.r[A] = (acc & 0xf0) | v >> 4;
                        }
                        c.wz = a +% 1;
                        c.setF((f & C) | szp(c.r[A]));
                    },
                    else => {},
                },
            }
        }

        // ldi cpi ini outi and their d/r forms; y bit 0 = decrement, y >= 6 = repeat
        fn block(c: *Cpu, y: u3, z: u3) void {
            const d: u16 = if (y & 1 == 1) 0xffff else 1;
            const a = c.hl();
            c.setW(4, a +% d);
            var f = c.r[F];
            var go = false;
            switch (z) {
                0, 1 => {
                    const v = c.bus.read(a);
                    const bc = c.w(0) -% 1;
                    c.setW(0, bc);
                    const pv: u8 = if (bc != 0) P else 0;
                    if (z == 0) {
                        c.bus.write(c.w(2), v);
                        c.bus.idle(2);
                        c.setW(2, c.w(2) +% d);
                        const n = v +% c.r[A];
                        f = (f & (S | Z | C)) | (n & 0x08) | (n << 4 & 0x20) | pv;
                        go = bc != 0;
                    } else {
                        c.bus.idle(5);
                        const t0 = c.r[A] -% v;
                        const hf = (c.r[A] ^ v ^ t0) & H;
                        const t1 = t0 -% (hf >> 4);
                        f = (szxy(t0) & (S | Z)) | hf | (t1 & 0x08) | (t1 << 4 & 0x20) | pv | N | (f & C);
                        c.wz +%= d;
                        go = bc != 0 and t0 != 0;
                    }
                },
                else => {
                    c.bus.idle(1);
                    var v: u8 = undefined;
                    var k: u16 = undefined;
                    if (z == 2) {
                        v = c.bus.in(c.w(0));
                        c.bus.write(a, v);
                        c.wz = c.w(0) +% d;
                        k = @as(u16, v) + @as(u8, @truncate(c.r[1] +% d));
                        c.r[0] -%= 1;
                    } else {
                        v = c.bus.read(a);
                        c.r[0] -%= 1;
                        c.bus.out(c.w(0), v);
                        c.wz = c.w(0) +% d;
                        k = @as(u16, v) + c.r[5];
                    }
                    const b = c.r[0];
                    const pv = @as(u8, @truncate(k & 7)) ^ b;
                    const hc = k > 255;
                    f = szxy(b) | (v >> 6 & N) | (if (hc) H | C else 0) | par(pv);
                    go = b != 0;
                    // the repeat cycle also rewrites h and p/v (david banks, 2018)
                    if (y >= 6 and go) f = (f & ~@as(u8, H | P)) | if (!hc) par(pv ^ (b & 7)) else if (f & N != 0)
                        @as(u8, @intFromBool(b & 0xf == 0)) << 4 | par(pv ^ ((b -% 1) & 7))
                    else
                        @as(u8, @intFromBool(b & 0xf == 0xf)) << 4 | par(pv ^ ((b +% 1) & 7));
                },
            }
            if (y >= 6 and go) {
                // repeat: rewind pc; x/y leak from its high byte
                c.bus.idle(5);
                c.pc -%= 2;
                c.wz = c.pc +% 1;
                f = (f & ~@as(u8, XY)) | (@as(u8, @truncate(c.pc >> 8)) & XY);
            }
            c.setF(f);
        }
    };
}
