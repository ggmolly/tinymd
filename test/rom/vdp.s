| \n sprite list at \sat with sprites \first.. on line 100; with \exp: one frame shown,
| d0 = sprite status bits, d1 = \exp
	.macro SPR n, first, sat, exp
	move.w #\n-1,d7
	move.w #\first,d5
	move.l #(VRAMW+((\sat&0x3fff)<<16)+(\sat>>14)),d6
	bsr sprites
	.ifnb \exp
	bsr spritestatus
	moveq #\exp,d1
	.endif
	.endm

| samples the hv counter 12000 times, 12 cycles apart (with a dbf every 16)
hvsample:
	moveq #1,d7			| let a h32/h40 switch settle
	bsr wlines
	lea BUF,a0
	move.w #749,d7
1:	.rept 16
	move.w (a4),(a0)+
	.endr
	dbf d7,1b
| -> d2 = last h before the jump << 8 | first h after it, d4 = lowest h seen with a new v
	lea BUF,a0
	moveq #0,d2
	move.w #0xFF,d3
	move.w #0xFF,d4
	move.w (a0)+,d5
	move.w #11998,d7
2:	move.w (a0)+,d0
	moveq #0,d1
	move.b d0,d1
	move.w d0,d6
	eor.w d5,d6
	lsr.w #8,d6
	beq.s 3f
	cmp.w d4,d1
	bcc.s 3f
	move.w d1,d4
3:	move.w d0,d5
	cmpi.b #0xE0,d1
	bcc.s 4f
	cmpi.b #0x80,d1
	bcs.s 5f
	cmp.w d2,d1
	bls.s 5f
	move.w d1,d2
	bra.s 5f
4:	cmp.w d3,d1
	bcc.s 5f
	move.w d1,d3
5:	dbf d7,2b
	lsl.w #8,d2
	or.w d3,d2
	rts

| status/hv pairs 12 cycles apart -> d4 = lowest h read after hblank rose, d5 = after it fell
hbsample:
	moveq #1,d7
	bsr wlines
	lea BUF,a0
	move.w #749,d7
1:	.rept 8
	move.w (a6),(a0)+
	move.w (a4),(a0)+
	.endr
	dbf d7,1b
	lea BUF,a0
	move.w #0xFF,d4
	move.w #0xFF,d5
	move.w (a0),d3
	move.w #5998,d7
2:	move.w (a0)+,d0
	moveq #0,d1
	move.b 1(a0),d1
	addq.l #2,a0
	eor.w d0,d3
	btst #2,d3
	beq.s 4f
	btst #2,d0
	beq.s 3f
	cmp.w d4,d1
	bcc.s 4f
	move.w d1,d4
	bra.s 4f
3:	cmp.w d5,d1
	bcc.s 4f
	move.w d1,d5
4:	move.w d0,d3
	dbf d7,2b
	rts

| \fn moves \n units (length registers = \n >> \shift, \reg written first) and 2 * \n units
| from line 0 on -> checks the units per line
	.macro RATE2 name, fn, n, shift, reg, exp
	lea \fn(pc),a0
	move.w #\n,d3
	moveq #\shift,d4
	move.w #\reg,d6
	bsr rate2
	move.l #\exp,d1
	CHECK "\name", 0
	.endm

| d3 = n -> d0 = n * LM / (time of 2 * n - time of n): the start and end latency cancel out
rate2:	movem.l d3/a0,-(sp)
	bsr 1f
	move.l d0,d5
	add.w d3,d3
	move.l 4(sp),a0
	bsr 1f
	sub.l d5,d0
	movem.l (sp)+,d3/a0
	move.l d0,d1
	move.w LM,d0
	mulu d3,d0
	move.l d1,d2
	lsr.l #1,d2
	add.l d2,d0
	divu d1,d0
	andi.l #0xFFFF,d0
	rts
1:	move.w d6,(a6)
	move.w d3,d0
	lsr.w d4,d0
	move.w #0x9300,d1
	move.b d0,d1
	move.w d1,(a6)
	lsr.w #8,d0
	ori.w #0x9400,d0
	move.w d0,(a6)
	bra timeit

vdptests:
| hv counter progression: nemesis, spritesmind "hv counter progression" thread
	bsr h40
	move.w #0x8104,(a6)
	bsr hvsample
	move.l d4,-(sp)
	move.l d2,d0
	move.l #0xB6E4,d1
	CHECK "H40 H JUMP B6>E4", 0
	move.l (sp)+,d0
	move.l #0xA5,d1
	CHECK "H40 V INC AT H", 0
	bsr h32
	bsr hvsample
	move.l d4,-(sp)
	move.l d2,d0
	move.l #0x93E9,d1
	CHECK "H32 H JUMP 93>E9", 0
	move.l (sp)+,d0
	move.l #0x85,d1
	CHECK "H32 V INC AT H", 0
| hblank set at b3 and cleared at 06 (h40, same thread); the hv read lands 84 mclk later,
| which crosses the half-width b6/e4 steps on the rising edge
	bsr h40
	move.w #0x8144,(a6)
	bsr hbsample
	move.l d5,-(sp)
	move.l d4,d0
	move.l #0xE6,d1
	CHECK "HBLANK SET (+84MCLK)", 1
	move.l (sp)+,d0
	moveq #0x0B,d1
	CHECK "HBLANK CLR (+84MCLK)", 1
| v counter: ntsc v28 runs 00-ea then e5-ff, pal v28 00-ff, 00-02, ca-ff
	bsr vjump
	move.l #0xEAE5,d1
	btst #6,0xA10001
	beq.s 3f
	move.w #0x02CA,d1
