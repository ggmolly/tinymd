bustests:
| busack reads 1 while the z80 owns its bus, 0 once granted; word access semantics (gen-hw.txt)
	moveq #1,d0
	and.b BUSREQ,d0
	moveq #1,d1
	CHECK "Z80 BUSACK RUNNING", 0
| one read ~100 cycles after the request, far past the 5 t-state grant (z80 um busreq timing)
	move.w #0x100,BUSREQ
	moveq #9,d7
1:	dbf d7,1b
	moveq #1,d0
	and.b BUSREQ,d0
	moveq #0,d1
	CHECK "Z80 BUSACK GRANTED", 0
	lea Z80RAM+0x100,a1
	move.b #0x5A,(a1)
	moveq #0,d0
	move.b (a1),d0
	moveq #0x5A,d1
	CHECK "Z80 RAM BYTE", 0
	move.b #0xAA,0x10(a1)
	move.b #0xBB,0x11(a1)
	move.w #0x1234,0x10(a1)
	moveq #0,d0
	move.b 0x10(a1),d0
	lsl.w #8,d0
	move.b 0x11(a1),d0
	move.l #0x12BB,d1
	CHECK "Z80 RAM WORD WRITE", 0
	move.b #0xAA,0x12(a1)
	move.b #0xBB,0x13(a1)
	moveq #0,d0
	move.w 0x12(a1),d0
	move.l #0xAAAA,d1
	CHECK "Z80 RAM WORD READ", 0
| z80 ram is mirrored at 2000-3fff, the bank register and 6100-7eff read ff (gen-hw.txt 2.1)
	moveq #0,d0
	move.b 0x2000(a1),d0
	moveq #0x5A,d1
	CHECK "Z80 RAM MIRROR 68K", 0
	moveq #0,d0
	move.b Z80RAM+0x6000,d0
	move.l #0xFF,d1
	CHECK "Z80 6000 READ 68K", 0
	moveq #0,d0
	move.b Z80RAM+0x7000,d0
	CHECK "Z80 7000 READ 68K", 0
| one wait state per 68000 access to the z80 bus (genesis plus gx mem68k.c, jgenesis timing.rs:
| pac-man 2 audio needs it); 64 byte reads against 64 nop pairs of the same length
	lea Z80RAM+0x1F80,a3
	TIMED "Z80 RAM 68K WAIT", 1, 0, "", "move.b (a3),d0", "nop; nop"
	bsr zrel
| version register bit 5 = no expansion unit (gen-hw.txt); bit 6 = pal (sega manual: vmod)
| against the line count of one frame, 262 ntsc / 313 pal
	moveq #0x20,d0
	and.b 0xA10001,d0
	moveq #0x20,d1
	CHECK "VERSION NO EXPANSION", 0
	WAITV 0x10
	moveq #0,d2
1:	move.b (a4),d0
2:	cmp.b (a4),d0
	beq.s 2b
	addq.w #1,d2
	cmpi.b #0x10,(a4)
	bne.s 1b
	moveq #0,d1
	cmpi.w #290,d2
	bcs.s 3f
	moveq #0x40,d1
3:	moveq #0x40,d0
	and.b 0xA10001,d0
	CHECK "VERSION PAL BIT", 0
| port c (ext) with nothing plugged: inputs read 1, outputs and bit 7 read the last write, ctrl
| and txdata read back, rxdata reads 0, s-ctrl bits 7-4 read back (gen-hw.txt 3.0, sega manual)
	lea 0xA10007,a1
	clr.b 6(a1)
	clr.b (a1)
	moveq #0,d0
	move.b (a1),d0
	moveq #0x7F,d1
	CHECK "IO C INPUTS READ 1", 0
	move.b #0x80,(a1)
	moveq #0,d0
	move.b (a1),d0
	move.l #0xFF,d1
	CHECK "IO C BIT7 LATCH", 0
	move.b #0x7F,6(a1)
	move.b #0x2A,(a1)
	moveq #0,d0
	move.b (a1),d0
	moveq #0x2A,d1
	CHECK "IO C OUTPUT READBACK", 0
	moveq #0,d0
	move.b 6(a1),d0
	moveq #0x7F,d1
	CHECK "IO C CTRL READBACK", 0
	clr.b 6(a1)
	clr.b (a1)
	lea 0xA1001B,a1
	move.b #0x5A,(a1)
	moveq #0,d0
	move.b (a1),d0
	moveq #0x5A,d1
	CHECK "IO C TXDATA READBACK", 0
	st (a1)
	moveq #0,d0
	move.b 2(a1),d0
	moveq #0,d1
	CHECK "IO C RXDATA ZERO", 0
	move.b #0xC0,4(a1)
	moveq #0,d0
	move.b 4(a1),d0
	andi.b #0xF0,d0
	move.l #0xC0,d1
	CHECK "IO C SCTRL READBACK", 0
	clr.b 4(a1)
