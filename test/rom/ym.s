ymtests:
| ym2612 busy: set by data writes only, for 32 internal cycles of 6 clocks = 192 68k cycles
| (nuked-opn2 write_busy_cnt, gpgx fm_cycles_busy, blastem BUSY_CYCLES)
	bsr h32
	bsr zreq
	lea YM,a0
	YMW 0x27, 0x30
	YMW 0x2B, 0
	moveq #0,d0
	move.b (a0),d0
	andi.b #0x80,d0
	move.l #0x80,d1
	CHECK "YM BUSY AFTER WRITE", 0
	lea YM,a0
	bsr ymidle
	move.b #0x2B,(a0)
	moveq #0,d0
	move.b (a0),d0
	andi.b #0x80,d0
	moveq #0,d1
	CHECK "YM NO BUSY AFTER ADDR", 0
	lea YM,a0
	bsr ymidle
	move.b #0x30,2(a0)
	move.b #0,3(a0)
	moveq #0,d0
	move.b (a0),d0
	andi.b #0x80,d0
	move.l #0x80,d1
	CHECK "YM BUSY AFTER PART 2", 0
| busy seen by a read 16 + 4n cycles after the data write (nop sweep): 192 from the first ym
| clock edge after the write (0-6 late) + 0-3 for the 4 cycle step + ~3 rom refresh
	moveq #0,d4
	bsr ymsweep
	move.l #198,d1
	CHECK "YM BUSY CYCLES", 6
	moveq #2,d4
	bsr ymsweep
	move.l #198,d1
	CHECK "YM BUSY CYCLES PART 2", 6
| timers: a ticks every 144 clocks, b every 16 a ticks = 2304 (nemesis, ym2612 reference
| thread: TimerA = 144 * (1024 - NA) / M); measured between two overflows so the load
| phase cancels out; 22 = poll loop step (19) + one hv unit (3)
	lea YM,a0
	YMW 0x24, 0xFF
	YMW 0x25, 0x00
	moveq #0x15,d3
	moveq #0,d4
	bsr ymper
	move.l #576,d1
	CHECK "YM TIMER A 4 TICKS", 22
	lea YM,a0
	YMW 0x24, 0xFD
	YMW 0x25, 0x02
	bsr ymper
	move.l #1440,d1
	CHECK "YM TIMER A 10 TICKS", 22
	lea YM,a0
	YMW 0x24, 0xE7
	YMW 0x25, 0x00
	bsr ymper
	move.l #14400,d1
	CHECK "YM TIMER A 100 TICKS", 22
	lea YM,a0
	YMW 0x24, 0xC0
	YMW 0x25, 0x00
	bsr ymper
	move.l #36864,d1
	CHECK "YM TIMER A 256 TICKS", 22
	lea YM,a0
	YMW 0x26, 0xFF
	moveq #0x2A,d3
	moveq #1,d4
	bsr ymper
	move.l #2304,d1
	CHECK "YM TIMER B 1 TICK", 22
	lea YM,a0
	YMW 0x26, 0xFC
	bsr ymper
	move.l #9216,d1
	CHECK "YM TIMER B 4 TICKS", 22
	lea YM,a0
	YMW 0x26, 0xF6
	bsr ymper
	move.l #23040,d1
	CHECK "YM TIMER B 10 TICKS", 22
| overflow flag: set only when enabled, stays set until a reset bit write, and load = 0
| stops the counter (ym2608 manual reg 27h, nemesis timer notes, nuked OPN2_DoTimerA)
	lea YM,a0
	YMW 0x24, 0xE7
	YMW 0x25, 0x00
	YMW 0x27, 0x15
1:	btst #0,(a0)
	beq.s 1b
	move.w #2160,d0
2:	dbf d0,2b			| ~1.5 periods: one more overflow, so a toggling flag reads 0
	moveq #1,d0
	and.b (a0),d0
	moveq #1,d1
	CHECK "YM TA FLAG STICKY", 0
	lea YM,a0
	YMW 0x27, 0x15
	bsr ymidle
	moveq #1,d0
	and.b (a0),d0
	moveq #0,d1
	CHECK "YM TA RESET CLEARS", 0
	lea YM,a0
	YMW 0x24, 0xFD
	YMW 0x25, 0x02
	YMW 0x27, 0x11
	bsr ymwait
	moveq #1,d0
	and.b (a0),d0
	moveq #0,d1
	CHECK "YM TA NO FLAG DISABLED", 0
	lea YM,a0
	YMW 0x27, 0x14
	bsr ymwait
	moveq #1,d0
	and.b (a0),d0
	moveq #0,d1
	CHECK "YM TA STOPPED LOAD=0", 0
	lea YM,a0
	YMW 0x27, 0x30
	YMW 0x26, 0xFF
	YMW 0x27, 0x28
	bsr ymwait
	moveq #2,d0
	and.b (a0),d0
	moveq #0,d1
	CHECK "YM TB STOPPED LOAD=0", 0
| a 0>1 load edge restarts timer a from its register: the load is taken at the next sample
| slot (0-144 clocks, nuked cycles == 2), then 14400 + 0-19 poll + 12 from hv sample to write
	bsr ymrestart
	move.l #14493,d1
	CHECK "YM TA LOAD RESTARTS", 85