3:	CHECK "V28 V JUMP", 0
| vint at line e0 (genvdp 4.); a stale pending f flag may fire first, so take the second one
	move.w #0x8164,(a6)
	stop #0x2500
	stop #0x2500
	move.w #0x2700,sr
	move.w #0x8144,(a6)
	moveq #0,d0
	move.b VINTHV,d0
	move.l #0xE0,d1
	CHECK "VINT AT V=E0", 0
| f flag stays set when vint is disabled (nemesis, hv counter thread); the vint above
| was acked in this frame, so look at the next one
	WAITV 0x10
	WAITV 0xE2
	move.w (a6),d0
	andi.l #0x80,d0
	move.l #0x80,d1
	CHECK "F FLAG IN VBLANK", 0
	WAITV 0x40
	move.w (a6),d0
	andi.l #0x80,d0
	move.l #0x80,d1
	CHECK "F FLAG STICKY", 0
| vblank flag: forced when the display is off, set at v=e0, cleared at v=ff
	move.w #0x8104,(a6)
	WAITV 0x50
	moveq #8,d0
	and.w (a6),d0
	moveq #8,d1
	CHECK "VBLANK DISPLAY OFF", 0
| display off forces vblank but hblank keeps toggling (exodus TestBlankingFlags hardware row):
| d0 = flags seen set << 4 | flags seen clear, over ~130 lines
	moveq #0,d0
	moveq #0,d2
	move.w #1999,d7
1:	move.w (a6),d1
	or.w d1,d2
	not.w d1
	or.w d1,d0
	dbf d7,1b
	andi.l #0xC,d0
	andi.w #0xC,d2
	lsl.w #4,d2
	or.w d2,d0
	move.l #0xC4,d1
	CHECK "BLANK FLAGS DISP OFF", 0
	move.w #0x8144,(a6)
	WAITV 0x50
	moveq #8,d0
	and.w (a6),d0
	moveq #0,d1
	CHECK "VBLANK ACTIVE", 0
	WAITV 0xE0
	moveq #8,d0
	and.w (a6),d0
	moveq #8,d1
	CHECK "VBLANK AT V=E0", 0
	tst.b PALF
	beq.s 1f
	WAITV 0xCA			| pal: the first ff is line 255, still in vblank
1:	WAITV 0xFF
	moveq #8,d0
	and.w (a6),d0
	moveq #0,d1
	CHECK "VBLANK AT V=FF", 0
| hint counter: decremented on lines 0-224, reloaded on 225-261 and on expiry, not on write (genvdp)
	move.w #0x8A00,d0
	move.w d0,d1
	bsr hintrun
	move.l #225,d1
	CHECK "HINTS R10=0", 0
	move.w #0x8A01,d0
	move.w d0,d1
	bsr hintrun
	moveq #112,d1
	CHECK "HINTS R10=1", 0
	move.w #0x8AC8,d0
	move.w #0x8A00,d1
	bsr hintrun
	moveq #25,d1
	CHECK "HINT R10 NO RELOAD", 0
| fifo status bits (genvdp status register)
	move.w #0x8144,(a6)
	move.w #0x300,d0
	and.w (a6),d0
	move.l #0x200,d1
	CHECK "FIFO EMPTY IDLE", 0
	WAITV 0x40
	SETV VRAMW, 0x8000
	move.l d1,(a5)
	move.l d1,(a5)
	move.w d1,(a5)
	move.w #0x300,d0
	and.w (a6),d0
	move.l #0x100,d1
	CHECK "FIFO FULL 5 WRITES", 0
| dma transfer rates per line: genesis software manual (genvdp.txt table), cram 198 (mask of destiny);
| with the display off there are 6 refresh slots in h40 and 5 in h32, so 204 and 166, not the
| manual's 205 and 167 (mask of destiny, vdp-internals thread); fill runs at the full slot rate
| except on its first line (eke, same thread), which RATE2 cancels out
	move.w #0x8114,(a6)
	bsr dmarom
	RATE2 "DMA VRAM H40 BLANK", dmav, 0x4000, 1, 0x8F02, 204
	move.w #0x8154,(a6)
	RATE2 "DMA VRAM H40 ACTIVE", dmav, 0x700, 1, 0x8F02, 18
	move.w #0x8114,(a6)
	RATE2 "DMA CRAM H40 BLANK", dmac, 0x2000, 0, 0x8F02, 198
	bsr h32
	RATE2 "DMA VRAM H32 BLANK", dmav, 0x4000, 1, 0x8F02, 166
	move.w #0x8154,(a6)
	RATE2 "DMA VRAM H32 ACTIVE", dmav, 0x680, 1, 0x8F02, 16
	bsr h40
	move.w #0x8114,(a6)
	move.w #0x9780,(a6)
	RATE2 "FILL H40 BLANK", dmaf, 0x4000, 0, 0x8F01, 204
	moveq #2,d0
	and.w FILLST,d0
	moveq #2,d1
	CHECK "DMA BUSY IN FILL", 0
	move.w #0x8154,(a6)
	move.w #0x9780,(a6)
	RATE2 "FILL H40 ACTIVE", dmaf, 0x700, 0, 0x8F01, 18
	move.w #0x8114,(a6)
	move.l #0x95009600,(a6)
	move.w #0x97C0,(a6)
	RATE2 "COPY H40 BLANK", dmacp, 0x2000, 0, 0x8F01, 102
	move.w #0x8F02,(a6)
	move.w #0x8104,(a6)