| banked read of 68k rom, int pulse ~171.5 z80 clocks (blastem genesis.c, hardware measurement):
| an im 1 ack of 13 + handler of 35 t-states (z80 um) retriggers 4 times per pulse
	lea z80prog(pc),a0
	move.w #z80prog_end-z80prog-1,d0
	bsr zints
	moveq #40,d1
	CHECK "Z80 INTS 10 FRAMES", 0
	bsr zreq
	moveq #0,d0
	move.b Z80RAM+0x1F00,d0
	lsl.w #8,d0
	move.b Z80RAM+0x1F01,d0
	bsr zrel
	move.l #0x5345,d1
	CHECK "Z80 BANK ROM READ", 0
| retriggers fit 3 * period + halt latency (<= 4) inside the pulse: 52 -> 4 per frame,
| 62 -> 3 (a whole line pulse gives 4); the halt resumes once per frame, after the last one
	lea zint52(pc),a0
	moveq #zint62-zint52-1,d0
	bsr zints
	moveq #40,d1
	CHECK "Z80 INT PULSE T52", 0
	lea zint62(pc),a0
	moveq #zim0-zint62-1,d0
	bsr zints
	move.l d1,d4
	moveq #30,d1
	CHECK "Z80 INT PULSE T62", 0
	move.l d4,d0
	moveq #10,d1
	CHECK "Z80 HALT WAKES", 0
| in im 0 the ff on the data bus is rst 38h, with the same 13 t-states (gen-hw.txt 2.4, z80 um)
	lea zim0(pc),a0
	moveq #zei-zim0-1,d0
	bsr zints
	moveq #30,d1
	CHECK "Z80 IM0 RST38", 0
| the int is a level: ei ~105-140 t-states after v turns e0 still takes it (pulse ~51-222),
| ei two lines later does not, it is lost rather than kept pending (gen-hw.txt 2.4)
	lea zei(pc),a0
	moveq #zei2-zei-1,d0
	bsr zints
	moveq #10,d1
	CHECK "Z80 EI DURING INT", 0
	lea zei2(pc),a0
	moveq #zregs-zei2-1,d0
	bsr zints
	moveq #0,d1
	CHECK "Z80 EI AFTER INT", 0
| after reset af = sp = ffff, i = r = 0, iff = 0 (z80-documented 2.4, z80 um); r counts 9
| opcode fetches (ed prefixes count twice) up to ld a,r
	lea zregs(pc),a0
	moveq #zver-zregs-1,d0
	bsr zints
	moveq #0,d1
	CHECK "Z80 NO INT AFTER RESET", 0
	bsr zreq
	lea Z80RAM+0x1F20,a1
	bsr zword
	move.l #0xFFFF,d1
	CHECK "Z80 SP AFTER RESET", 0
	lea Z80RAM+0x1FFE,a1
	bsr zword
	CHECK "Z80 AF AFTER RESET", 0
	lea Z80RAM+0x1F23,a1
	bsr zword
	moveq #0x09,d1
	CHECK "Z80 I R AFTER RESET", 0
	bsr zrel
| the bank register takes bit 0 of each write as the next of address bits 15-23; a tenth write
| shifts the first out; the z80 reads the version register at $a10001 (gen-hw.txt 2.3)
	lea zver(pc),a0
	moveq #zver10-zver-1,d0
	bsr zbyte
	move.b 0xA10001,d1
	CHECK "Z80 BANK VERSION REG", 0
	bsr zreq
	moveq #0,d0
	move.b Z80RAM+0x1F31,d0
	move.l #0xFF,d1
	CHECK "Z80 6000 READ Z80", 0
	moveq #0,d0
	move.b Z80RAM+0x1F32,d0
	moveq #0x21,d1			| zver's second byte
	CHECK "Z80 RAM MIRROR Z80", 0
	bsr zrel
	lea zver10(pc),a0
	moveq #zverq-zver10-1,d0
	bsr zbyte
	move.b 0xA10001,d1
	CHECK "Z80 BANK 10 WRITES", 0