| status: only a04000 reads the chip, a04001-3 return the last a04000 value on the
| discrete ym2612 (nuked ym2612 mode, blastem last_status; stef: busy reads on port 0 only);
| the integrated ym3438 of later consoles answers on all four (nuked readmode)
	lea YM,a0
	YMW 0x27, 0x15
1:	btst #0,(a0)
	beq.s 1b
	move.b #0x27,(a0)		| no a04000 read from here on: the last one saw 01
	move.b #0x30,1(a0)
	move.w #100,d0
2:	dbf d0,2b			| busy and flag are now 0 inside the chip
	moveq #0,d0
	move.b 1(a0),d0
	swap d0
	move.b 2(a0),d0
	lsl.w #8,d0
	move.b 3(a0),d0
	move.l #0x00010101,d1
	CHECK "YM A04001-3 LAST STATUS", 0
	lea YM,a0
	moveq #0,d0
	move.b (a0),d0
	move.b 2(a0),d0
	moveq #0,d1
	CHECK "YM A04002 AFTER A04000", 0
| csm key-on (reg 27h = 80h) and the psg have no readable state: not observable here
	bsr ymz80
	rts

| a0 = YM -> waits for busy to clear
ymidle:	btst #7,(a0)
	bne.s ymidle
	rts

| ~2 ms: several timer a periods of 10 ticks and timer b of 1 tick
ymwait:	move.w #2000,d0
1:	dbf d0,1b
	rts

| d4 = part offset (0/2) -> d0 = cycles from the data write to the first read without busy
ymsweep:
	lea YM,a0
	lea (a0,d4.w),a2
	lea 1(a2),a3
	moveq #0,d1
	moveq #0,d3
1:	lea 9f(pc),a1
	move.w d3,d0
	add.w d0,d0
	suba.w d0,a1
	bsr ymidle
	move.b #0x30,(a2)
	move.b d1,(a3)			| nw np: the write is the first bus cycle
	jmp (a1)			| np np
	.rept 63
	nop
	.endr
9:	move.b (a0),d0			| nr np: 16 + 4n cycles after the write
	bpl.s 2f
	addq.w #1,d3
	cmpi.w #64,d3
	bcs.w 1b
2:	moveq #0,d0
	move.w d3,d0
	lsl.w #2,d0
	addi.w #16,d0
	rts

| d3 = reg 27h start value, d4 = flag bit -> d0 = cycles between two overflows
ymper:	lea YM,a0
	move.w #0x2700,sr
	bsr frame0
	bsr ymidle
	move.b #0x27,(a0)
	move.b d3,1(a0)
1:	btst d4,(a0)
	beq.s 1b
	move.w (a4),d5
	bsr ymidle
	move.b #0x27,(a0)
	move.b d3,1(a0)			| reset, load stays 1 so the counter runs on
	bsr ymidle			| the reset has landed once busy clears
2:	btst d4,(a0)
	beq.s 2b
	move.w (a4),d6
ymspan:	move.w d6,d0
	bsr lin
	move.l d0,-(sp)
	move.w d5,d0
	bsr lin
	move.l (sp)+,d1
	sub.l d0,d1
	move.l d1,d0
	bsr u2cyc
	lea YM,a0
	YMW 0x27, 0x30
	rts

| timer a = 100 ticks: overflow, stop, reload ~5000 cycles later -> d0 = reload to overflow
ymrestart:
	lea YM,a0
	YMW 0x24, 0xE7
	YMW 0x25, 0x00
	move.w #0x2700,sr
	bsr frame0
	YMW 0x27, 0x15
1:	btst #0,(a0)
	beq.s 1b
	YMW 0x27, 0x14
	move.w #500,d0
2:	dbf d0,2b
	bsr ymidle
	move.b #0x27,(a0)
	move.w (a4),d5
	move.b #0x15,1(a0)
	bsr ymidle
3:	btst #0,(a0)
	beq.s 3b
	move.w (a4),d6
	bra.w ymspan

| z80 writes the ym and polls busy: bit 7,(hl) samples 15 + 28n t-states after the write,
| busy ends 192 * 7 / 15 = 90-93 t-states after it, so the 4th poll is the first clear one
ymz80:	lea zym(pc),a0
	moveq #zym_end-zym-1,d0
	bsr z80load
	bsr wait40
	bsr zreq
	moveq #0,d0
	move.b Z80RAM+0x1F00,d0
	moveq #4,d1
	CHECK "Z80 YM BUSY POLLS", 0
	lea z80halt(pc),a0
	moveq #1,d0
	bsr z80load
	rts
zym:	.byte 0xF3, 0x21, 0x00, 0x40, 0x36, 0x2B	| di, ld hl,4000h, ld (hl),2bh
	.byte 0x06, 0x00, 0xAF, 0x32, 0x01, 0x40	| ld b,0, xor a, ld (4001h),a
	.byte 0x04, 0xCB, 0x7E, 0x20, 0xFB		| inc b, bit 7,(hl), jr nz
	.byte 0x78, 0x32, 0x00, 0x1F, 0x18, 0xFE	| ld a,b, ld (1f00h),a, jr $
zym_end:
	.even