| fill writes the first word as is, then the high byte at address ^ 1 (exodus TestDMAFillDataPortWritesVRAM)
	move.w #0x8114,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93089400,(a6)
	move.w #0x9780,(a6)
	move.l #0x40000082,(a6)
	move.w #0x1234,(a5)
	bsr dmawait
	VRD2 0x8000
	move.l #0x12341212,d1
	CHECK "FILL BYTE ORDER", 0
| vram copy byte addressing (exodus TestDMACopy cases 1 and 2)
	move.l #0x95009690,d5
	move.l #0x000000C2,d4
	bsr copytest
	move.l #0x1122F0AA,d1
	CHECK "COPY 9000>8000 9B", 0
	move.l #0x000100C2,d4
	bsr copytest
	move.l #0x220DAA77,d1
	CHECK "COPY 9000>8001 9B", 0
| odd vram addresses swap the bytes of a write (exodus TestVRAMByteswapping)
	SETV VRAMW, 0x8021
	move.w #0x1122,(a5)
	SETV VRAMR, 0x8020
	moveq #0,d0
	move.w (a5),d0
	move.l #0x2211,d1
	CHECK "VRAM ODD WRITE SWAP", 0
| byte writes to the data port are duplicated in both halves (gen-hw.txt)
	SETV VRAMW, 0x8010
	move.b #0xA5,(a5)
	SETV VRAMR, 0x8010
	moveq #0,d0
	move.w (a5),d0
	move.l #0xA5A5,d1
	CHECK "VDP BYTE WRITE DUP", 0
| cram/vsram reads fill unused bits from the next fifo slot, written 4 writes ago (nemesis);
| vsram is 11 bits wide (double resolution interlace scrolls with all 11)
	SETV VRAMW, 0x8000
	move.w #0xFFFF,(a5)
	SETV CRAMW, 0
	moveq #0,d1
	move.w d1,(a5)
	move.l d1,(a5)
	SETV CRAMR, 0
	moveq #0,d0
	move.w (a5),d0
	move.l #0xF111,d1
	CHECK "CRAM READ UNUSED BITS", 0
	SETV VRAMW, 0x8000
	move.w #0xFFFF,(a5)
	SETV VSRAMW, 0
	moveq #0,d1
	move.w d1,(a5)
	move.l d1,(a5)
	SETV VSRAMR, 0
	moveq #0,d0
	move.w (a5),d0
	move.l #0xF800,d1
	CHECK "VSRAM READ UNUSED BITS", 0
| a status read clears the control port write pending flag (exodus TestCPWritePendingReset)
	SETV VRAMW, 0x8000
	moveq #0,d1
	move.l d1,(a5)
	move.l d1,(a5)
	move.w #0x8F04,(a6)
	move.w #0x4002,(a6)
	tst.w (a6)
	move.w #0x8F02,(a6)		| register write now, not the second command word
	SETV VRAMW, 0x8000
	move.w #0xAAAA,(a5)
	move.w #0xBBBB,(a5)
	SETV VRAMR, 0x8002
	moveq #0,d0
	move.w (a5),d0
	move.l #0xBBBB,d1
	CHECK "PENDING CLR BY STATUS", 0
	move.w #0x8F04,(a6)
	move.w #0x4002,(a6)
	move.w #0x8F02,(a6)		| second command word: vram write at 8002
	move.w #0xCCCC,(a5)
	move.w #0x8F02,(a6)
	SETV VRAMR, 0x8002
	moveq #0,d0
	move.w (a5),d0
	move.l #0xCCCC,d1
	CHECK "PENDING 2ND WORD", 0
| sprites: 20 per line in h40 and 16 in h32, the next sets the overflow flag (genvdp)
	SETV VRAMW, 0x0020
	moveq #-1,d0
	moveq #31,d7			| tiles 1-4 opaque
1:	move.l d0,(a5)
	dbf d7,1b
	SPR 21, 0, 0xF000, 0x40
	CHECK "SPRITE OVERFLOW", 0
| status reads clear the overflow flag too (exodus vdp core, nemesis note on status reads)
	moveq #0x40,d0
	and.w (a6),d0
	moveq #0,d1
	CHECK "OVERFLOW CLR ON READ", 0
	SPR 20, 0, 0xF000, 0
	CHECK "SPRITE 20 NO OVERFLOW", 0
	SPR 21, 0, 0xF000
	SETV VRAMW, 0xF04A
	move.w #0,(a5)			| sprite 9 links to 0: the list ends there
	bsr spritestatus
	moveq #0,d1
	CHECK "SPRITE LINK 0 ENDS", 0
| plutiedev "sprites": 80 sprites per frame in h40, 64 in h32; 60 off screen then 21 on the line
| hides the 81st, 59 off screen then 21 on the line all count
	SPR 81, 60, 0xF000, 0
	CHECK "SPRITE 80 FRAME LIMIT", 0
	SPR 80, 59, 0xF000, 0x40
	CHECK "SPRITE 80 IN FRAME OVF", 0
| the scan takes 2 sprites per slot of the hblank and stops while the display is off (kabuto's
| hardware notes, nuked-md); the same list never reaches its 21 sprites on lines 100-107
	bsr scancut
	moveq #0,d1
	CHECK "SPRITE SCAN DISPLAY OFF", 0