| the 68000 shifts the same bits in through $a06000 (gen-hw.txt 2.1), over the bank 0 zverq
| sets first (~200 t-states, under the 2 lines waited)
	lea zverq(pc),a0
	moveq #zverq_end-zverq-1,d0
	bsr z80load
	moveq #1,d7
	bsr wlines
	bsr zreq
	lea Z80RAM+0x6000,a1
	move.w #0x142,d1
	moveq #8,d7
4:	move.b d1,(a1)
	lsr.w #1,d1
	dbf d7,4b
	move.b #1,Z80RAM+zverq_end-zverq-1
	bsr zrel
	bsr zget
	move.b 0xA10001,d1
	CHECK "Z80 BANK SET BY 68K", 0
| unused bus bits read the msb of the next opcode with the lsb zero (gen-hw.txt, memtest_68k
| hardware column: 4e00 at 400000, a00000 without the bus, a11200, a11100 + busack)
	OPENBUS "OPEN BUS 400000", 0x400000, 0x4E00
	OPENBUS "OPEN BUS Z80 NO BUSREQ", Z80RAM, 0x4E00
	OPENBUS "OPEN BUS A11200", Z80RST, 0x4E00
	OPENBUS "OPEN BUS A11100 RUN", BUSREQ, 0x4F00
	OPENBUS "OPEN BUS C00018", 0xC00018, 0x4E71
| 68000 writes to z80 ram are ignored while the z80 owns its bus (gen-hw.txt 2.2)
	bsr zreq
	lea Z80RAM+0x1E80,a1
	move.b #0x11,(a1)
	bsr zrel
	move.b #0x5A,(a1)
	bsr zreq
	moveq #0,d0
	move.b (a1),d0
	bsr zrel
	moveq #0x11,d1
	CHECK "Z80 RAM WRITE NO BUSREQ", 0
| the z80 grants the bus at the end of its current machine cycle, at most 5 t-states (75 mclk)
| in halt (z80 um, busreq timing); the read comes ~20 cycles (140 mclk) after the write
	lea BUSREQ,a1
	move.w #0x100,(a1)
	nop
	nop
	nop
	moveq #1,d0
	and.b (a1),d0
	moveq #0,d1
	CHECK "BUSACK 3 NOPS AFTER REQ", 0
	OPENBUS "OPEN BUS A11100 REQ", BUSREQ, 0x4E00
	move.w #0,(a1)
	moveq #1,d0
	and.b (a1),d0
	moveq #1,d1
	CHECK "BUSACK AT RELEASE", 0
| z80 ram is unreachable while the z80 is in reset and writes are ignored, busack reads 1
| even with busreq; out of reset it grants the held busreq at once (gen-hw.txt 2.2, plutiedev)
	bsr zreq
	lea Z80RAM+0x1E00,a1
	move.b #0x11,(a1)
	move.w #0,Z80RST
	moveq #1,d0
	and.b BUSREQ,d0
	moveq #1,d1
	CHECK "BUSACK IN RESET", 0
	move.b #0x5A,(a1)
	move.w #0x100,Z80RST
	moveq #19,d7
5:	dbf d7,5b
	moveq #1,d0
	and.b BUSREQ,d0
	moveq #0,d1
	CHECK "BUSACK AFTER RESET OFF", 0
	bsr zreq
	moveq #0,d0
	move.b (a1),d0
	moveq #0x11,d1
	CHECK "Z80 RAM IN RESET+REQ", 0
	move.w #0,Z80RST
	bsr zrel
	move.b #0x5A,(a1)
	move.w #0x100,Z80RST
	bsr zreq
	moveq #0,d0
	move.b (a1),d0
	moveq #0x11,d1
	CHECK "Z80 RAM IN RESET NO REQ", 0
| the ym2612 shares the z80 reset line (gen-hw.txt 2.2): a running timer a flag (high nibble)
| is cleared and stays clear after a 600 cycle reset (plutiedev: at least 192)
	lea YM,a0
	YMW 0x24, 0xFF
	YMW 0x25, 0x03
	YMW 0x27, 0x15
	moveq #3,d7
	bsr wlines
	moveq #1,d4
	and.b (a0),d4
	lsl.b #4,d4
	move.w #0,Z80RST
	moveq #59,d7