| plutiedev "beware of sprite cache": y, size and link are cached and only updated by writes
| inside the table, so moving the table to new data keeps sprite 0's cached link 0
	SPR 1, 0, 0xF000
	SPR 21, 0, 0xE000
	move.w #0x8570,(a6)
	bsr spritestatus
	move.w #0x8578,(a6)
	moveq #0,d1
	CHECK "SPRITE CACHE ON MOVE", 0
	bsr h32
	SPR 17, 0, 0xF000, 0x40
	CHECK "SPRITE H32 OVERFLOW", 0
	SPR 16, 0, 0xF000, 0
	CHECK "SPRITE H32 16 NO OVF", 0
	SPR 65, 48, 0xF000, 0
	CHECK "SPRITE 64 FRAME LIMIT", 0
	SPR 64, 47, 0xF000, 0x40
	CHECK "SPRITE 64 IN FRAME OVF", 0
	bsr h40
| collision needs opaque pixels on both sprites (genvdp); the flag clears on a status read
| (railgun wiki vdp status)
	SETV VRAMW, 0xF000
	move.l #0x00E40001,(a5)
	move.l #0x000100C8,(a5)
	move.l #0x00E40000,(a5)
	move.l #0x000100CC,(a5)
	bsr spritestatus
	moveq #0x20,d1
	CHECK "SPRITE COLLISION", 0
	moveq #0x20,d0
	and.w (a6),d0
	moveq #0,d1
	CHECK "COLLISION CLR ON READ", 0
	SETV VRAMW, 0xF00C
	move.w #0,(a5)			| tile 0 is transparent
	bsr spritestatus
	moveq #0,d1
	CHECK "COLLISION TRANSPARENT", 0
| 320 sprite pixels per h40 line (genvdp sprite drawing limitations, plutiedev sprites); the
| sprite past the limit is not drawn, so it can't collide; whether dot overflow also sets the
| overflow flag is unconfirmed (exodus vdp core todo), so only collision is checked
	moveq #9,d7
	move.w #128,d3
	bsr dotspr
	bsr spritestatus
	andi.w #0x20,d0
	moveq #0,d1
	CHECK "SPRITE DOT LIMIT CUT", 0
| 9 + 1 sprites fill exactly 320 dots; only the last one's 4th cell is on screen over sprite 0,
| the off screen cells still use dots (the limit counts fetched cells, blastem/gpgx render)
	moveq #8,d7
	move.w #104,d3
	bsr dotspr
	bsr spritestatus
	andi.w #0x20,d0
	moveq #0x20,d1
	CHECK "SPRITE DOTS UNDER LIMIT", 0
	SETV VRAMW, 0xF000
	moveq #0,d0
	move.l d0,(a5)
	move.w #0x8104,(a6)
| interrupt latency: nemesis logic analyzer (vdp-internals thread) flags hint with the v increment
| (9-bit h 14a h40, 10a h32), so as v becomes r10, and vint at 9-bit h 001; the handler's read
| then ends on average 65.5 cycles later: ipl sync 2, nop end 2, 44 cycle exception (68000 um),
| autovector e clock wait 9-18 (fx68k) and the read's 4; sums of 56 distances: the code phase
| still moves them by up to 12 mclk per sample (ours, blastem), 42 h40 units of 16, 33 h32 of 20
	bsr h40
	bsr intpos
	movem.l d0/d2,-(sp)
	moveq #0,d0
	move.b HINTHV,d0
	move.l #0xCF,d1
	CHECK "HINT 8TH LINE R10=19", 0
	movem.l (sp)+,d0/d2
	move.l #1536,d1
	CHECK "HINT HANDLER H40 X56", 42
	move.l d2,d0
	move.l #4182,d1
	CHECK "VINT HANDLER H40 X56", 42
	bsr h32
	bsr intpos
	move.l #1256,d1
	CHECK "HINT HANDLER H32 X56", 33
	move.l d2,d0
	move.l #3413,d1
	CHECK "VINT HANDLER H32 X56", 33
| lines between two v counter jumps: 262 ntsc, 313 pal (nemesis, vdp-internals thread)
	moveq #0,d0
	moveq #1,d2
	move.b (a4),d5
1:	move.b (a4),d1
	cmp.b d5,d1
	beq.s 1b
	addq.w #1,d0
	addq.b #1,d5
	exg d1,d5
	cmp.b d1,d5
	beq.s 1b
	subq.w #1,d2
	bmi.s 2f
	moveq #0,d0
	bra.s 1b
2:	move.l #262,d1
	tst.b PALF
	beq.s 3f
	move.w #313,d1
3:	CHECK "LINES PER FRAME", 0
| hv latch (reg 0 bit 1) freezes the counter until it is cleared (exodus TestHVCounterLatch)
	move.w #0x8006,(a6)
	move.w (a4),d1
	move.w #2000,d7			| ~40 lines, wlines would wait forever
1:	dbf d7,1b
	move.w (a4),d0
	move.w #0x8004,(a6)
	sub.w d1,d0
	andi.l #0xFFFF,d0
	moveq #0,d1
	CHECK "HV LATCH FROZEN", 0
| interlace is latched at vblank; odd toggles every frame, im1 shows v8 in v0, im2 shows
| v << 1 | v7, so internal 7f, 80 read fe, 01 (nemesis, hv counter progression thread)
	move.w #0x8144,(a6)
	move.w #0x8C83,(a6)
	bsr vbwait
	bsr vbwait
	move.w (a6),d2
	bsr vbwait
	move.w (a6),d0
	eor.w d2,d0
	andi.l #0x10,d0
	moveq #0x10,d1
	CHECK "ODD FLAG TOGGLES IM1", 0
	moveq #0x42,d1
	bsr vnext
	moveq #0x44,d1
	CHECK "IM1 V AFTER 42", 0
	move.w #0x8C87,(a6)
	bsr vbwait
	bsr vbwait
	move.w #0xFE,d1
	bsr vnext
	moveq #0x01,d1
	CHECK "IM2 V AFTER FE", 0
	move.w #0x8C81,(a6)
	bsr vbwait
	bsr vbwait
	move.w (a6),d2
	bsr vbwait
	move.w (a6),d0
	or.w d2,d0
	andi.l #0x10,d0
	moveq #0,d1
	CHECK "ODD FLAG NO INTERLACE", 0
| v30 sets vblank at v=f0 on both ntsc and pal, pal v30 runs 00-ff, 00-0a, d2-ff (same thread)
	move.w #0x814C,(a6)
	bsr vbwait
	bsr vbwait
1:	btst #3,1(a6)
	beq.s 1b
	moveq #0,d0
	move.b (a4),d0
	move.l #0xF0,d1
	CHECK "V30 VBLANK AT V", 0
| ntsc v30 never jumps, the counter only runs 00-ff (same thread, ntsc v30 column:
| [1] 00-ff, [2] 00-ff); vjump watches ~3 frames, so a 262 line wrap would show
	bsr vjump
	moveq #0,d1
	tst.b PALF
	beq.s 2f
	move.l #0x0AD2,d1
2:	CHECK "V30 V JUMP", 0
	bsr vframe
	move.l #512,d1
	tst.b PALF
	beq.s 3f
	move.w #313,d1
3:	CHECK "V30 LINES PER FRAME", 0
	move.w #0x8144,(a6)
	bsr vbwait
	bsr vbwait
	move.w #0x8104,(a6)
	bsr h32
| 68k data port writes and reads use the same external slots as dma: one byte per slot,
| 18 slots per h40 line, 16 per h32 line (genvdp dma table, nemesis slot maps)
	move.w #0x8144,(a6)
	RATE2 "FIFO VRAM H32 ACTIVE", fifow, 0x680, 0, 0x8F02, 16
	bsr h40
| 2n stays inside the 224 active lines even at 2/3 of the rate (one refresh per 2 slots)
	RATE2 "FIFO VRAM H40 ACTIVE", fifow, 0x400, 0, 0x8F02, 18
	RATE2 "VRAM READ H40 ACTIVE", fifor, 0x700, 0, 0x8F02, 18
| a read waits for the fifo to drain before its prefetch (nemesis, dma-and-fifo thread)
	WAITV 0x40
	SETV VRAMW, 0x8000
	move.l #0x11112222,(a5)
	move.l #0x33334444,(a5)
	SETV VRAMR, 0x8006
	moveq #0,d0
	move.w (a5),d0
	move.l #0x4444,d1
	CHECK "READ WAITS FOR FIFO", 0
	move.w #0x8104,(a6)
| 128kb mode on a 64kb console: words go to the interleaved address and only the low byte
| lands (nemesis via railgun wiki "garbled", blastem write_vram_word)
	SETV VRAMW, 0x4000
	moveq #0,d0
	move.w d0,(a5)
	SETV VRAMW, 0x8000
	move.w d0,(a5)
	move.w #0x8184,(a6)
	SETV VRAMW, 0x8000
	move.w #0x1234,(a5)
1:	btst #1,(a6)
	beq.s 1b
	move.w #0x8104,(a6)
	VRD2 0x4000
	SETV VRAMR, 0x8000
	move.w (a5),d0
	move.l #0x00340000,d1
	CHECK "128K BIT ON 64K VRAM", 0
| dma source wraps inside its 128kb block (exodus TestDMATransferSourceAddressWrapping)
	move.w #0xABCD,0xFFFFFE
	move.w #0x1357,RES
	move.w #0x8114,(a6)
	move.l #0x93029400,(a6)
	move.l #0x95FF96FF,(a6)
	move.w #0x977F,(a6)
	move.l #0x40000082,(a6)
	clr.w RES
	VRD2 0x8000
	move.l #0xABCD1357,d1
	CHECK "DMA SOURCE WRAP 128K", 0
| fill at an odd address with increment 2: first word byte swapped, then the high byte at
| address ^ 1 for each of the length steps (exodus TestDMAFillToVRAMV2 hardware row 5)
	SETV VRAMW, 0x8000
	move.l #0xEEEEEEEE,d0
	moveq #7,d7
1:	move.l d0,(a5)
	dbf d7,1b
	move.l #0x93059400,(a6)
	move.w #0x9780,(a6)
	move.l #0x40030082,(a6)
	moveq #0x7F,d7			| exodus waits before the data write too
2:	dbf d7,2b
	move.w #0x68AC,(a5)
	bsr dmawait
	VRD2 0x8002
	move.l #0xAC6868EE,d1
	CHECK "FILL ODD INC 2 START", 0
	VRD2 0x800C
	move.l #0x68EEEEEE,d1
	CHECK "FILL ODD INC 2 END", 0
| active display dma started at the v increment: 9 words per h40 line (genvdp dma table),
| the 68k resumes once the last word is in the 4 word fifo (nemesis, dma-and-fifo thread):
| 2 * (38 - 4) = 68 slots = 3 lines + 14 slots; 8 words a line or a drained fifo give 4
	DMALINES "DMA ACT 38W LINES", 38, 3
	DMALINES "DMA ACT 47W LINES", 47, 4