6:	dbf d7,6b
	move.w #0x100,Z80RST
	bsr zreq
	moveq #3,d7
	bsr wlines
	moveq #3,d0
	and.b (a0),d0
	or.b d4,d0
	bsr zrel
	moveq #0x10,d1
	CHECK "YM RESET BY Z80 RESET", 0
| each z80 access to the 68k bus stalls the 68000 ~9.7 cycles (jgenesis timing.rs, measured
| with a test rom on hardware); in tenths of a cycle, ram loop as the baseline; tol: 1 cycle
	bsr h32
	lea zram(pc),a0
	bsr zcost
	move.l d0,d4
	lea zbank(pc),a0
	bsr zcost
	sub.l d4,d0
	mulu #200,d0
	mulu #7,d1
	divu d1,d0
	andi.l #0xFFFF,d0
	moveq #97,d1
	CHECK "Z80 BANK 68K STALL X10", 10
| z80 = mclk / 15, 228 t-states per line; loop t-states x10 from the z80 um, tol 2: +-1 pass
| and the setup in the 200 line window; z80 ram and ym2612 sit on the z80 bus without waits
	lea zt(pc),a0
	moveq #ztram-zt-1,d0
	bsr zrate
	move.l #340,d1
	CHECK "Z80 LOOP T X10", 2
	lea ztram(pc),a0
	moveq #ztym-ztram-1,d0
	bsr zrate
	move.l #470,d1
	CHECK "Z80 RAM READ T X10", 2
	lea ztym(pc),a0
	moveq #ztbank-ztym-1,d0
	bsr zrate
	move.l #470,d1
	CHECK "Z80 YM READ T X10", 2
| a z80 access to the 68k side (bank, vdp hv, psg: plutiedev hardware-issues) waits 3 t-states
| on average for the 68k bus (gpgx memz80.c, jgenesis); tol 5: it varies with the 68k bus phase
	lea ztbank(pc),a0
	moveq #ztvdp-ztbank-1,d0
	bsr zrate
	move.l #500,d1
	CHECK "Z80 BANK READ T X10", 5
	lea ztvdp(pc),a0
	moveq #ztpsg-ztvdp-1,d0
	bsr zrate
	move.l #500,d1
	CHECK "Z80 VDP HV READ T X10", 5
	lea ztpsg(pc),a0
	moveq #zt_end-ztpsg-1,d0
	bsr zrate
	move.l #500,d1
	CHECK "Z80 PSG WRITE T X10", 5
	lea z80halt(pc),a0
	moveq #1,d0
	bsr z80load
	rts


| a0 = z80 loop -> d0 = h32 units of rloop while it runs, d1 = its read count
zcost:	moveq #zram_end-zram-1,d0
	bsr z80load
	move.w #0,Z80RST		| held until the timed run
	lea zcrun(pc),a0
	bsr timeit
	move.l d0,-(sp)
	bsr zreq
	moveq #0,d1
	move.b Z80RAM+0x1F11,d1
	lsl.w #8,d1
	move.b Z80RAM+0x1F10,d1
	bsr zrel
	move.l (sp)+,d0
	rts
zcrun:	move.w #0x100,Z80RST
	bsr rloop
	move.w #0x100,BUSREQ
	rts

| a0 = zt loop, d0 = length - 1 -> d0 = its t-states x10, from the passes in lines 0-200
zrate:	bsr z80load
	move.w #0,Z80RST		| held until the window opens
	bsr frame0
	move.w #0x100,Z80RST
	WAITV 0xC8
	bsr zreq
	lea Z80RAM+0x1F10,a1
	bsr zword
	bsr zrel
	move.l d0,d1
	move.l #2280*200,d0
	divu d1,d0
	andi.l #0xFFFF,d0
	rts

| a1 = little endian word in z80 ram -> d0
zword:	moveq #0,d0
	move.b 1(a1),d0
	lsl.w #8,d0
	move.b (a1),d0
	rts