| length 0 means 0x10000 (railgun wiki dma: the length is decremented before the zero test)
	SETV VRAMW, 0x4000
	moveq #0,d0
	move.w d0,(a5)
	move.w #0x8114,(a6)
	move.l #0x93009400,(a6)
	move.w #0x9780,(a6)
	move.l #0x40000082,(a6)
	move.w #0x7788,(a5)
	bsr dmawait
	SETV VRAMR, 0x4000
	moveq #0,d0
	move.w (a5),d0
	moveq #0x77,d1
	CHECK "FILL LENGTH 0 = 64K", 0
	move.w #0x8104,(a6)
| a dma leaves its length registers at 0 and its source registers past the last word
| (exodus TestDMATransferLengthRegUpdate, TestDMATransferSourceRegUpdate)
	SETV VRAMW, 0x8000
	moveq #0,d0
	moveq #7,d7
1:	move.l d0,(a5)
	dbf d7,1b
	lea copysrc(pc),a0
	bsr dmasrc
	move.w #0x8114,(a6)
	move.l #0x93049401,(a6)
	move.l #0x60000082,(a6)		| 260 words to a000
	lea copysrc(pc),a0
	bsr dmasrc
	move.w #0x9302,(a6)		| only the low length byte
	move.l #0x40000082,(a6)
	VRD2 0x8002
	move.l #0x33440000,d1
	CHECK "DMA LENGTH REGS END 0", 0
	lea copysrc(pc),a0
	bsr dmasrc
	move.l #0x93049400,(a6)
	move.l #0x40000082,(a6)
	move.w #0x9304,(a6)		| source registers untouched
	move.l #0x40100082,(a6)
	VRD2 0x8010
	move.l #0x99AABBCC,d1
	CHECK "DMA SOURCE REGS ADVANCE", 0
| a fill command with dma disabled in reg 1 is a plain write, dma flag stays clear
| (exodus TestDMABusyFlagDMADisabledFill)
	SETV VRAMW, 0x8000
	moveq #0,d0
	move.l d0,(a5)
	move.l d0,(a5)
	move.w #0x8104,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93049400,(a6)
	move.w #0x9780,(a6)
	move.l #0x40020082,(a6)
	move.w #0x1234,(a5)
	moveq #2,d2
	and.w (a6),d2
	move.w #0x8F02,(a6)
	VRD2 0x8002
	or.w d2,d0
	move.l #0x12340000,d1
	CHECK "FILL CMD DMA DISABLED", 0
| auto increment 0 keeps the address (genvdp reg 15)
	SETV VRAMW, 0x8000
	moveq #0,d0
	move.l d0,(a5)
	move.w #0x8F00,(a6)
	SETV VRAMW, 0x8000
	move.w #0x1111,(a5)
	move.w #0x2222,(a5)
	move.w #0x8F02,(a6)
	VRD2 0x8000
	move.l #0x22220000,d1
	CHECK "AUTO INCREMENT 0", 0
| a register write replaces the code, so later data writes miss vram
| (exodus TestRegisterWritesAffectCodeRegister); 8f02 also sets the address to 8f02 here,
| so only the code change is seen; bit 13 of a register write is ignored
| (exodus TestRegisterWriteBit13Masked: af04 sets reg 15 to 4)
	SETV VRAMW, 0x8F02
	moveq #-1,d0
	move.l d0,(a5)
	SETV VRAMW, 0x8F02
	move.w #0x8F02,(a6)
	move.l #0x01234567,(a5)
	VRD2 0x8F02
	moveq #-1,d1
	CHECK "REG WRITE CLEARS CODE", 0
	move.w #0xAF04,(a6)
	SETV VRAMW, 0x8F02
	move.l #0x12345678,(a5)
	move.w #0x8F02,(a6)
	VRD2 0x8F04
	move.l #0xFFFF5678,d1
	CHECK "REG WRITE BIT 13 MASKED", 0
| code 0c reads the byte at address ^ 1, the high byte comes from the fifo
| (exodus TestReadTarget01100)
	SETV VRAMW, 0x8000
	move.l #0x11223344,(a5)
	SETV CRAMW, 0
	moveq #-1,d0
	move.l d0,(a5)
	move.l d0,(a5)
	move.w #0x8F01,(a6)
	move.l #0x00010032,(a6)
	move.w (a5),d0
	swap d0
	move.w (a5),d0
	move.l #0xFF11FF44,d1
	CHECK "VRAM 8 BIT READ CD 0C", 0
	move.w #0x8F02,(a6)
| cram/vsram fills write the data word, then take the fill value from the next fifo slot,
| written 3 writes before it (exodus TestDMAFillToCRAMV2/VSRAMV2 hardware tables, inc 2)
	move.l #0xC0200000,d6
	move.l #0x00200020,d4
	move.w #0x0EEE,d5
	bsr fillfifo
	move.l #0x0AAA0444,d1
	CHECK "FILL CRAM INC 2 START", 0
	move.l d2,d0
	move.l #0x04440000,d1
	CHECK "FILL CRAM INC 2 END", 0
	move.l #0x40200010,d6
	move.l #0x00200010,d4
	move.w #0x07FF,d5
	bsr fillfifo
	move.l #0x02AA0444,d1
	CHECK "FILL VSRAM INC 2 START", 0
	move.l d2,d0
	move.l #0x04440000,d1
	CHECK "FILL VSRAM INC 2 END", 0
| reg 1 dma enable only gates cd5 of a command write: a fill set up with dma on still runs
| after it is turned off; dma busy rises at the command and the fifo drains during the fill
| (exodus TestDMABusyFlagDMAEnableToggleFill test 2)
	SETV VRAMW, 0x8000
	moveq #0,d0
	moveq #3,d7