| a0 = z80 program, d0 = length - 1 -> d0 = int acceptances ($1f02), d1 = halt wakes ($1f03)
| over 10 frames
zints:	bsr z80load
	WAITV 0x11
	WAITV 0x10
	bsr zreq
	move.b Z80RAM+0x1F02,d2
	move.b Z80RAM+0x1F03,d3
	bsr zrel
	moveq #9,d7
1:	WAITV 0x11
	WAITV 0x10
	dbf d7,1b
	bsr zreq
	moveq #0,d0
	move.b Z80RAM+0x1F02,d0
	moveq #0,d1
	move.b Z80RAM+0x1F03,d1
	bsr zrel
	sub.b d2,d0
	sub.b d3,d1
	rts

| a0 = z80 program, d0 = length - 1 -> d0 = the byte it leaves at $1f30 within 4 lines
zbyte:	bsr z80load
zget:	moveq #3,d7
	bsr wlines
	bsr zreq
	moveq #0,d0
	move.b Z80RAM+0x1F30,d0
	bra zrel

| a0 = address -> d0 = word read, the nop is the last prefetch before it
obus:	moveq #0,d0
	move.w (a0),d0
	nop
	rts


z80halt:
	.byte 0xF3, 0x76			| di, halt
| bank 0, copy 68k $100-$101 to $1f00, then count int acceptances at $1f02
z80prog:
	.byte 0xF3, 0x31, 0x00, 0x20		| di, ld sp,2000h
	.byte 0xED, 0x56			| im 1
	.byte 0x21, 0x00, 0x60, 0x06, 0x09, 0xAF	| ld hl,6000h, ld b,9, xor a
	.byte 0x77, 0x10, 0xFD			| ld (hl),a, djnz
	.byte 0x3A, 0x00, 0x81, 0x32, 0x00, 0x1F	| ld a,(8100h), ld (1f00h),a
	.byte 0x3A, 0x01, 0x81, 0x32, 0x01, 0x1F	| ld a,(8101h), ld (1f01h),a
	.byte 0xFB, 0x18, 0xFE			| ei, jr $
	.space 0x38-(.-z80prog)
	.byte 0x21, 0x02, 0x1F, 0x34, 0xFB, 0xC9	| ld hl,1f02h, inc (hl), ei, ret
z80prog_end:
| im \im, count int acceptances at $1f02 and halt wakes at $1f03; handler 48 + \pad t-states
	.macro ZINT im, pad:vararg
zs\@:	.byte 0xF3, 0x31, 0x00, 0x20		| di, ld sp,2000h
	.byte 0xED, 0x46+(\im<<4)		| im \im
	.byte 0xFB, 0x76, 0x21, 0x03, 0x1F	| ei, halt, ld hl,1f03h
	.byte 0x34, 0x18, 0xF9			| inc (hl), jr halt
	.space 0x38-(.-zs\@)
	.byte 0x21, 0x02, 0x1F, 0x34, \pad	| ld hl,1f02h, inc (hl), pad
	.byte 0xFB, 0xC9			| ei, ret
	.endm
zint52:	ZINT 1, 0x00				| nop
zint62:	ZINT 1, 0x00, 0x00, 0x23		| nop, nop, inc hl
zim0:	ZINT 0, 0x00, 0x00, 0x23
| wait for v = \v, 93 t-states, ei, wait for v = \v + 2, di, again; the handler does not ei
	.macro ZEI v
zs\@:	.byte 0xF3, 0x31, 0x00, 0x20, 0xED, 0x56	| di, ld sp,2000h, im 1
	.byte 0x3A, 0x08, 0x7F, 0xFE, \v, 0x20, 0xF9	| ld a,(7f08h), cp v, jr nz
	.byte 0x06, 0x07, 0x10, 0xFE, 0xFB		| ld b,7, djnz $, ei
	.byte 0x3A, 0x08, 0x7F, 0xFE, \v+2, 0x20, 0xF9	| ld a,(7f08h), cp v+2, jr nz
	.byte 0xF3, 0x18, 0xEA				| di, jr to the first wait
	.space 0x38-(.-zs\@)
	.byte 0x21, 0x02, 0x1F, 0x34, 0xC9		| ld hl,1f02h, inc (hl), ret
	.endm