1:	move.l d0,(a5)
	dbf d7,1b
	move.w #0x8F01,(a6)
	move.w #0x8114,(a6)
	move.l #0x93009404,(a6)
	move.w #0x9780,(a6)
	moveq #7,d7
2:	dbf d7,2b
	move.l #0x40040082,(a6)
	moveq #2,d3
	and.w (a6),d3
	move.w #0x8104,(a6)
	move.w #0x4002,(a6)		| first command word only: vram write at 8002
	move.w #0x1234,(a5)
	moveq #20,d7
3:	dbf d7,3b
	move.l #0x302,d4
	and.w (a6),d4
	bsr dmawait
	VRD2 0x8002
	move.l #0x12341212,d1
	CHECK "FILL AFTER R1 DMA OFF", 0
	move.l d3,d0
	moveq #2,d1
	CHECK "DMA FLAG AT FILL CMD", 0
	move.l d4,d0
	move.l #0x202,d1
	CHECK "FIFO EMPTY IN FILL", 0
	rts

| d6 = write command at index 0x10, d4 = read command, d5 = mask -> d0 = words 10/11,
| d2 = words 13/14 after a 3 step fill with 0aaa while the fifo holds 0222-0888
fillfifo:
	move.l d6,(a6)
	moveq #0,d0
	moveq #4,d7
1:	move.w d0,(a5)
	dbf d7,1b
	move.l d6,d0
	andi.l #0xC000FFFF,d0
	move.l d0,(a6)
	move.w #0x0222,(a5)
	move.w #0x0444,(a5)
	move.w #0x0666,(a5)
	move.w #0x0888,(a5)
	move.w #0x8114,(a6)
	move.l #0x93039400,(a6)
	move.w #0x9780,(a6)
	moveq #7,d7			| exodus: the fill may start early without a wait
2:	dbf d7,2b
	move.l d6,d0
	ori.w #0x80,d0
	move.l d0,(a6)
	moveq #0x7F,d7
3:	dbf d7,3b
	move.w #0x0AAA,(a5)
	bsr dmawait
	move.w #0x8104,(a6)
	move.l d4,(a6)
	move.w (a5),d0
	and.w d5,d0
	swap d0
	move.w (a5),d0
	and.w d5,d0
	move.w (a5),d2
	move.w (a5),d2
	and.w d5,d2
	swap d2
	move.w (a5),d2
	and.w d5,d2
	rts

| d7 = 32 px wide sprites - 1 side by side from x 0 on line 100, then a 32 px one at raw x d3:
| it collides with the first only when drawn
dotspr:	SETV VRAMW, 0xF000
	move.w #0x0C01,d1
	move.w #128,d2
1:	move.w #0xE4,(a5)
	move.w d1,(a5)
	move.w #1,(a5)
	move.w d2,(a5)
	addq.w #1,d1
	addi.w #32,d2
	dbf d7,1b
	move.w #0xE4,(a5)
	move.w #0x0C00,(a5)
	move.w #1,(a5)
	move.w d3,(a5)
	rts

| a0 = source -> dma source registers
dmasrc:	move.l a0,d0
	lsr.l #1,d0
	move.w #0x9500,d1
	moveq #2,d2
1:	move.b d0,d1
	move.w d1,(a6)
	lsr.l #8,d0
	addi.w #0x100,d1
	dbf d2,1b
	rts

| waits for the end of the next vblank (display enabled)
vbwait:	btst #3,1(a6)
	beq.s vbwait
1:	btst #3,1(a6)
	bne.s 1b
	rts

| d1 = v -> d0 = the next different v read after it, ff00 when v never shows in ~9 frames
vnext:	moveq #-1,d7
	move.l #0xFF00,d0
1:	cmp.b (a4),d1
	dbeq d7,1b
	bne.s 3f
2:	move.b (a4),d0
	cmp.b d1,d0
	beq.s 2b
	andi.l #0xFF,d0
3:	rts

| -> d0 = last v before the jump << 8 | first v after it, 0 when no jump was seen
vjump:	moveq #0,d2
	moveq #0,d5
	move.b (a4),d5
	move.w #12000,d7
1:	move.b (a4),d0
	cmp.b d5,d0
	beq.s 2f
	move.b d5,d1
	addq.b #1,d1
	cmp.b d1,d0
	beq.s 2f
	move.b d5,d2
	lsl.w #8,d2
	move.b d0,d2
2:	move.b d0,d5
	dbf d7,1b
	move.l d2,d0
	rts

| -> d0 = lines from a vblank start to the next one
vframe:	moveq #0,d0
	moveq #0,d2
	bsr vbwait
1:	btst #3,1(a6)
	beq.s 1b
	move.b (a4),d5
2:	move.b (a4),d1
	cmp.b d5,d1
	beq.s 3f
	move.b d1,d5
	addq.w #1,d0
3:	btst #3,1(a6)
	bne.s 4f
	moveq #1,d2
	bra.s 2b
4:	tst.b d2
	beq.s 2b
	cmp.b (a4),d5			| v may have changed after its last read
	beq.s 5f
	addq.w #1,d0
5:	rts

| d7 = sprites - 1, d5 = first sprite on line 100 (earlier ones at y 0), d6 = vram write
| command; 8x8 tile 1 sprites 12 px apart, each linking to the next, the last to 0
sprites:
	move.l d6,(a6)
	moveq #1,d1
	move.w #128,d2
	moveq #0,d4
1:	moveq #0,d0
	cmp.w d5,d4
	bcs.s 2f
	move.w #0xE4,d0
2:	tst.w d7
	bne.s 3f
	moveq #0,d1
3:	move.w d0,(a5)
	move.w d1,(a5)
	move.w #1,(a5)
	move.w d2,(a5)
	addq.w #1,d1
	addq.w #1,d4
	addi.w #12,d2
	dbf d7,1b
	rts

| 56 hints (r10 = 19: lines 19, 33 .. cf of 7 frames) and 56 vints, each taken in a nop sled
| -> d0, d2 = sums of the handler's hv read distance from the v increment; 3420 mclk lines
| put events 26 lines or a frame apart on each of the 7 e clock (70 mclk) phases, so the e
| clock wait averages out; a stale pending interrupt fires first and gets overwritten
intpos:
	move.w #0x8144,(a6)
	WAITV 0xF0
	move.w #0x8A19,(a6)
	move.w #0x8014,(a6)
	moveq #0,d3
	moveq #6,d6
1:	WAITV 0xF0
	moveq #0x18,d5
2:	cmp.b (a4),d5
	bne.s 2b
	move.w #0x2300,sr
	bsr sled
	move.w #0x2700,sr
	move.w HINTHV,d0
	bsr hdist
	add.l d0,d3
	addi.b #0x1A,d5
	cmpi.b #0xE8,d5
	bne.s 2b
	dbf d6,1b
	move.w #0x8004,(a6)
	move.w #0x8A00,(a6)
	move.w #0x8164,(a6)
	moveq #0,d2
	moveq #55,d6
3:	WAITV 0xDF
	move.w #0x2500,sr
	bsr sled
	move.w #0x2700,sr
	move.w VINTHV,d0
	bsr hdist
	add.l d0,d2
	dbf d6,3b
	move.w #0x8104,(a6)
	move.l d3,d0
	rts
| d0.w = hv -> d0.l = h distance from the v increment
hdist:	andi.w #0xFF,d0
	bra lin
sled:	.rept 300
	nop
	.endr
	rts

| d3 = bytes
fifow:	SETV VRAMW, 0x8000
	move.w d3,d7
	lsr.w #1,d7
	subq.w #1,d7
1:	move.w d7,(a5)
	dbf d7,1b
	rts
fifor:	SETV VRAMR, 0x8000
	move.w d3,d7
	lsr.w #1,d7
	subq.w #1,d7
1:	move.w (a5),d0
	dbf d7,1b
	rts

| shows the sprites for one frame -> d0 = status & 0x60 read after line 0x80
spritestatus:
	move.w #0x8144,(a6)
	WAITV 0xE2
	WAITV 0x20
	tst.w (a6)
	WAITV 0x80
	moveq #0x60,d0
	and.w (a6),d0
	move.w #0x8104,(a6)
	rts

| display off for ~20 slots in the hblank of lines 95-110 -> d0 = overflow flag
scancut:
	move.w #0x8144,(a6)
	WAITV 0xE2
	WAITV 0x5F
	tst.w (a6)
	moveq #15,d7
1:	cmpi.b #0xA8,1(a4)
	bcs.s 1b
	move.w #0x8104,(a6)
	.rept 14
	nop
	.endr
	move.w #0x8144,(a6)
2:	cmpi.b #0xA8,1(a4)
	bcc.s 2b
	dbf d7,1b
	moveq #0x40,d0
	and.w (a6),d0
	move.w #0x8104,(a6)
	rts

| d0 = reg 10 write at vblank, d1 = reg 10 write at line 50 -> d0 = hints until line e2
hintrun:
	move.w #0x8144,(a6)
	WAITV 0xF0
	move.w d0,(a6)
	move.w #0x8014,(a6)
	move.w #0x2300,sr
	WAITV 0xF8
	clr.w HCNT
	WAITV 0x32
	move.w d1,(a6)
	WAITV 0xE2
	move.w #0x2700,sr
	move.w #0x8004,(a6)
	moveq #0,d0
	move.w HCNT,d0
	rts

dmarom:	move.l #0x95009600,(a6)		| source = rom 0
	move.w #0x9700,(a6)
	rts
dmav:	move.l #0x40000080,(a6)
	rts
dmac:	move.l #0xC0000080,(a6)
	rts
dmaf:	move.l #0x40000080,(a6)
	move.w #0,(a5)
	move.w (a6),FILLST
	bra.s dmawait
dmacp:	move.l #0x000000C2,(a6)
dmawait:
	btst #1,1(a6)
	bne.s dmawait
	move.w #0x8F02,(a6)
	rts

| d5 = source registers, d4 = copy command -> d0 = word 8000 << 16 | word 8008
copytest:
	SETV VRAMW, 0x8000
	move.w #0xF00D,d0
	moveq #7,d7
1:	move.w d0,(a5)
	dbf d7,1b
	SETV VRAMW, 0x9000
	lea copysrc(pc),a0
	moveq #7,d7
2:	move.w (a0)+,(a5)
	dbf d7,2b
	move.w #0x8114,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93099400,(a6)
	move.l d5,(a6)
	move.w #0x97C0,(a6)
	move.l d4,(a6)
	bsr dmawait
	move.w #0x8104,(a6)
	SETV VRAMR, 0x8000
	move.w (a5),d0
	swap d0
	move.w (a5),d0
	move.w (a5),d0
	move.w (a5),d0
	move.w (a5),d0
	rts
copysrc:
	.word 0x1122, 0x3344, 0x5566, 0x7788, 0x99AA, 0xBBCC, 0xDDEE, 0xFF00