zei:	ZEI 0xE0
zei2:	ZEI 0xE2
| stores sp, af, i, r as reset left them, ei is never run
zregs:	.byte 0xED, 0x73, 0x20, 0x1F		| ld (1f20h),sp
	.byte 0x31, 0x00, 0x20			| ld sp,2000h
	.byte 0xF5, 0xED, 0x57, 0x32, 0x24, 0x1F	| push af, ld a,i, ld (1f24h),a
	.byte 0xED, 0x5F, 0x32, 0x23, 0x1F	| ld a,r, ld (1f23h),a
	.byte 0x18, 0xFE			| jr $
	.space 0x38-(.-zregs)
	.byte 0x21, 0x02, 0x1F, 0x34, 0xFB, 0xC9	| ld hl,1f02h, inc (hl), ei, ret
| bank 142h ($a10000) shifted in lsb first, then $8001 -> $1f30, $6000 -> $1f31, $2001 -> $1f32
	.macro ZVER pre:vararg
	.byte 0xF3, 0x21, 0x00, 0x60		| di, ld hl,6000h
	.ifnb \pre
	.byte \pre
	.endif
	.irp b, 0, 1, 0, 0, 0, 0, 1, 0, 1
	.byte 0x36, \b				| ld (hl),b
	.endr
	.byte 0x3A, 0x01, 0x80, 0x32, 0x30, 0x1F	| ld a,(8001h), ld (1f30h),a
	.byte 0x3A, 0x00, 0x60, 0x32, 0x31, 0x1F	| ld a,(6000h), ld (1f31h),a
	.byte 0x3A, 0x01, 0x20, 0x32, 0x32, 0x1F	| ld a,(2001h), ld (1f32h),a
	.byte 0x76				| halt
	.endm
zver:	ZVER
zver10:	ZVER 0x36, 0x01			| ld (hl),1 shifted out by the next nine
| bank 0, waits for the flag byte at its end, then $8001 -> $1f30
zverq:	.byte 0xF3, 0x21, 0x00, 0x60, 0x06, 0x09, 0xAF	| di, ld hl,6000h, ld b,9, xor a
	.byte 0x77, 0x10, 0xFD				| ld (hl),a, djnz
	.byte 0x3A, zverq_end-zverq-1, 0x00, 0xB7, 0x28, 0xFA	| ld a,(flag), or a, jr z
	.byte 0x3A, 0x01, 0x80, 0x32, 0x30, 0x1F	| ld a,(8001h), ld (1f30h),a
	.byte 0x76, 0x00			| halt, flag
zverq_end:
| bank 0, then count reads of \addr in hl, stored at $1f10
	.macro ZLOOP addr
	.byte 0xF3, 0x21, 0x00, 0x60, 0x06, 0x09, 0xAF	| di, ld hl,6000h, ld b,9, xor a
	.byte 0x77, 0x10, 0xFD, 0x21, 0x00, 0x00	| ld (hl),a, djnz, ld hl,0
	.byte 0x3A, \addr&0xFF, \addr>>8, 0x23		| ld a,(addr), inc hl
	.byte 0x22, 0x10, 0x1F, 0x18, 0xF7		| ld (1f10h),hl, jr
	.endm
zram:	ZLOOP 0x1000
zram_end:
zbank:	ZLOOP 0x8000
| bank 0, a = 9fh (psg silent), then count passes of \body + 34 t-states in hl at $1f10
	.macro ZT body:vararg
	.byte 0xF3, 0x21, 0x00, 0x60, 0xAF		| di, ld hl,6000h, xor a
	.byte 0x77, 0x77, 0x77, 0x77, 0x77, 0x77, 0x77, 0x77, 0x77	| ld (hl),a x9
	.byte 0x3E, 0x9F, 0x21, 0x00, 0x00		| ld a,9fh, ld hl,0
zl\@:	.byte \body
	.byte 0x23, 0x22, 0x10, 0x1F, 0x18		| inc hl, ld (1f10h),hl, jr
	.byte zl\@-.-1
	.endm
zt:	ZT
ztram:	ZT 0x3A, 0x00, 0x10			| ld a,(1000h)
ztym:	ZT 0x3A, 0x00, 0x40			| ld a,(4000h)
ztbank:	ZT 0x3A, 0x00, 0x80			| ld a,(8000h)
ztvdp:	ZT 0x3A, 0x08, 0x7F			| ld a,(7f08h)
ztpsg:	ZT 0x32, 0x11, 0x7F			| ld (7f11h),a
zt_end:
	.even
